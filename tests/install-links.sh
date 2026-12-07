#!/usr/bin/env bash
# install.sh against a scratch copy of the checkout and a scratch HOME: every skill and agent gets
# linked, a re-run adds nothing, a deleted agent's link is pruned and a foreign one is not, and
# --check names a script that has lost its executable bit.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
REPO="$WORK/repo"
SKILLS_DIR="$WORK/hm/.claude/skills"
AGENTS_DIR="$WORK/hm/.claude/agents"
CASES=0
trap 'find "$WORK" -depth -delete' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; CASES=$((CASES + 1)); }

mkdir -p "$REPO" "$WORK/hm/.claude"
cp -R "$ROOT/install.sh" "$ROOT/rules" "$ROOT/scripts" "$ROOT/hooks" "$ROOT/skills" "$ROOT/agents" "$REPO"

# TMPDIR is scratch too, so the quiescence check never sees this machine's real agent markers.
TMP="$WORK/tmp"; mkdir -p "$TMP"
install() { HOME="$WORK/hm" TMPDIR="$TMP" "$REPO/install.sh" --tools=claude --no-scheduler --no-githooks "$@" 2>&1; }

install >/dev/null
count=0
for dir in "$REPO"/skills/*/; do
  [ -f "${dir}SKILL.md" ] || continue
  name="$(basename "$dir")"
  [ "$SKILLS_DIR/$name" -ef "$REPO/skills/$name" ] && [ -L "$SKILLS_DIR/$name" ] || fail "skill $name is not linked to skills/$name"
  count=$((count + 1))
done
[ "$count" -gt 0 ] || fail "no skills found to link"
[ "$(find "$SKILLS_DIR" -type l | wc -l | tr -d ' ')" -eq "$count" ] || fail "$count skills in the repo, a different number of links"
pass "every skills/<name>/ with a SKILL.md is linked by name, and nothing else is"

install >/dev/null
[ -z "$(find "$REPO" -type l)" ] || fail "a re-run created links inside the repo: $(find "$REPO" -type l)"
[ "$(find "$SKILLS_DIR" -type l | wc -l | tr -d ' ')" -eq "$count" ] || fail "a re-run changed the number of skill links"
pass "a second run creates no links inside the repo"

agents=0
for file in "$REPO"/agents/*.md; do
  name="$(basename "$file")"
  [ "$AGENTS_DIR/$name" -ef "$file" ] && [ -L "$AGENTS_DIR/$name" ] || fail "agent $name is not linked to agents/$name"
  agents=$((agents + 1))
done
[ "$agents" -gt 0 ] || fail "no agents found to link"
[ "$(find "$AGENTS_DIR" -type l | wc -l | tr -d ' ')" -eq "$agents" ] || fail "$agents agents in the repo, a different number of links"
pass "every agents/*.md is linked into ~/.claude/agents by name, and nothing else is"

ln -s /nonexistent/foreign.md "$AGENTS_DIR/foreign.md"
mv "$REPO/agents/reviewer.md" "$REPO/agents/critic.md"
install >/dev/null
[ ! -e "$AGENTS_DIR/reviewer.md" ] && [ ! -L "$AGENTS_DIR/reviewer.md" ] || fail "a renamed agent left its stale link behind"
[ "$AGENTS_DIR/critic.md" -ef "$REPO/agents/critic.md" ] || fail "the renamed agent was not linked"
[ -L "$AGENTS_DIR/foreign.md" ] || fail "install pruned a link it does not own"
rm "$AGENTS_DIR/foreign.md"
mv "$REPO/agents/critic.md" "$REPO/agents/reviewer.md"
install >/dev/null
pass "a stale agent link the repo owns is pruned, a foreign link is kept, and a rename re-links"

ln -s "$REPO/skills/retired-skill" "$SKILLS_DIR/retired-skill"
install >/dev/null
[ ! -L "$SKILLS_DIR/retired-skill" ] || fail "a link to a skill removed from the repo was not pruned"
[ "$(find "$SKILLS_DIR" -type l | wc -l | tr -d ' ')" -eq "$count" ] || fail "pruning changed the links of skills that still exist"
pass "the link to a removed skill is pruned and the others stay"

# Deleting a skill from the repo must clear its dangling link from every tool's skills dir, and
# only that: a real directory (like a vendor-synced one) and a link into someone else's tree stay.
CODEX_SKILLS="$WORK/hm/.codex/skills"
mkdir -p "$CODEX_SKILLS" "$SKILLS_DIR/synced" "$WORK/elsewhere"
ln -s "$REPO/skills/gone-skill" "$SKILLS_DIR/gone-skill"
ln -s "$REPO/skills/gone-skill" "$CODEX_SKILLS/gone-skill"
ln -s "$WORK/elsewhere/missing" "$SKILLS_DIR/foreign-dangling"
ln -s "$WORK/elsewhere/missing" "$CODEX_SKILLS/foreign-dangling"
mkdir "$CODEX_SKILLS/synced"
install >/dev/null
# codex's hook verification can fail on a machine without the codex binary; pruning runs before it.
HOME="$WORK/hm" TMPDIR="$TMP" "$REPO/install.sh" --tools=codex --no-scheduler --no-githooks >/dev/null 2>&1 || true
for dir in "$SKILLS_DIR" "$CODEX_SKILLS"; do
  [ ! -L "$dir/gone-skill" ] || fail "a dangling link to a deleted skill survived in $dir"
  [ -L "$dir/foreign-dangling" ] || fail "install pruned a link pointing outside the repo in $dir"
  [ -d "$dir/synced" ] && [ ! -L "$dir/synced" ] || fail "install touched the real directory synced in $dir"
done
rm "$SKILLS_DIR/foreign-dangling" "$CODEX_SKILLS/foreign-dangling"
rmdir "$SKILLS_DIR/synced"
for dir in "$REPO"/skills/*/; do
  [ -f "${dir}SKILL.md" ] || continue
  name="$(basename "$dir")"
  [ "$CODEX_SKILLS/$name" -ef "$SKILLS_DIR/$name" ] || fail "Claude/Codex differ for $name"
