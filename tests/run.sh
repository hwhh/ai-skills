#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_ROOT="$(mktemp -d)"
RUN_ID="$$"
ISO_IDS=()
export AGENT_GC_RUNTIME_ROOT="$TEST_ROOT/iso-ci"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }
skip_unless_darwin() { [ "$(uname -s)" = Darwin ] && return 0; echo "SKIP: $1 (needs macOS)" >&2; return 1; }
# fake_uname <dir> <os>: a uname stub answering only `-s`; any other call is unexpected.
fake_uname() {
  local dir="$1" os="$2"
  mkdir -p "$dir"
  cat > "$dir/uname" <<EOF
#!/bin/sh
[ "\$#" -eq 1 ] && [ "\$1" = -s ] && { printf '%s\n' "$os"; exit 0; }
: > "$dir/unexpected"
exit 2
EOF
  chmod +x "$dir/uname"
}

cleanup_iso() {
  local id="$1" dir="/tmp/iso-ci/$1" key port extra lease
  [ -d "$dir" ] || return 0
  if [ -f "$dir/ports.env" ]; then
    while IFS='=' read -r key port; do
      case "$port" in ""|*[!0-9]*) continue ;; esac
      extra=""; [ "$key" != ISO_ADB_PORT ] || extra=$((port+1))
      for port in $port $extra; do
        lease="/tmp/iso-ci/.port-leases/$port"
        [ -f "$lease/owner" ] && [ "$(cat "$lease/owner")" = "$id" ] || continue
        rm "$lease/owner"
        rmdir "$lease"
      done
    done < "$dir/ports.env"
  fi
  find "$dir" -depth -delete
}

cleanup() {
  local id
  for id in ${ISO_IDS[@]+"${ISO_IDS[@]}"}; do cleanup_iso "$id"; done
  [ ! -d "$TEST_ROOT" ] || find "$TEST_ROOT" -depth -delete
}
trap cleanup EXIT

test_installer() {
  local home="$TEST_ROOT/home" bin="$TEST_ROOT/installer-bin" before after code
  local foreign_home="$TEST_ROOT/foreign-home" marker="$TEST_ROOT/foreign-ran"
  local darwin="$TEST_ROOT/darwin-bin" iroot="$TEST_ROOT/installer-root"
  # A scratch copy that is not a git checkout (--check judges a checkout's branch and cleanliness), and a
  # scratch TMPDIR so the installer's quiescence check never sees this machine's real agent markers.
  local -x TMPDIR="$TEST_ROOT/installer-tmp"
  mkdir -p "$iroot" "$TMPDIR"
  cp -R "$ROOT/install.sh" "$ROOT/rules" "$ROOT/scripts" "$ROOT/hooks" "$ROOT/skills" "$ROOT/agents" "$ROOT/githooks" "$iroot"
  fake_uname "$darwin" Darwin
  mkdir -p "$bin"
  cat > "$bin/codex" <<'EOF'
#!/bin/sh
cat >/dev/null
# Literal runtime-shaped rows: independent of the manifest being verified.
jq -nc --arg src "$HOME/.codex/hooks.json" --arg mode "${FAKE_CODEX_MODE:-valid}" '
  [
    {eventName:"userPromptSubmit",handlerType:"command",command:"$HOME/.local/bin/agent-awake",matcher:null},
    {eventName:"preToolUse",handlerType:"command",command:"$HOME/.local/bin/agent-awake",matcher:null},
    {eventName:"preToolUse",handlerType:"command",command:"$HOME/.local/bin/agent-guard",matcher:"Bash"},
    {eventName:"preToolUse",handlerType:"command",command:"$HOME/.local/bin/order-guard",matcher:"mcp__.*"},
    {eventName:"stop",handlerType:"command",command:"$HOME/.local/bin/agent-awake",matcher:null}
  ] | map(. + {trustStatus:"trusted",enabled:true,sourcePath:$src})
  | if $mode == "wrong-command" then .[2].command = "/foreign-hook"
    elif $mode == "wrong-matcher" then .[2].matcher = "Read"
    elif $mode == "wrong-event" then .[2].eventName = "stop"
    elif $mode == "wrong-type" then .[2].handlerType = "prompt"
    elif $mode == "missing" then del(.[2])
    elif $mode == "duplicate" then .[2] = .[1]
    elif $mode == "extra" then . + [.[2]]
    elif $mode == "disabled" then .[2].enabled = false
    elif $mode == "untrusted" then .[3].trustStatus = "untrusted"
    elif $mode == "wrong-source" then .[2].sourcePath = "/foreign/hooks.json"
    else . end
  | {id:2,result:{data:[{hooks:.}]}}'
EOF
  chmod +x "$bin/codex"
  mkdir -p "$home/.claude" "$home/.codex"
  HOME="$home" PATH="$darwin:$bin:$PATH" "$iroot/install.sh" --dry-run --tools=claude,codex --no-scheduler --no-githooks >/dev/null
  [ ! -e "$home/.claude/settings.json" ] || fail "--dry-run created settings.json"

  printf '%s\n' '{"theme":"dark","hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"$HOME/.local/bin/agent-lifecycle hook"}]}],"Stop":[{"hooks":[{"type":"command","command":"/usr/local/bin/foreign-hook"},{"type":"command","command":"/usr/local/bin/terraform-drift-check"},{"type":"command","command":"$HOME/.local/bin/agent-posterity"}]}]}}' \
    > "$home/.claude/settings.json"
  mkdir -p "$home/.local/bin"
  ln -s "$iroot/scripts/agent-lifecycle" "$home/.local/bin/agent-lifecycle"

  HOME="$home" PATH="$darwin:$bin:$PATH" "$iroot/install.sh" --tools=claude,codex --no-scheduler --no-githooks >/dev/null
  jq -e '.theme == "dark" and ([.hooks.Stop[]?.hooks[]?.command | select(. == "/usr/local/bin/foreign-hook" or . == "/usr/local/bin/terraform-drift-check")] | length == 2)' \
    "$home/.claude/settings.json" >/dev/null || fail "installer removed foreign Claude settings or hooks"
  jq -e '[.hooks.Stop[]?.hooks[]?.command | select(endswith("/agent-awake-turn"))] | length == 1' \
    "$home/.claude/settings.json" >/dev/null || fail "installer duplicated the Claude awake hook"
  jq -e '[.hooks[][]?.hooks[]?.command | select(test("agent-(posterity|lifecycle)"))] | length == 0' \
    "$home/.claude/settings.json" >/dev/null || fail "installer kept retired Claude hooks"
  jq -e '([.hooks.PreToolUse[]? | select(.matcher == "Bash") | .hooks[]?.command | select(endswith("/agent-guard"))] | length == 1)
         and ([.hooks.InstructionsLoaded[]?.hooks[]?.command | select(endswith("/instructions-log"))] | length == 1)
         and ([.hooks.SessionStart[]?.hooks[]?.command | select(endswith("/memory-check"))] | length == 1)
         and ([.hooks.PostToolUse[]?.hooks[]?.command | select(endswith("/drift-check"))] | length == 1)
         and ([.hooks.PostToolUseFailure[]?.hooks[]?.command | select(endswith("/drift-check"))] | length == 1)' \
    "$home/.claude/settings.json" >/dev/null || fail "installer did not wire agent-guard on Bash, instructions-log, memory-check and drift-check exactly once"
  [ -x "$home/.local/bin/agent-guard" ] && [ -x "$home/.local/bin/instructions-log" ] && [ -x "$home/.local/bin/memory-check" ] \
    && [ -x "$home/.local/bin/drift-check" ] \
    || fail "installer did not link agent-guard, instructions-log, memory-check and drift-check onto PATH"
  [ ! -L "$home/.local/bin/agent-lifecycle" ] || fail "installer kept a dangling retired script link"
  before="$(shasum -a 256 "$home/.claude/settings.json" | cut -d' ' -f1)"
  HOME="$home" PATH="$darwin:$bin:$PATH" "$iroot/install.sh" --tools=claude,codex --no-scheduler --no-githooks >/dev/null
  after="$(shasum -a 256 "$home/.claude/settings.json" | cut -d' ' -f1)"
  [ "$before" = "$after" ] || fail "installer is not idempotent"
  HOME="$home" PATH="$darwin:$bin:$PATH" "$iroot/install.sh" --check --tools=claude,codex --no-scheduler --no-githooks >/dev/null

  local mode
  for mode in wrong-command wrong-matcher wrong-event wrong-type missing duplicate extra disabled untrusted wrong-source; do
    code=0
    HOME="$home" PATH="$darwin:$bin:$PATH" FAKE_CODEX_MODE="$mode" \
      "$iroot/install.sh" --check --tools=claude,codex --no-scheduler --no-githooks >/dev/null || code=$?
    [ "$code" -ne 0 ] || fail "--check passed with $mode Codex hooks"
  done
  pass "Codex hook identity, count, trust and enabled mutations are rejected"

  local good="$home/settings.good" m
  cp "$home/.claude/settings.json" "$good"
  for m in drift-check agent-guard; do
    jq --arg c "$m" '.hooks |= map_values(map(if any(.hooks[]; .command | endswith("/" + $c))
      then .matcher = "^NeverATool$" else . end))' "$good" > "$home/.claude/settings.json"
    code=0
    HOME="$home" PATH="$darwin:$bin:$PATH" "$iroot/install.sh" --check --tools=claude,codex --no-scheduler --no-githooks >/dev/null || code=$?
    [ "$code" -ne 0 ] || fail "--check passed with $m on a matcher that never fires"
  done
  cp "$good" "$home/.claude/settings.json"
  pass "--check rejects a Claude hook whose matcher differs from the template"

  rm "$home/.claude/settings.json"
  set +e
  HOME="$home" PATH="$darwin:/usr/bin:/bin:/usr/sbin:/sbin" \
    "$iroot/install.sh" --check --tools=claude,codex --no-scheduler --no-githooks >/dev/null
  code=$?
  set -e
  [ "$code" -ne 0 ] || fail "--check passed without jq or Claude settings"

  mkdir -p "$foreign_home/.codex" "$foreign_home/.local/bin"
  cat > "$foreign_home/.local/bin/agent-gc" <<'EOF'
#!/bin/sh
touch "$FOREIGN_MARKER"
EOF
  chmod +x "$foreign_home/.local/bin/agent-gc"
  set +e
  HOME="$foreign_home" PATH="$darwin:$bin:$PATH" FOREIGN_MARKER="$marker" \
    "$iroot/install.sh" --tools=codex --no-githooks >/dev/null
  code=$?
  set -e
  [ "$code" -ne 0 ] || fail "installer accepted a foreign agent-gc"
  [ ! -e "$marker" ] || fail "installer executed a foreign agent-gc"
  [ ! -e "$darwin/unexpected" ] || fail "installer called uname with unexpected arguments"
  pass "installer dry-run, idempotence, and required-hook failure"

  local linux="$TEST_ROOT/linux-bin" linux_home="$TEST_ROOT/linux-home" seed
  fake_uname "$linux" Linux
  mkdir -p "$linux_home/.claude"
  seed='{"theme":"dark","hooks":{"Stop":[{"hooks":[{"type":"command","command":"/usr/local/bin/foreign-hook"}]}]}}'
  printf '%s\n' "$seed" > "$linux_home/.claude/settings.json"
  HOME="$linux_home" PATH="$linux:$bin:$PATH" \
    "$iroot/install.sh" --dry-run --tools=claude,codex --no-scheduler --no-githooks >/dev/null \
    || fail "installer dry-run failed off macOS"
  HOME="$linux_home" PATH="$linux:$bin:$PATH" \
    "$iroot/install.sh" --tools=claude,codex --no-scheduler --no-githooks >/dev/null \
    || fail "installer failed off macOS"
  HOME="$linux_home" PATH="$linux:$bin:$PATH" \
    "$iroot/install.sh" --check --tools=claude,codex --no-scheduler --no-githooks >/dev/null \
    || fail "installer --check failed off macOS"
  cmp -s <(printf '%s\n' "$seed") "$linux_home/.claude/settings.json" \
    || fail "installer touched Claude settings off macOS"
  [ ! -e "$linux_home/.codex/hooks.json" ] || fail "installer linked Codex hooks off macOS"
  local hook
  for hook in "$ROOT"/hooks/*; do
    [ -f "$hook" ] && [ -x "$hook" ] || continue
    [ ! -e "$linux_home/.local/bin/${hook##*/}" ] || fail "installer linked ${hook##*/} off macOS"
  done
  [ ! -e "$linux/unexpected" ] || fail "installer called uname with unexpected arguments off macOS"
  pass "installer leaves agent hooks and Claude settings alone off macOS"
}