done
[ "$WORK/hm/.claude/CLAUDE.md" -ef "$REPO/rules/global.md" ] || fail "Claude rules differ"
[ "$WORK/hm/.codex/AGENTS.md" -ef "$REPO/rules/global.md" ] || fail "Codex rules differ"
pass "links to deleted skills are pruned from claude and codex; real directories and foreign links are kept"

install --check >/dev/null || fail "--check failed on a fresh install"
printf '#!/usr/bin/env bash\n' > "$REPO/scripts/foo"
printf '#!/usr/bin/env bash\n' > "$REPO/hooks/bar"
printf 'plain notes\n' > "$REPO/scripts/notes"
out="$(install --check)" && fail "--check passed with non-executable scripts that have a shebang"
case "$out" in *"scripts/foo"*) ;; *) fail "--check did not name scripts/foo: $out" ;; esac
case "$out" in *"hooks/bar"*) ;; *) fail "--check did not name hooks/bar: $out" ;; esac
case "$out" in *"scripts/notes"*) fail "--check flagged a file with no shebang: $out" ;; esac
chmod +x "$REPO/scripts/foo" "$REPO/hooks/bar"
install >/dev/null
install --check >/dev/null || fail "--check failed once the scripts were executable and linked"
[ -L "$WORK/hm/.local/bin/foo" ] || fail "an executable dropped into scripts/ was not linked"
pass "--check names a non-executable script with a shebang, and install links an executable one without an edit"