test_skill_metadata() {
  local skill name declared
  for skill in "$ROOT"/skills/*; do
    [ -f "$skill/SKILL.md" ] || continue
    name="${skill##*/}"
    declared="$(sed -n 's/^name: //p' "$skill/SKILL.md" | head -1)"
    [ "$declared" = "$name" ] || fail "skill name mismatch: $skill"
  done
  for skill in "$ROOT"/skills/queue "$ROOT"/skills/verify-harness "$ROOT"/skills/correct; do
    grep -qx 'disable-model-invocation: true' "$skill/SKILL.md" || fail "Claude macro policy missing: $skill"
    grep -qx 'policy:' "$skill/agents/openai.yaml" || fail "Codex policy section missing: $skill"
    grep -qx '  allow_implicit_invocation: false' "$skill/agents/openai.yaml" || fail "Codex macro policy missing: $skill"
    ! grep -q 'allow_implicit_invocation: *true' "$skill/agents/openai.yaml" || fail "Codex policy also allows implicit invocation: $skill"
  done
  for skill in "$ROOT"/skills/*; do
    [ -f "$skill/agents/openai.yaml" ] || continue
    short="$(sed -n 's/^ *short_description: *"\{0,1\}\(.*[^"]\)"\{0,1\}$/\1/p' "$skill/agents/openai.yaml" | head -1)"
    [ "${#short}" -le 64 ] || fail "short_description over 64 chars (${#short}): $skill"
  done
  pass "skill names and explicit-only macro metadata"
}

test_iso_runtime() {
  local id_a="ai-skills-test-${RUN_ID}-a" id_b off_a off_b n ports_a ports_b log code victim
  local native_dir="$TEST_ROOT/native-key" key_a key_b key_script key_dependency
  local key_explicit key_explicit_script
  off_a=$(( 0x$(printf '%s' "$id_a" | shasum | cut -c1-3) % 60 ))
  for n in $(seq 1 1000); do
    id_b="ai-skills-test-${RUN_ID}-$n"
    off_b=$(( 0x$(printf '%s' "$id_b" | shasum | cut -c1-3) % 60 ))
    [ "$off_a" -ne "$off_b" ] || break
  done
  ISO_IDS+=("$id_a" "$id_b")
  ports_a="$(ISO_WORKTREE="$id_a" bash -c 'source "$1"; iso_init >/dev/null; printf "%s,%s,%s,%s,%s,%s" "$ISO_METRO_PORT" "$ISO_IDB_PORT" "$ISO_API_PORT" "$ISO_FBAUTH_PORT" "$ISO_WEB_PORT" "$ISO_ADB_PORT"' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh")"
  ports_b="$(ISO_WORKTREE="$id_b" bash -c 'source "$1"; iso_init >/dev/null; printf "%s,%s,%s,%s,%s,%s" "$ISO_METRO_PORT" "$ISO_IDB_PORT" "$ISO_API_PORT" "$ISO_FBAUTH_PORT" "$ISO_WEB_PORT" "$ISO_ADB_PORT"' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh")"
  [ "$ports_a" != "$ports_b" ] || fail "distinct identities pinned identical ports"
  mkdir -p "$native_dir"
  git -C "$native_dir" init -q
  printf '%s\n' '{"name":"fixture"}' > "$native_dir/package.json"
  printf '%s\n' 'lock-a' > "$native_dir/yarn.lock"
  key_a="$(cd "$native_dir" && bash -c 'source "$1"; iso_native_key' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh")"
  key_explicit="$(cd "$native_dir" && bash -c 'source "$1"; iso_native_key package.json yarn.lock' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh")"
  printf '%s\n' '{"name":"fixture","scripts":{"start":"changed"}}' > "$native_dir/package.json"
  key_script="$(cd "$native_dir" && bash -c 'source "$1"; iso_native_key' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh")"
  key_explicit_script="$(cd "$native_dir" && bash -c 'source "$1"; iso_native_key package.json yarn.lock' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh")"
  [ "$key_a" = "$key_script" ] || fail "native cache fingerprint was invalidated by a script-only edit"
  [ "$key_explicit" = "$key_explicit_script" ] \
    || fail "explicit native cache fingerprint was invalidated by a script-only edit"
  printf '%s\n' '{"name":"fixture","dependencies":{"expo":"1.0.0"}}' > "$native_dir/package.json"
  key_dependency="$(cd "$native_dir" && bash -c 'source "$1"; iso_native_key' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh")"
  [ "$key_script" != "$key_dependency" ] || fail "native cache fingerprint ignored a dependency change"
  printf '%s\n' 'lock-b' > "$native_dir/yarn.lock"
  key_b="$(cd "$native_dir" && bash -c 'source "$1"; iso_native_key' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh")"
  [ "$key_a" != "$key_b" ] || fail "native cache fingerprint ignored a changed lockfile"
  bash -c 'source "$1"; iso_doctor web >/dev/null' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh" \
    || fail "non-mutating runtime doctor rejected available base tools"
  # gh and jq are what pr, pr-ready and the installer's settings merge call: the doctor must name each when absent.
  for tool in gh jq; do
    bare="$(mktemp -d)"
    ln -s "$(command -v bash)" "$bare/bash"
    for f in /usr/bin/* /bin/*; do [ "${f##*/}" = "$tool" ] || ln -sf "$f" "$bare/${f##*/}" 2>/dev/null || true; done
    for need in git gh jq shasum lsof python3; do
      [ "$need" = "$tool" ] || [ -e "$bare/$need" ] || ln -sf "$(command -v "$need")" "$bare/$need"
    done
    doctor_out="$(PATH="$bare" bash -c 'source "$1"; iso_doctor web' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh" 2>&1)" \
      && fail "runtime doctor passed without $tool"
    case "$doctor_out" in *"missing: $tool"*) ;; *) fail "runtime doctor did not name $tool: $doctor_out" ;; esac
    find "$bare" -depth -delete
  done
  ISO_WORKTREE="$id_a" bash -c '
    source "$1"; iso_init >/dev/null
    started=$SECONDS
    ISO_READY_TIMEOUT=10 ISO_BUNDLER_CMD="exit 7" iso_metro_up >/dev/null 2>&1 && exit 1
    elapsed=$((SECONDS-started))
    iso_down >/dev/null 2>&1
    [ "$elapsed" -lt 5 ]
  ' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh" \
    || fail "failed bundler stayed hidden behind the full readiness timeout"
  ISO_WORKTREE="$id_b" bash -c '
    source "$1"; iso_init >/dev/null
    ISO_READY_TIMEOUT=0 ISO_BUNDLER_CMD='\''trap "" TERM; while :; do sleep 60; done'\'' iso_metro_up >/dev/null
    pid="$(cat "$ISO_SCRATCH/metro.pid")"
    ISO_TEARDOWN_GRACE_TICKS=2
    iso_down >/dev/null
    wait "$pid" 2>/dev/null || true
    attempt=0
    while kill -0 -- "-$pid" 2>/dev/null && [ "$attempt" -lt 20 ]; do
      attempt=$((attempt+1)); sleep 0.05
    done
    ! kill -0 -- "-$pid" 2>/dev/null || exit 1

    iso_init >/dev/null
    printf "%s\n" "$$" > "$ISO_SCRATCH/stale.pid"
    printf "%s\n" "not-this-process" > "$ISO_SCRATCH/stale.started"
    iso_down >/dev/null 2>&1
  ' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh" 2>/dev/null \
    || fail "iso_down leaked a process group or signalled a reused PID"

  victim="ai-skills-test-victim-$RUN_ID"
  set +e
  ISO_WORKTREE="../$victim" bash -c 'source "$1"; iso_init' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh" >/dev/null 2>&1
  code=$?
  set -e
  [ "$code" -ne 0 ] && [ ! -e "/tmp/$victim" ] || fail "unsafe ISO_WORKTREE escaped scratch root"

  log="$TEST_ROOT/simctl.log"
  ISO_WORKTREE="$id_a" CALL_LOG="$log" bash -c '
    source "$1"; iso_init >/dev/null
    printf "%s\n" 00000000-0000-0000-0000-000000000001 > "$ISO_SCRATCH/udid"
    _iso_simctl(){ printf "%s\n" "$*" >> "$CALL_LOG"; }
    iso_down >/dev/null
  ' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh"
  grep -qx 'delete 00000000-0000-0000-0000-000000000001' "$log" || fail "recorded simulator was not deleted"
  ! grep -qx 'delete unavailable' "$log" || fail "teardown issued global simulator delete"
  # Non-bash shells must be refused before iso_init can half-run.
  set +e
  bash -c 'unset BASH_VERSION; source "$1"' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh" >/dev/null 2>&1
  code=$?
  set -e
  [ "$code" -ne 0 ] || fail "iso-env.sh accepted a non-bash shell"
  if command -v zsh >/dev/null; then
    ! zsh -c 'source "$1" 2>/dev/null && typeset -f iso_init >/dev/null' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh" \
      || fail "iso-env.sh defined its functions under zsh"
  fi

  # Without an identity, provisioning must refuse rather than adopt another agent's booted device.
  ISO_WORKTREE="$id_a" bash -c '
    source "$1"
    _iso_simctl(){ [ "$1 $2" = "list devices" ] && printf "    ci-other-agent (00000000-0000-0000-0000-000000000009) (Booted) \n"; }
    ISO_TAG="" iso_ios_up dtype rt >/dev/null 2>&1 && exit 1
    [ -z "${ISO_UDID:-}" ] || exit 1
    ISO_TAG="ci-" iso_ios_up dtype rt >/dev/null 2>&1 && exit 1
    [ -z "${ISO_UDID:-}" ]
  ' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh" || fail "iso_ios_up adopted a device without an identity"

  # Reuse matches the exact device name only, never a prefix or suffix of another agent's.
  ISO_WORKTREE="$id_a" bash -c '
    source "$1"; iso_init >/dev/null
    _iso_simctl(){
      case "$1" in
        list) printf "    x%s (00000000-0000-0000-0000-00000000000a) (Booted) \n    %s-b (00000000-0000-0000-0000-00000000000b) (Booted) \n    %s (00000000-0000-0000-0000-00000000000c) (Booted) \n" "$ISO_TAG" "$ISO_TAG" "$ISO_TAG" ;;
        *) return 1 ;;
      esac
    }
    iso_ios_up dtype rt >/dev/null
    [ "$ISO_UDID" = 00000000-0000-0000-0000-00000000000c ]
  ' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh" || fail "iso_ios_up reused a device whose name only contains the tag"

  cleanup_iso "$id_a"; cleanup_iso "$id_b"
  ISO_IDS=()
  pass "atomic port leases, identity validation, and identity-only teardown"
}

test_idb_child_environment() {
  local bin="$TEST_ROOT/idb-bin" fixture_home="$TEST_ROOT/idb-home"
  local fixture_tmp="$TEST_ROOT/idb-tmp" log="$TEST_ROOT/companion.log"
  local expected='keys=DEVELOPER_DIR,HOME,LANG,LC_ALL,LC_CTYPE,LOGNAME,PATH,SHELL,TMPDIR,USER'
  mkdir -p "$bin" "$fixture_home" "$fixture_tmp"
  printf '%s' "$fixture_home" > "$fixture_home/expected-path"
  printf '%s' "$fixture_tmp" > "$fixture_tmp/expected-path"
  cat > "$bin/idb" <<'PERL'
#!/usr/bin/perl
sub path_ok {
  my ($path) = @_;
  open my $marker, '<', "$path/expected-path" or return 0;
  my $expected = <$marker>;
  close $marker;
  return $path eq $expected;
}
my $bin = $0;
$bin =~ s{/[^/]+$}{};
print "keys=", join(",", sort keys %ENV), "\n";
print "developer_dir_ok=", ($ENV{DEVELOPER_DIR} eq "/synthetic/Developer" ? "True" : "False"), "\n";
print "home_ok=", (path_ok($ENV{HOME}) ? "True" : "False"), "\n";
print "tmpdir_ok=", (path_ok($ENV{TMPDIR}) ? "True" : "False"), "\n";
print "path_ok=", (index($ENV{PATH}, "$bin:") == 0 ? "True" : "False"), "\n";
print "args=", join(" ", @ARGV), "\n";
PERL
  cp "$bin/idb" "$bin/idb_companion"
  chmod +x "$bin/idb" "$bin/idb_companion"

  OPENAI_API_KEY=synthetic-secret NPM_TOKEN=synthetic-secret UNRELATED_CONFIG=synthetic-secret \
    HOME="$fixture_home" TMPDIR="$fixture_tmp" PATH="$bin:$PATH" LANG=C LC_ALL=C LC_CTYPE=C \
    bash -c '
      source "$1"
      ISO_EVIDENCE="$2" ISO_UDID=synthetic-udid ISO_IDB_PORT=10999
      _iso_xcode_shim() { printf /synthetic/Developer; }
      iso_touch() { :; }
      _iso_spawn_group() { local name="$1" log="$2"; shift 2; "$@" > "$log"; }
      _iso_wait_port() { :; }
      _iso_idb ui describe-all --udid "$ISO_UDID" > "$2/idb-client.out"
      iso_idb_up >/dev/null
    ' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh" "$TEST_ROOT" \
    || fail "idb fixture could not launch both child paths"

  for log in "$TEST_ROOT/idb-client.out" "$log"; do
    grep -qx "$expected" "$log" || fail "idb child inherited an unapproved environment key"
    grep -qx 'developer_dir_ok=True' "$log" || fail "idb child lost computed DEVELOPER_DIR"
    grep -qx 'home_ok=True' "$log" || fail "idb child lost fixture HOME"
    grep -qx 'tmpdir_ok=True' "$log" || fail "idb child lost fixture TMPDIR"
    grep -qx 'path_ok=True' "$log" || fail "idb child lost fixture PATH"
  done
  grep -qx 'args=ui describe-all --udid synthetic-udid' "$TEST_ROOT/idb-client.out" \
    || fail "idb client lost targeted arguments"
  grep -qx 'args=--udid synthetic-udid --grpc-port 10999' "$log" \
    || fail "idb companion lost targeted arguments"
  pass "idb client and companion receive only safe process settings"
}

test_idb_companion_reuse_and_env() {
  local id="ai-skills-test-${RUN_ID}-idb" bin="$TEST_ROOT/idbr-bin" other_bin="$TEST_ROOT/idbr-other-bin"
  local dump="$bin/companion-env.dump" cmd_record="$TEST_ROOT/idbr-cmd" err="$TEST_ROOT/idbr-err"
  local first second="" second_ok=0 keys attempt=0
  ISO_IDS+=("$id")
  mkdir -p "$bin" "$other_bin"
  # Real spawn, no device: the companion records the environment it was handed, then idles.
  cat > "$bin/idb_companion" <<'PERL'
#!/usr/bin/perl
(my $dir = $0) =~ s{/[^/]+$}{};
open my $out, '>', "$dir/companion-env.dump" or die $!;
print $out "$_=$ENV{$_}\n" for sort keys %ENV;
close $out;
exec 'sleep', '300';
PERL
  printf '#!/bin/sh\nexit 0\n' > "$bin/idb"
  chmod +x "$bin/idb_companion" "$bin/idb"

  first="$(SECRET_CANARY=x ISO_WORKTREE="$id" PATH="$bin:$PATH" bash -c '
    source "$1"; iso_init >/dev/null
    ISO_UDID=synthetic-udid
    _iso_xcode_shim() { printf /synthetic/Developer; }
    _iso_wait_port() { :; }
    iso_idb_up >/dev/null || exit 1
    cat "$ISO_SCRATCH/companion.pid"
  ' _ "$ISO_ENV")" || fail "iso_idb_up could not start a fake companion"

  # Every tool call is a fresh shell whose PATH may differ.
  second="$(SECRET_CANARY=x ISO_WORKTREE="$id" PATH="$other_bin:$bin:$PATH" bash -c '
    source "$1"; iso_init >/dev/null
    ISO_UDID=synthetic-udid
    _iso_xcode_shim() { printf /synthetic/Developer; }
    _iso_wait_port() { :; }
    iso_idb_up >/dev/null 2>"$2" || exit 1
    cp "$ISO_SCRATCH/companion.cmd" "$3"
    cat "$ISO_SCRATCH/companion.pid"
  ' _ "$ISO_ENV" "$err" "$cmd_record")" && second_ok=1
  while [ ! -s "$dump" ] && [ "$attempt" -lt 50 ]; do attempt=$((attempt+1)); sleep 0.1; done

  ISO_WORKTREE="$id" bash -c '
    source "$1"; iso_init >/dev/null; adb() { :; }; iso_down >/dev/null
  ' _ "$ISO_ENV" || fail "teardown after the fake companion failed"
  ! kill -0 -- "-$first" 2>/dev/null || fail "the fake companion survived iso_down"
  cleanup_iso "$id"

  [ "$second_ok" = 1 ] || fail "a second iso_idb_up with a changed PATH was refused: $(cat "$err")"
  [ "$second" = "$first" ] || fail "a second iso_idb_up with a changed PATH replaced the companion"
  ! grep -qF "$other_bin" "$cmd_record" || fail "the recorded spawn command carries a per-call PATH"
  [ -s "$dump" ] || fail "the fake companion never recorded its environment"
  keys="$(cut -d= -f1 "$dump" | tr '\n' ' ')"
  [ "$keys" = 'DEVELOPER_DIR HOME LANG LC_ALL LC_CTYPE LOGNAME PATH SHELL TMPDIR USER ' ] \
    || fail "the companion inherited an unapproved environment: $keys"
  ! grep -q SECRET_CANARY "$dump" || fail "the companion inherited a non-allowlisted secret"
  grep -qx 'DEVELOPER_DIR=/synthetic/Developer' "$dump" || fail "the companion lost the computed DEVELOPER_DIR"
  pass "a real companion spawn is reused across PATH changes and receives only allowlisted keys"
}

test_idb_requires_developer_dir() {
  local id="ai-skills-test-${RUN_ID}-idbdev" bin="$TEST_ROOT/idbdev-bin" ran
  ISO_IDS+=("$id")
  mkdir -p "$bin"
  printf '#!/bin/sh\nexit 0\n' > "$bin/idb"
  printf '#!/bin/sh\nexec sleep 300\n' > "$bin/idb_companion"
  chmod +x "$bin/idb" "$bin/idb_companion"
  ran="$(ISO_WORKTREE="$id" PATH="$bin:$PATH" bash -c '
    source "$1"; iso_init >/dev/null
    ISO_UDID=synthetic-udid
    _iso_xcode_shim() { return 1; }
    _iso_wait_port() { :; }
    iso_idb_up >/dev/null 2>&1 && echo companion-up
    _iso_idb ui describe-all >/dev/null 2>&1 && echo client-ran
    [ ! -e "$ISO_SCRATCH/companion.pid" ] || echo companion-spawned
    adb() { :; }; iso_down >/dev/null 2>&1
    exit 0
  ' _ "$ISO_ENV")"
  cleanup_iso "$id"
  [ -z "$ran" ] || fail "idb ran without a computed DEVELOPER_DIR: $ran"
  pass "idb client and companion both refuse to run without a computed DEVELOPER_DIR"
}

test_runtime_gc() {
  local id="ai-skills-test-gc-$RUN_ID" dir="$AGENT_GC_RUNTIME_ROOT/ai-skills-test-gc-$RUN_ID"
  local orphan="ai-skills-test-orphan-$RUN_ID" orphan_dir="$AGENT_GC_RUNTIME_ROOT/ai-skills-test-orphan-$RUN_ID"
  local orphan_lease="$AGENT_GC_RUNTIME_ROOT/.port-leases/65530" out
  ISO_WORKTREE="$id" bash -c '
    source "$1"; _ISO_ROOT="$AGENT_GC_RUNTIME_ROOT"; _ISO_LEASE_ROOT="$_ISO_ROOT/.port-leases"
    iso_init >/dev/null; iso_down >/dev/null
  ' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh"
  touch -t 202001010000 "$dir/.last-active"
  out="$(XDG_STATE_HOME="$TEST_ROOT/state-runtime" "$ROOT/scripts/agent-gc" sweep --days 1)"
  [ -d "$dir" ] || fail "dry-run removed runtime scratch"
  [ "$out" = "would remove inactive runtime: $dir" ] || fail "dry-run reported an unexpected runtime: $out"
  XDG_STATE_HOME="$TEST_ROOT/state-runtime" "$ROOT/scripts/agent-gc" sweep --apply --days 1 >/dev/null
  [ ! -e "$dir" ] || fail "applied sweep kept inactive managed runtime"

  mkdir -p "$orphan_dir" "$orphan_lease"
  printf 'ci-%s\n' "$orphan" > "$orphan_dir/.managed"
  touch -t 202001010000 "$orphan_dir/.last-active"
  printf '%s\n' "$orphan" > "$orphan_lease/owner"
  XDG_STATE_HOME="$TEST_ROOT/state-runtime" "$ROOT/scripts/agent-gc" sweep --apply --days 1 >/dev/null
  [ ! -e "$orphan_lease" ] || fail "collector leaked a lease acquired before ports.env"
  pass "runtime GC dry-run and 10-day apply path"
}