# ---- quiescence, --force, --check on the checkout, --dry-run, foreign files, jq, invalid tools ----
# HOME and TMPDIR are scratch for every call: nothing here touches the real ~/.claude, ~/.codex or ~/.local/bin.
codex_marker="$TMP/agent-awake.$(id -u)/markers/s1"
mkdir -p "${codex_marker%/*}"; touch "$codex_marker"
code=0; out="$(install)" || code=$?
[ "$code" -eq 3 ] || fail "a live Codex marker did not exit 3 (exit $code): $out"
case "$out" in *"$codex_marker"*) ;; *) fail "exit 3 did not list the live marker: $out" ;; esac
code=0; install --force >/dev/null || code=$?
[ "$code" -ne 3 ] || fail "--force still exited 3"
code=0; install --dry-run >/dev/null || code=$?
[ "$code" -ne 3 ] || fail "--dry-run was stopped by a live marker"
code=0; install --check >/dev/null || code=$?
[ "$code" -ne 3 ] || fail "--check was stopped by a live marker"
touch -t 200001010000 "$codex_marker"
install >/dev/null || fail "a Codex marker older than the stale limit still blocked the install"
rm "$codex_marker"
pass "a live Codex marker exits 3 and is listed, --force/--dry-run/--check go through, a stale marker is ignored"

claude_marker="$TMP/agent-awake-turn.$(id -u)/markers/sess-1"
mkdir -p "${claude_marker%/*}" "$WORK/hm/.claude/sessions"; touch "$claude_marker"
sleep 30 & live_pid=$!
printf '{"pid":%s,"sessionId":"sess-1"}\n' "$live_pid" > "$WORK/hm/.claude/sessions/$live_pid.json"
code=0; out="$(install)" || code=$?
[ "$code" -eq 3 ] || fail "a live Claude marker did not exit 3 (exit $code): $out"
case "$out" in *"$claude_marker"*) ;; *) fail "exit 3 did not list the Claude marker: $out" ;; esac
kill "$live_pid"; wait "$live_pid" 2>/dev/null || true
install >/dev/null || fail "a Claude marker whose session pid is gone still blocked the install"
rm -f "$claude_marker" "$WORK/hm/.claude/sessions/$live_pid.json"
pass "a Claude marker is live only while its session pid runs"

foreign="$AGENTS_DIR/reviewer.md"
rm "$foreign"; printf 'mine\n' > "$foreign"
out="$(install)" || true # verify rightly flags the real file
[ ! -L "$foreign" ] && [ "$(cat "$foreign")" = mine ] || fail "a real file in the way was replaced without --replace"
case "$out" in *"skip  reviewer.md"*) ;; *) fail "the skipped real file was not reported: $out" ;; esac
rm "$foreign"; install >/dev/null
pass "a real file in the way is left alone and reported without --replace"

snapshot() { (cd "$WORK/hm" && find . | sort; find . -type l -exec readlink {} \;) | cksum; }
rm -rf "$WORK/hm/.claude" "$WORK/hm/.local"; mkdir -p "$WORK/hm/.claude"
before="$(snapshot)"
install --dry-run >/dev/null
[ "$(snapshot)" = "$before" ] || fail "--dry-run changed the home directory"
[ ! -d "$REPO/.backup" ] || fail "--dry-run made a backup directory"
install >/dev/null
after="$(snapshot)"
install >/dev/null
[ "$(snapshot)" = "$after" ] || fail "a second run changed the home directory"
pass "--dry-run writes nothing and a rerun changes nothing"

if [ "$(uname -s)" = Darwin ]; then
  for want in "UserPromptSubmit agent-awake-turn" "PreToolUse agent-guard" "PreToolUse order-guard" "InstructionsLoaded instructions-log" "SessionStart memory-check" "PostToolUse drift-check" "PostToolUseFailure drift-check"; do
    jq -e --arg ev "${want% *}" --arg cmd "${want#* }" \
      '[.hooks[$ev][]?.hooks[]?.command | select(endswith($cmd))] | length > 0' "$WORK/hm/.claude/settings.json" >/dev/null \
      || fail "settings.json lost the ${want#* } hook on ${want% *}"
  done
  pass "the Claude hook entries are present after install"

  cp "$WORK/hm/.claude/settings.json" "$WORK/settings.bak"
  jq '.hooks.PreToolUse |= map(select(([.hooks[]?.command | endswith("/order-guard")] | any) | not))' \
    "$WORK/settings.bak" > "$WORK/hm/.claude/settings.json"
  out="$(install --check)" && fail "--check passed with no order-guard hook entry"
  case "$out" in *order-guard*) ;; *) fail "--check did not name order-guard: $out" ;; esac
  cp "$WORK/settings.bak" "$WORK/hm/.claude/settings.json"
  pass "--check fails, naming order-guard, when its hook entry is missing"