test_worktree_gc() {
  local repo="$TEST_ROOT/repo" wt="$TEST_ROOT/wt" dirty="$TEST_ROOT/wt-dirty"
  local active="$TEST_ROOT/wt-active" ignored="$TEST_ROOT/wt-ignored" purge="$TEST_ROOT/wt-purge"
  local state="$TEST_ROOT/state-worktree" gh_stub="$TEST_ROOT/gh-stub"
  git init -q "$repo"
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name Test
  printf 'base\n' > "$repo/tracked"
  printf 'ignored-data\n' > "$repo/.gitignore"
  git -C "$repo" add tracked .gitignore
  git -C "$repo" commit -qm base
  git -C "$repo" worktree add -qb feature "$wt"
  git -C "$repo" worktree add -qb feature-dirty "$dirty"
  git -C "$repo" worktree add -qb feature-active "$active"
  git -C "$repo" worktree add -qb feature-ignored "$ignored"
  git -C "$repo" worktree add -qb feature-purge "$purge"
  cat > "$gh_stub" <<'EOF'
#!/bin/sh
state=""
while [ "$#" -gt 0 ]; do
  if [ "$1" = --state ]; then shift; state="$1"; fi
  shift
done
if [ "$state" = open ]; then
  [ "${FAKE_OPEN_ERROR:-}" = 1 ] && exit 1
  [ "${FAKE_OPEN_STATE:-}" = OPEN ] && printf 'OPEN\n'
  exit 0
else
  printf 'MERGED\n'
fi
EOF
  chmod +x "$gh_stub"

  XDG_STATE_HOME="$state" "$ROOT/scripts/agent-gc" register-worktree "$wt" >/dev/null
  find "$state" -name last-active -exec touch -t 202001010000 {} +
  AGENT_GC_GH="$gh_stub" XDG_STATE_HOME="$state" \
    "$ROOT/scripts/agent-gc" sweep --apply --days 1 >/dev/null
  [ ! -e "$wt" ] || fail "collector kept clean terminal-PR worktree"

  XDG_STATE_HOME="$state" "$ROOT/scripts/agent-gc" register-worktree "$active" >/dev/null
  find "$state" -name last-active -exec touch -t 202001010000 {} +
  FAKE_OPEN_STATE=OPEN AGENT_GC_GH="$gh_stub" XDG_STATE_HOME="$state" \
    "$ROOT/scripts/agent-gc" sweep --apply --days 1 >/dev/null
  [ -d "$active" ] || fail "collector removed a reused branch with an open PR"
  XDG_STATE_HOME="$state" "$ROOT/scripts/agent-gc" forget-worktree "$active" >/dev/null

  XDG_STATE_HOME="$state" "$ROOT/scripts/agent-gc" register-worktree "$active" >/dev/null
  find "$state" -name last-active -exec touch -t 202001010000 {} +
  FAKE_OPEN_ERROR=1 AGENT_GC_GH="$gh_stub" XDG_STATE_HOME="$state" \
    "$ROOT/scripts/agent-gc" sweep --apply --days 1 >/dev/null
  [ -d "$active" ] || fail "collector treated a failed open-PR lookup as terminal"
  XDG_STATE_HOME="$state" "$ROOT/scripts/agent-gc" forget-worktree "$active" >/dev/null

  printf 'local state\n' > "$ignored/ignored-data"
  XDG_STATE_HOME="$state" "$ROOT/scripts/agent-gc" register-worktree "$ignored" >/dev/null
  find "$state" -name last-active -exec touch -t 202001010000 {} +
  AGENT_GC_GH="$gh_stub" XDG_STATE_HOME="$state" \
    "$ROOT/scripts/agent-gc" sweep --apply --days 1 >/dev/null
  [ -d "$ignored" ] || fail "collector removed ignored files without authorization"
  XDG_STATE_HOME="$state" "$ROOT/scripts/agent-gc" forget-worktree "$ignored" >/dev/null

  printf 'disposable state\n' > "$purge/ignored-data"
  XDG_STATE_HOME="$state" "$ROOT/scripts/agent-gc" register-worktree --purge-ignored "$purge" >/dev/null
  find "$state" -name last-active -exec touch -t 202001010000 {} +
  AGENT_GC_GH="$gh_stub" XDG_STATE_HOME="$state" \
    "$ROOT/scripts/agent-gc" sweep --apply --days 1 >/dev/null
  [ ! -e "$purge" ] || fail "collector kept explicitly disposable ignored files"

  XDG_STATE_HOME="$state" "$ROOT/scripts/agent-gc" register-worktree "$dirty" >/dev/null
  printf 'dirty\n' > "$dirty/untracked"
  find "$state" -name last-active -exec touch -t 202001010000 {} +
  AGENT_GC_GH="$gh_stub" XDG_STATE_HOME="$state" \
    "$ROOT/scripts/agent-gc" sweep --apply --days 1 >/dev/null
  [ -d "$dirty" ] || fail "collector removed dirty worktree"
  rm "$dirty/untracked"
  git -C "$repo" worktree remove "$dirty"
  git -C "$repo" branch -d feature-dirty >/dev/null
  git -C "$repo" worktree remove "$active"
  git -C "$repo" branch -d feature-active >/dev/null
  git -C "$repo" worktree remove --force "$ignored"
  git -C "$repo" branch -d feature-ignored >/dev/null
  pass "worktree GC preserves active/user state and purges explicitly disposable work"
}

test_codex_awake_hook() {
  local bin="$TEST_ROOT/awake-bin" tmp="$TEST_ROOT/awake-tmp" marker_dir supervisor pid attempt
  mkdir -p "$bin" "$tmp"
  cat > "$bin/caffeinate" <<'EOF'
#!/bin/sh
while [ "$#" -gt 0 ]; do
  if [ "$1" = -w ]; then shift; watched="$1"; fi
  shift
done
while kill -0 "$watched" 2>/dev/null; do sleep 0.1; done
EOF
  chmod +x "$bin/caffeinate"
  printf '%s\n' '{"hook_event_name":"UserPromptSubmit","session_id":"test-session"}' \
    | TMPDIR="$tmp" PATH="$bin:$PATH" AGENT_AWAKE_POLL=1 "$ROOT/hooks/agent-awake"
  marker_dir="$tmp/agent-awake.$(id -u)"
  [ -f "$marker_dir/markers/test-session" ] || fail "Codex awake hook did not acquire marker"
  supervisor="$marker_dir/supervisor.pid"
  [ -f "$supervisor" ] || fail "Codex awake hook did not start supervisor"
  pid="$(cat "$supervisor")"
  printf '%s\n' '{"hook_event_name":"Stop","session_id":"test-session"}' \
    | TMPDIR="$tmp" PATH="$bin:$PATH" AGENT_AWAKE_POLL=1 "$ROOT/hooks/agent-awake"
  for attempt in 1 2 3 4 5; do
    [ ! -e "$marker_dir/markers/test-session" ] && ! kill -0 "$pid" 2>/dev/null && break
    sleep 0.5
  done
  [ ! -e "$marker_dir/markers/test-session" ] || fail "Codex Stop did not release marker"
  ! kill -0 "$pid" 2>/dev/null || fail "Codex awake supervisor survived Stop"
  jq -e '.hooks.Stop[0].hooks[0].command == "$HOME/.local/bin/agent-awake"' \
    "$ROOT/hooks/codex-hooks.json" >/dev/null
  pass "Codex awake hook acquires and releases per session"
}

test_android_boot_and_wait() {
  local tmp="$TEST_ROOT/wait-tmp" code bin log summary
  mkdir -p "$tmp"
  bash -c '
    source "$1"
    ISO_SERIAL=emulator-6123
    ISO_ANDROID_BOOT_TIMEOUT=1
    calls=0
    adb() {
      case "$*" in
        *"get-state") printf "device\n"; return 0 ;;
        *"shell getprop sys.boot_completed") printf "1\r\n"; return 0 ;;
        *"shell cmd package list packages") return 0 ;;
      esac
      return 1
    }
    _iso_android_wait_boot
  ' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh" \
    || fail "android readiness helper did not wait through package-manager readiness"
  set +e
  bash -c '
    source "$1"
    ISO_SERIAL=emulator-6123
    ISO_ANDROID_BOOT_TIMEOUT=1
    adb() { return 1; }
    _iso_android_wait_boot
  ' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh" >/dev/null 2>&1
  code=$?
  set -e
  [ "$code" -ne 0 ] || fail "android readiness helper accepted a device that never appeared"

  bash -c '
    source "$1"
    ISO_SCRATCH="$2"; ISO_EVIDENCE="$2"; ISO_TAG=ci-ram; ISO_ADB_PORT=6124; ISO_METRO_PORT=8199
    iso_touch() { :; }
    iso_android_env() { :; }
    adb() { :; }
    sdkmanager() { :; }
    avdmanager() { :; }
    _iso_android_wait_boot() { :; }
    _iso_spawn_group() { shift 2; printf "%s\n" "$*" > "$ISO_SCRATCH/emulator-args"; }
    iso_android_up "system-images;android-36;google_apis;arm64-v8a" >/dev/null
  ' _ "$ROOT/skills/iso-runtime/scripts/iso-env.sh" "$tmp"
  grep -q -- "-memory 4096 " "$tmp/emulator-args" \
    || fail "android AVDs boot without the guest RAM that keeps large adb transfers from dropping"

  "$ROOT/scripts/agent-wait" command -- sh -c 'exit 0'
  set +e
  "$ROOT/scripts/agent-wait" command -- sh -c 'exit 23'
  code=$?
  set -e
  [ "$code" -eq 23 ] || fail "agent-wait did not preserve command exit status"

  bin="$tmp/bin"; log="$tmp/gh.log"; mkdir -p "$bin"
  cat > "$bin/gh" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$GH_LOG"
case "$*" in
  'pr checks 18 --watch '*--fail-fast*) exit 1 ;;
  'pr checks 18 --watch '*)
    # A failed gate is already terminal. The reviewer finishes during the watch.
    : > "$GH_LOG.reviewer-complete"
    exit 1
    ;;
  'pr checks 18')
    printf 'project gate\tfail\n'
    if [ -f "$GH_LOG.reviewer-complete" ]; then
      printf 'reviewer\tfail\n'
    else
      printf 'reviewer\tpending\n'
    fi
    exit 1
    ;;
esac
exit "${GH_EXIT:-0}"
EOF
  chmod +x "$bin/gh"
  GH_LOG="$log" PATH="$bin:$PATH" "$ROOT/scripts/agent-wait" ci 42
  GH_LOG="$log" PATH="$bin:$PATH" "$ROOT/scripts/agent-wait" pr-checks 17
  grep -qx 'run watch 42 --exit-status --interval 60' "$log" || fail "agent-wait used the wrong CI watch command"
  grep -qx 'run view 42 --json name,status,conclusion,url --jq {name,status,conclusion,url}' "$log" \
    || fail "agent-wait omitted the final CI summary"
  if summary=$(GH_LOG="$log" PATH="$bin:$PATH" "$ROOT/scripts/agent-wait" pr-checks 18); then
    fail "agent-wait lost the project gate failure"
  else
    code=$?
  fi
  [ "$code" -eq 1 ] || fail "agent-wait did not preserve the PR watch failure exit"
  [ "$summary" = $'project gate\tfail\nreviewer\tfail' ] \
    || fail "agent-wait returned before the reviewer finished: $summary"
  grep -qx 'pr checks 17 --watch --interval 60' "$log" || fail "agent-wait used the wrong PR watch command"
  grep -qx 'pr checks 17' "$log" || fail "agent-wait omitted the final PR check table"
  pass "android boot readiness and blocking waits"
}

test_iso_smoke() {
  local dir="$TEST_ROOT/smoke" stubs="$TEST_ROOT/smoke-stubs.sh" sdk="$TEST_ROOT/smoke-sdk" out code abi
  case "$(uname -m)" in arm64|aarch64) abi=arm64-v8a ;; *) abi=x86_64 ;; esac
  cat > "$stubs" <<'EOF'
ISO_SCRATCH="$SMOKE_DIR"; ISO_EVIDENCE="$SMOKE_DIR"; ISO_TAG=ci-smoke
ISO_SERIAL=emulator-6123; ISO_UDID=00000000-0000-0000-0000-000000000001
[ -z "${PRE_DEVICE:-}" ] || : > "$SMOKE_DIR/device"
iso_touch() { :; }
iso_down() { echo down >> "$SMOKE_DIR/calls"; [ -n "${KEEP_DEVICE:-}" ] || rm -f "$SMOKE_DIR/device"; }
iso_ios_up() { echo up >> "$SMOKE_DIR/calls"; : > "$SMOKE_DIR/device"; }
iso_ios_launch() { :; }
xcrun() { :; }
if [ -n "${NO_RUNTIME:-}" ]; then _iso_pick_ios() { :; }; else _iso_pick_ios() { printf 'rt\ndtype\n'; }; fi
iso_android_up() { echo up >> "$SMOKE_DIR/calls"; : > "$SMOKE_DIR/device"; }
_iso_simctl() {
  case "$1" in
    list) [ ! -f "$SMOKE_DIR/device" ] || printf '    %s (00000000-0000-0000-0000-000000000001) (Booted) \n' "$ISO_TAG" ;;
    spawn) [ -n "${NO_SETTINGS:-}" ] || printf '123\t0\tUIKitApplication:com.apple.Preferences[ac10][rb-legacy]\n' ;;
  esac
}
if [ -z "${NO_SDK:-}" ]; then
  adb() {
    case "$*" in
      *get-state) [ -f "$SMOKE_DIR/device" ] && echo device ;;
      *"am start"*) [ -n "${NO_SETTINGS:-}" ] || printf 'Status: ok\n' ;;
    esac
  }
  avdmanager() { :; }; emulator() { :; }; sdkmanager() { :; }
fi
EOF
  run_smoke() {  # run_smoke PLATFORM [VAR=value ...]: output in $out, status in $code, state in $dir
    local platform="$1"; shift
    rm -rf "$dir"; mkdir -p "$dir" "$sdk/system-images"
    set +e
    out="$(env -u ISO_TAG SMOKE_DIR="$dir" ANDROID_HOME="$sdk" "$@" \
      bash -c 'source "$1"; source "$2"; iso_smoke "$3"' _ "$ISO_ENV" "$stubs" "$platform" 2>&1)"
    code=$?
    set -e
  }
  calls() { cat "$dir/calls" 2>/dev/null | tr '\n' ' '; }

  run_smoke ios
  [ "$code" -eq 0 ] && [ "$(calls)" = "up down " ] && [ ! -f "$dir/device" ] \
    && printf '%s' "$out" | grep -q 'iso_smoke ios: ok' || fail "iOS smoke did not boot, check and tear down: $code $out"
  run_smoke ios NO_RUNTIME=1
  [ "$code" -eq 3 ] && printf '%s' "$out" | grep -q 'NO_IOS_RUNTIME' && [ -z "$(calls)" ] \
    || fail "a missing iOS runtime was not a named exit-3 error before anything booted: $code $out"
  run_smoke ios PRE_DEVICE=1
  [ "$code" -eq 2 ] && printf '%s' "$out" | grep -q 'DEVICE_EXISTS' && [ -f "$dir/device" ] && [ -z "$(calls)" ] \
    || fail "smoke adopted or tore down a device the identity already had: $code $out"
  run_smoke ios NO_SETTINGS=1
  [ "$code" -eq 1 ] && printf '%s' "$out" | grep -q 'NO_RESPONSE' && [ "$(calls)" = "up down " ] \
    || fail "an unresponsive device was not reported and torn down: $code $out"
  run_smoke ios KEEP_DEVICE=1
  [ "$code" -eq 1 ] && printf '%s' "$out" | grep -q 'DEVICE_LEFT' \
    || fail "a device surviving iso_down passed the smoke: $code $out"

  run_smoke android
  [ "$code" -eq 3 ] && printf '%s' "$out" | grep -q 'NO_ANDROID_SYSTEM_IMAGE' && [ -z "$(calls)" ] \
    || fail "a missing Android system image was not a named exit-3 error: $code $out"
  run_smoke android NO_SDK=1 PATH=/usr/bin:/bin
  [ "$code" -eq 3 ] && printf '%s' "$out" | grep -q 'NO_ANDROID_SDK' && [ -z "$(calls)" ] \
    || fail "a missing Android SDK was not a named exit-3 error: $code $out"
  mkdir -p "$sdk/system-images/android-36/google_apis/$abi"
  run_smoke android
  [ "$code" -eq 0 ] && [ "$(calls)" = "up down " ] && [ ! -f "$dir/device" ] \
    || fail "Android smoke did not boot, check and tear down: $code $out"
  run_smoke android NO_SETTINGS=1
  [ "$code" -eq 1 ] && printf '%s' "$out" | grep -q 'NO_RESPONSE' && [ "$(calls)" = "up down " ] \
    || fail "an unresponsive emulator was not reported and torn down: $code $out"

  set +e
  out="$(env -u ISO_TAG bash -c 'source "$1"; iso_smoke ios' _ "$ISO_ENV" 2>&1)"
  code=$?
  set -e
  [ "$code" -eq 2 ] && printf '%s' "$out" | grep -q 'run iso_init first' \
    || fail "iso_smoke ran without an identity: $code $out"
  set +e
  out="$(env -u ISO_TAG bash -c 'source "$1"; iso_smoke windows' _ "$ISO_ENV" 2>&1)"
  code=$?
  set -e
  [ "$code" -eq 2 ] && printf '%s' "$out" | grep -q 'usage: iso_smoke' || fail "iso_smoke accepted an unknown platform: $code $out"
  pass "iso_smoke: boots, checks and tears down; refuses and names every missing prerequisite"
}