fi

# A PATH without jq: the settings merge and its verification cannot run, so --check must fail. The jq
# requirement lives in the macOS-only hooks section, so uname is stubbed to answer Darwin on any runner.
NOJQ="$WORK/nojq"; mkdir -p "$NOJQ"
ln -s "$(command -v bash)" "$NOJQ/bash"
for f in /usr/bin/* /bin/*; do
  case "${f##*/}" in jq|uname) ;; *) ln -sf "$f" "$NOJQ/${f##*/}" 2>/dev/null || true ;; esac
done
printf '#!/bin/sh\n[ "$*" = "-s" ] && echo Darwin || exec /usr/bin/uname "$@"\n' > "$NOJQ/uname"
chmod +x "$NOJQ/uname"
code=0; out="$(PATH="$NOJQ" HOME="$WORK/hm" TMPDIR="$TMP" "$REPO/install.sh" --tools=claude --no-scheduler --no-githooks --check 2>&1)" || code=$?
[ "$code" -ne 0 ] || fail "--check passed without jq: $out"
case "$out" in *jq*) ;; *) fail "--check did not name jq: $out" ;; esac
pass "--check fails, naming jq, when jq is missing"

# Retired, unknown and empty targets must reject before any writes, including backups and git config.
mkdir -p "$WORK/invalid-home/.cursor/skills-cursor"
printf 'foreign settings\n' > "$WORK/invalid-home/.cursor/settings.json"
invalid_snapshot() { (cd "$WORK/invalid-home" && find . | sort; find . -type f -exec cksum {} \;) | cksum; }
before="$(invalid_snapshot)"
for tools in cursor unknown claude,unknown claude,cursor '' ',claude' 'claude,' claude,,codex $'claude,unknown\n' $'claude\n,codex'; do
  code=0
  HOME="$WORK/invalid-home" TMPDIR="$TMP" "$REPO/install.sh" "--tools=$tools" --replace --no-scheduler --no-githooks >"$WORK/invalid.log" 2>&1 || code=$?
  [ "$code" -eq 2 ] || fail "invalid tools '$tools' exited $code, want 2"
  [ "$(invalid_snapshot)" = "$before" ] || fail "invalid tools '$tools' wrote to HOME"
  [ ! -d "$REPO/.backup" ] || fail "invalid tools '$tools' made backups"
done
pass "retired, unknown and empty --tools reject before any writes; foreign Cursor settings stay"

# --check on the live checkout: a git checkout on main and clean passes, off main or dirty fails.
GREPO="$WORK/grepo"; mkdir -p "$GREPO"
cp -R "$REPO"/. "$GREPO"
git -C "$GREPO" init -q -b main
git -C "$GREPO" add -A
git -C "$GREPO" -c user.name=t -c user.email=t@t commit -q -m init
ginstall() { HOME="$WORK/ghome" TMPDIR="$TMP" "$GREPO/install.sh" --tools=claude --no-scheduler --no-githooks "$@" 2>&1; }
mkdir -p "$WORK/ghome/.claude"
ginstall >/dev/null
ginstall --check >/dev/null || fail "--check failed on a clean checkout on main"
git -C "$GREPO" checkout -q -b topic
out="$(ginstall --check)" && fail "--check passed with the checkout off main"
case "$out" in *"not main"*) ;; *) fail "--check did not say the checkout is off main: $out" ;; esac
git -C "$GREPO" checkout -q main
echo change >> "$GREPO/rules/global.md"
out="$(ginstall --check)" && fail "--check passed with a dirty checkout"
case "$out" in *"uncommitted"*) ;; *) fail "--check did not say the checkout is dirty: $out" ;; esac
git -C "$GREPO" checkout -q -- rules/global.md
ginstall --check >/dev/null || fail "--check failed again once the checkout was clean"
pass "--check fails when the live checkout is off main or dirty, and only then"

echo "PASS: install-links ($CASES cases)"