test_scheduler() {
  skip_unless_darwin "launchd scheduler" || return 0
  local home="$TEST_ROOT/scheduler-home" launch="$TEST_ROOT/launchctl"
  local bin="$TEST_ROOT/scheduler tools & bin" repo="$TEST_ROOT/scheduler-repo"
  local wt="$TEST_ROOT/scheduler-wt" plist before
  plist="$home/Library/LaunchAgents/com.hwhh.ai-skills-gc.plist"
  mkdir -p "$home/.local/bin" "$bin"
  ln -s "$ROOT/scripts/agent-gc" "$home/.local/bin/agent-gc"
  cat > "$launch" <<'EOF'
#!/bin/sh
exit 0
EOF
  printf '#!/bin/sh\nprintf "OPEN\\n"\n' > "$bin/gh"
  chmod +x "$launch" "$bin/gh"
  HOME="$home" PATH="$bin:$PATH" AGENT_GC_GH=gh AGENT_GC_LAUNCHCTL="$launch" \
    "$ROOT/scripts/agent-gc" install-scheduler >/dev/null
  plutil -lint "$plist" >/dev/null

  git init -q "$repo"
  git -C "$repo" -c user.email=test@example.com -c user.name=Test commit --allow-empty -qm base
  git -C "$repo" worktree add -qb scheduler-feature "$wt"
  HOME="$home" XDG_STATE_HOME="$home/.local/state" \
    "$ROOT/scripts/agent-gc" register-worktree "$wt" >/dev/null
  find "$home/.local/state" -name last-active -exec touch -t 202001010000 {} +
  python3 - "$plist" "$home" "$wt" <<'PY'
import os
import plistlib
import subprocess
import sys

with open(sys.argv[1], "rb") as source:
    job = plistlib.load(source)
env = {"HOME": sys.argv[2], "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"}
if "AGENT_GC_RUNTIME_ROOT" in os.environ:
    env["AGENT_GC_RUNTIME_ROOT"] = os.environ["AGENT_GC_RUNTIME_ROOT"]
env.update(job.get("EnvironmentVariables", {}))
args = [arg for arg in job["ProgramArguments"] if arg != "--apply"]
result = subprocess.run(args + ["--days", "1"], env=env, text=True, capture_output=True, check=True)
assert f"keep worktree (PR open): {os.path.realpath(sys.argv[3])}" in result.stdout, result.stdout
PY
  before="$(shasum -a 256 "$plist")"
  if HOME="$home" AGENT_GC_GH="$bin/missing-gh" AGENT_GC_LAUNCHCTL="$launch" \
    "$ROOT/scripts/agent-gc" install-scheduler >"$TEST_ROOT/scheduler-error" 2>&1; then
    fail "scheduler installation accepted an unavailable gh"
  fi
  grep -q 'gh unavailable' "$TEST_ROOT/scheduler-error" || fail "missing gh error was not reported"
  [ "$before" = "$(shasum -a 256 "$plist")" ] || fail "failed installation replaced the scheduler"
  pass "daily collector resolves gh outside the scheduled PATH and rejects missing gh"
}

ISO_ENV="$ROOT/skills/iso-runtime/scripts/iso-env.sh"

test_publish_fails_closed() {
  local marker="$TEST_ROOT/publish-called" code
  printf 'png' > "$TEST_ROOT/shot.png"
  set +e
  ISO_EVIDENCE_REPO="" MARKER="$marker" bash -c '
    source "$1"; gh() { touch "$MARKER"; }
    iso_publish "$2" shot.png
  ' _ "$ISO_ENV" "$TEST_ROOT/shot.png" >/dev/null 2>&1
  code=$?
  set -e
  [ "$code" -ne 0 ] && [ ! -e "$marker" ] || fail "iso_publish uploaded without an explicit ISO_EVIDENCE_REPO"
  pass "iso_publish refuses to upload without an explicit evidence repo"
}

test_publish_large_png() {
  local bin="$TEST_ROOT/publish-bin" png="$TEST_ROOT/large.png" url err="$TEST_ROOT/publish-err"
  mkdir -p "$bin"
  # An external gh, so the request crosses a real exec and its argument-size limit.
  cat > "$bin/gh" <<'EOF'
#!/bin/sh
[ -z "${GH_FAIL:-}" ] || { echo "HTTP 422: synthetic rejection" >&2; exit 1; }
while [ "$#" -gt 0 ]; do
  [ "$1" = --input ] && cp "$2" "$GH_BODY"
  shift
done
EOF
  chmod +x "$bin/gh"
  head -c 1300000 /dev/urandom > "$png"
  url="$(PATH="$bin:$PATH" ISO_EVIDENCE_REPO=owner/evidence GH_BODY="$TEST_ROOT/publish-body.json" bash -c '
    source "$1"; iso_publish "$2" large.png
  ' _ "$ISO_ENV" "$png")" || fail "iso_publish failed on a 1.3 MB screenshot"
  case "$url" in https://raw.githubusercontent.com/owner/evidence/main/*large.png) ;;
    *) fail "iso_publish returned an unexpected URL: $url" ;; esac
  python3 - "$TEST_ROOT/publish-body.json" "$png" <<'PY' || fail "iso_publish body did not carry the exact image bytes"
import base64, json, sys
body = json.load(open(sys.argv[1]))
assert body["message"].startswith("evidence: ")
assert base64.b64decode(body["content"]) == open(sys.argv[2], "rb").read()
PY
  if PATH="$bin:$PATH" ISO_EVIDENCE_REPO=owner/evidence GH_FAIL=1 GH_BODY=/dev/null bash -c '
    source "$1"; iso_publish "$2" large.png
  ' _ "$ISO_ENV" "$png" >/dev/null 2>"$err"; then
    fail "iso_publish reported success for a rejected upload"
  fi
  grep -q 'HTTP 422: synthetic rejection' "$err" || fail "iso_publish hid the upload error"
  pass "iso_publish uploads screenshots above ARG_MAX and surfaces upload errors"
}

test_recorded_udid_wins() {
  local id="ai-skills-test-${RUN_ID}-udid" log="$TEST_ROOT/udid-simctl.log"
  local mine=00000000-0000-0000-0000-0000000000cc other=00000000-0000-0000-0000-0000000000bb
  ISO_IDS+=("$id")
  ISO_WORKTREE="$id" MINE="$mine" bash -c '
    source "$1"; iso_init >/dev/null; printf "%s\n" "$MINE" > "$ISO_SCRATCH/udid"
  ' _ "$ISO_ENV"
  ISO_WORKTREE="$id" ISO_UDID="$other" MINE="$mine" CALL_LOG="$log" bash -c '
    source "$1"; iso_init >/dev/null
    [ "$ISO_UDID" = "$MINE" ] || exit 1
    _iso_simctl() { printf "%s\n" "$*" >> "$CALL_LOG"; }
    iso_down >/dev/null
  ' _ "$ISO_ENV" || fail "an inherited ISO_UDID displaced this identity's recorded simulator"
  grep -qx "shutdown $mine" "$log" || fail "teardown deleted the simulator without shutting it down"
  grep -qx "delete $mine" "$log" || fail "teardown skipped the recorded simulator"
  ! grep -q "$other" "$log" || fail "teardown touched an inherited simulator it does not own"
  : > "$log"
  ISO_WORKTREE="$id" OTHER="$other" MINE="$mine" CALL_LOG="$log" bash -c '
    source "$1"; iso_init >/dev/null; printf "%s\n" "$MINE" > "$ISO_SCRATCH/udid"
    ISO_UDID="$OTHER"
    _iso_simctl() { printf "%s\n" "$*" >> "$CALL_LOG"; }
    iso_down >/dev/null
  ' _ "$ISO_ENV"
  grep -qx "delete $mine" "$log" && ! grep -q "$other" "$log" \
    || fail "iso_down preferred a shell ISO_UDID over the recorded simulator"
  : > "$log"
  ISO_WORKTREE="$id" ISO_UDID="$other" CALL_LOG="$log" bash -c '
    source "$1"; iso_init >/dev/null
    [ -z "${ISO_UDID:-}" ] || exit 1
    _iso_simctl() { printf "%s\n" "$*" >> "$CALL_LOG"; }
    iso_down >/dev/null
  ' _ "$ISO_ENV" || fail "an inherited ISO_UDID survived iso_init without a recorded simulator"
  [ ! -s "$log" ] || fail "teardown without a recorded simulator still called simctl"
  cleanup_iso "$id"
  pass "only this identity's recorded simulator is driven and deleted"
}

test_boot_and_teardown_failures() {
  local id="ai-skills-test-${RUN_ID}-boot" udid=00000000-0000-0000-0000-0000000000dd code
  ISO_IDS+=("$id")
  for failing in boot bootstatus; do
    set +e
    ISO_WORKTREE="$id" UDID="$udid" FAILING="$failing" bash -c '
      source "$1"; iso_init >/dev/null
      _iso_simctl() {
        case "$1" in
          list) ;;
          create) printf "%s\n" "$UDID" ;;
          "$FAILING") return 1 ;;
        esac
      }
      iso_ios_up dtype rt
    ' _ "$ISO_ENV" >/dev/null 2>&1
    code=$?
    set -e
    [ "$code" -ne 0 ] || fail "iso_ios_up reported success after simctl $failing failed"
    [ "$(cat "/tmp/iso-ci/$id/udid")" = "$udid" ] || fail "a failed boot lost the simulator record"
  done
  set +e
  ISO_WORKTREE="$id" UDID="$udid" bash -c '
    source "$1"; iso_init >/dev/null
    _iso_simctl() {
      case "$1" in
        list) printf "    %s (%s) (Booted) \n" "$ISO_TAG" "$UDID" ;;
        bootstatus) return 1 ;;
      esac
    }
    iso_ios_up dtype rt
  ' _ "$ISO_ENV" >/dev/null 2>&1
  code=$?
  set -e
  [ "$code" -ne 0 ] || fail "a retried iso_ios_up reused a Booted simulator that never finished booting"
  set +e
  ISO_WORKTREE="$id" UDID="$udid" bash -c '
    source "$1"; iso_init >/dev/null
    _iso_simctl() {
      case "$1" in
        delete) echo "synthetic delete failure" >&2; return 1 ;;
        list) printf "    %s (%s) (Shutdown) \n" "$ISO_TAG" "$UDID" ;;
      esac
    }
    iso_down
  ' _ "$ISO_ENV" >/dev/null 2>&1
  code=$?
  set -e
  [ "$code" -ne 0 ] || fail "iso_down reported success while the simulator still exists"
  [ -f "/tmp/iso-ci/$id/udid" ] || fail "a failed delete dropped the simulator record"
  [ -f "/tmp/iso-ci/$id/ports.env" ] || fail "a failed delete released the runtime's leases"
  ISO_WORKTREE="$id" bash -c '
    source "$1"; iso_init >/dev/null
    _iso_simctl() { case "$1" in delete) return 1 ;; esac; }
    iso_down
  ' _ "$ISO_ENV" >/dev/null 2>&1 || fail "iso_down failed although the simulator was already gone"
  [ ! -f "/tmp/iso-ci/$id/udid" ] || fail "teardown kept the record of a simulator that is gone"
  cleanup_iso "$id"
  pass "simulator boot and delete failures are reported, keeping the record for a retry"
}

test_no_duplicate_spawns() {
  local id="ai-skills-test-${RUN_ID}-spawn" marker="$TEST_ROOT/avdmanager-called" first second
  ISO_IDS+=("$id")
  first="$(ISO_WORKTREE="$id" bash -c '
    source "$1"; iso_init >/dev/null
    iso_background sleeper sleep 300 >/dev/null
    cat "$ISO_SCRATCH/sleeper.pid"
  ' _ "$ISO_ENV")"
  second="$(ISO_WORKTREE="$id" bash -c '
    source "$1"; iso_init >/dev/null
    iso_background sleeper sleep 300 >/dev/null 2>&1
    iso_background sleeper sleep 299 >/dev/null 2>&1 && exit 1
    ISO_READY_TIMEOUT=1 ISO_BUNDLER_CMD="sleep 300" iso_metro_up >/dev/null 2>&1
    metro="$(cat "$ISO_SCRATCH/metro.pid")"
    ISO_READY_TIMEOUT=1 ISO_BUNDLER_CMD="sleep 300" iso_metro_up >/dev/null 2>&1
    [ "$metro" = "$(cat "$ISO_SCRATCH/metro.pid")" ] || exit 1
    printf "%s %s" "$(cat "$ISO_SCRATCH/sleeper.pid")" "$metro"
  ' _ "$ISO_ENV")" || fail "a retried spawn started a second process or silently ignored a changed command"
  [ "${second%% *}" = "$first" ] || fail "a repeated iso_background replaced the live process record"
  ISO_WORKTREE="$id" FIRST="$first" bash -c '
    source "$1"; iso_init >/dev/null
    rm "$ISO_SCRATCH/sleeper.cmd"                 # a record written before commands were recorded
    iso_background sleeper sleep 299 >/dev/null 2>&1 || exit 1
    [ "$(cat "$ISO_SCRATCH/sleeper.pid")" = "$FIRST" ]
  ' _ "$ISO_ENV" || fail "a live process recorded without its command was not reused"
  ISO_WORKTREE="$id" MARKER="$marker" ADB_LOG="$TEST_ROOT/adb.log" bash -c '
    source "$1"; iso_init >/dev/null
    iso_background emulator sleep 300 >/dev/null
    iso_android_env() { :; }
    adb() {
      printf "%s\n" "$*" >> "$ADB_LOG"
      case "$*" in
        devices) printf "List of devices attached\n%s\toffline\n" "$ISO_SERIAL" ;;
        *get-state) echo device ;;
        *getprop*) echo 1 ;;
      esac
    }
    sdkmanager() { :; }; avdmanager() { touch "$MARKER"; }; emulator() { touch "$MARKER"; }
    ISO_ANDROID_BOOT_TIMEOUT=5 iso_android_up >/dev/null
  ' _ "$ISO_ENV" || fail "iso_android_up did not reuse this identity's booting emulator"
  [ ! -e "$marker" ] || fail "iso_android_up recreated the AVD under a booting emulator"
  grep -q ' reverse tcp:' "$TEST_ROOT/adb.log" || fail "reusing the emulator skipped the Metro port reverse"
  ISO_WORKTREE="$id" bash -c '
    source "$1"; iso_init >/dev/null; adb() { :; }; iso_down >/dev/null
  ' _ "$ISO_ENV" || fail "teardown after reused spawns failed"
  for first in $second; do
    ! kill -0 -- "-$first" 2>/dev/null || fail "a process group survived iso_down after a retried spawn"
  done
  cleanup_iso "$id"
  pass "retried spawns reuse the live process instead of orphaning it"
}

test_native_key_nested_app() {
  local repo="$TEST_ROOT/native-nested" root_key nested_key changed_key err="$TEST_ROOT/native-err"
  mkdir -p "$repo/mobile/ios" "$repo/node_modules/dep" "$repo/fixtures"
  git -C "$repo" init -q
  printf '%s\n' '{"name":"root"}' > "$repo/package.json"
  printf '%s\n' 'pods-a' > "$repo/mobile/ios/Podfile.lock"
  printf '%s\n' '{not json' > "$repo/fixtures/package.json"
  printf '%s\n' node_modules/ > "$repo/.gitignore"
  git -C "$repo" add -A
  git -C "$repo" -c user.email=test@example.com -c user.name=Test commit -qm fixture
  printf '%s\n' '{"dependencies":{"a":"1"}}' > "$repo/node_modules/dep/package.json"
  root_key="$(cd "$repo" && bash -c 'source "$1"; iso_native_key' _ "$ISO_ENV" 2>"$err")" \
    || fail "native key failed on a committed checkout"
  [ ! -s "$err" ] || fail "native key printed errors for an invalid package.json fixture"
  printf '%s\n' '{"dependencies":{"a":"2"}}' > "$repo/node_modules/dep/package.json"
  [ "$root_key" = "$(cd "$repo" && bash -c 'source "$1"; iso_native_key' _ "$ISO_ENV")" ] \
    || fail "native key hashed gitignored dependencies"
  nested_key="$(cd "$repo/mobile" && bash -c 'source "$1"; iso_native_key' _ "$ISO_ENV")"
  [ "$root_key" = "$nested_key" ] || fail "native key depends on the directory it runs from"
  printf '%s\n' 'pods-b' > "$repo/mobile/ios/Podfile.lock"
  changed_key="$(cd "$repo" && bash -c 'source "$1"; iso_native_key' _ "$ISO_ENV")"
  [ "$root_key" != "$changed_key" ] || fail "native key ignored a nested app's Podfile.lock"
  pass "native key covers native inputs of an app in a subdirectory"
}

test_files() {
  local file name log="$TEST_ROOT/test-file.log" failed=""
  for file in "$ROOT"/tests/*.sh; do
    name="${file##*/}"
    [ "$name" != run.sh ] || continue
    echo "==> $name"
    if ! bash "$file" | tee "$log"; then
      failed="$failed $name"
    elif ! grep -Eq '^(PASS: |ALL .* PASSED$)' "$log"; then
      echo "FAIL: $name exited 0 without printing a PASS line" >&2
      failed="$failed $name"
    fi
  done
  [ -z "$failed" ] || fail "test files failed:$failed"
}

bash -n "$ROOT/install.sh" "$ROOT/scripts/agent-gc" \
  "$ROOT/scripts/agent-wait" "$ROOT/hooks/agent-awake" "$ROOT/hooks/agent-awake-turn" \
  "$ROOT/skills/iso-runtime/scripts/iso-env.sh"
shellcheck --severity=error "$ROOT/install.sh" "$ROOT/scripts/agent-gc" \
  "$ROOT/scripts/agent-wait" "$ROOT/hooks/agent-awake" "$ROOT/hooks/agent-awake-turn" \
  "$ROOT/skills/iso-runtime/scripts/iso-env.sh"
pass "shell syntax and error-level static analysis"

test_files
test_installer
test_skill_metadata
test_iso_runtime
test_idb_child_environment
test_idb_companion_reuse_and_env
test_idb_requires_developer_dir
test_runtime_gc
test_worktree_gc
test_codex_awake_hook
test_android_boot_and_wait
test_iso_smoke
test_scheduler
test_publish_fails_closed
test_publish_large_png
test_recorded_udid_wins
test_boot_and_teardown_failures
test_no_duplicate_spawns
test_native_key_nested_app
echo "ALL TESTS PASSED"
