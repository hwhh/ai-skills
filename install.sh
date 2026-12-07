#!/usr/bin/env bash
# Link this repo into every AI tool on this machine, so the repo is the single
# live source of truth — edit a skill here and every tool sees it immediately.
#
#   ./install.sh                    detect installed tools, link, verify
#   ./install.sh --tools=claude,codex   only these, skipping detection
#   ./install.sh --replace          back up real files in the way, then link
#   ./install.sh --dry-run          show what would happen, change nothing
#   ./install.sh --check            verify an existing install and that this checkout is clean on main
#   ./install.sh --force            install although agent turns are running (exit 3 otherwise)
#   ./install.sh --no-scheduler     skip the macOS daily garbage-collector job
#   ./install.sh --no-githooks      leave this checkout's core.hooksPath alone
#
# Skills, agents, rules, hooks, and scripts are symlinks, found by directory rather than listed
# here: every skills/<name>/ with a SKILL.md, every agents/*.md (Claude subagents), and every
# executable directly in scripts/ and hooks/ (linked onto PATH). Add one and re-run; nothing in
# this file changes. Claude's settings are merged because Claude writes preferences back to that
# file; the LaunchAgent plist is generated because it contains absolute per-user paths.
set -euo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKUP="$SRC/.backup/$(date +%Y%m%d-%H%M%S)"
REPLACE=0; DRY=0; CHECK=0; FORCE=0; SCHEDULER=1; GITHOOKS=1; WANT=""

for a in "$@"; do
  case "$a" in
    --replace) REPLACE=1 ;;
    --dry-run) DRY=1 ;;
    --check)   CHECK=1 ;;
    --force)   FORCE=1 ;;
    --no-scheduler) SCHEDULER=0 ;;
    --no-githooks)  GITHOOKS=0 ;;
    --tools=*)
      WANT="${a#--tools=}"
      case ",$WANT," in
        *,,*) echo "--tools requires a nonempty comma-separated list" >&2; exit 2 ;;
      esac
      remaining="$WANT"
      while :; do
        tool="${remaining%%,*}"
        case "$tool" in claude|codex) ;; *) echo "unsupported tool: $tool (use claude,codex)" >&2; exit 2 ;; esac
        [ "$remaining" != "$tool" ] || break
        remaining="${remaining#*,}"
      done
      ;;
    --tools)   echo "use --tools=claude,codex" >&2; exit 2 ;;
    *) echo "unknown arg: $a" >&2; exit 2 ;;
  esac
done

say() { printf '%s\n' "$*"; }
run() { if [ "$DRY" = 1 ]; then say "  would: $*"; else "$@"; fi; }

# Where each tool keeps its skills, its always-on rules file and its subagent definitions.
# name | config dir | skills dir | rules file | agents dir ("" = tool has none of that)
registry() {
  cat <<EOF
claude|$HOME/.claude|$HOME/.claude/skills|$HOME/.claude/CLAUDE.md|$HOME/.claude/agents
codex|$HOME/.codex|$HOME/.codex/skills|$HOME/.codex/AGENTS.md|
EOF
}

field() { printf '%s' "$1" | cut -d'|' -f"$2"; }

# A tool counts as installed if its config dir exists. --tools overrides detection.
# Resolved once into SELECTED — piping it into `grep -q` would SIGPIPE the
# producer and, under `set -o pipefail`, silently fail the step it guards.
select_tools() {
  local row name
  while IFS= read -r row; do
    name="$(field "$row" 1)"
    if [ -n "$WANT" ]; then
      case ",$WANT," in *",$name,"*) printf '%s\n' "$row" ;; esac
    elif [ -d "$(field "$row" 2)" ]; then
      printf '%s\n' "$row"
    fi
  done < <(registry)
}
SELECTED="$(select_tools)"
selected() { printf '%s\n' "$SELECTED"; }
have_tool() { case "$SELECTED" in "$1|"*|*"
$1|"*) return 0 ;; *) return 1 ;; esac; }

# link <source> <dest> — never clobbers a real path unless --replace
link() {
  local src="$1" dest="$2" name="${2##*/}" backup
  if [ -e "$dest" ] && [ ! -L "$dest" ]; then
    if [ "$REPLACE" = 1 ]; then
      backup="$BACKUP/${dest#/}"
      run mkdir -p "$(dirname "$backup")"
      run mv "$dest" "$backup"
      say "  backed up $dest -> ${backup#"$SRC"/}"
    else
      say "  skip  $name (real path exists at $dest — re-run with --replace)"
      return
    fi
  fi
  run ln -sfn "$src" "$dest"
  say "  link  $name"
}

skills() { find "$SRC"/skills -mindepth 1 -maxdepth 1 -type d; }
agents() { find "$SRC"/agents -mindepth 1 -maxdepth 1 -type f -name '*.md' 2>/dev/null; }

# Executables directly in a repo directory (scripts, hooks): these are what lands on PATH.
executables() {
  local f
  for f in "$SRC/$1"/*; do
    if [ -f "$f" ] && [ -x "$f" ]; then printf '%s\n' "$f"; fi
  done
}

in_checkout() { git -C "$SRC" rev-parse --git-dir >/dev/null 2>&1; }

# Markers of turns still running (hooks/agent-awake for Codex, hooks/agent-awake-turn for Claude).
# Re-linking hooks and rules under a live session changes them mid-turn. A Codex marker is live
# until it is AGENT_AWAKE_STALE old, as in that hook's own sweep; a Claude marker is live while the
# pid in ~/.claude/sessions/<pid>.json that names its session is.
live_markers() {
  local tmp="${TMPDIR:-/tmp}" uid m f sid pid; uid="$(id -u)"
  find "$tmp/agent-awake.$uid/markers" -type f -mmin "-$((${AGENT_AWAKE_STALE:-14400} / 60))" 2>/dev/null || true
  for m in "$tmp/agent-awake-turn.$uid/markers"/*; do
    [ -f "$m" ] || continue
    sid="${m##*/}"
    while IFS= read -r f; do
      pid="$(sed -n 's/.*"pid"[^0-9]*\([0-9][0-9]*\).*/\1/p' "$f" | head -1)"
      if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then printf '%s\n' "$m"; break; fi
    done < <(grep -l "\"$sid\"" "$HOME"/.claude/sessions/*.json 2>/dev/null || true)
  done
  return 0
}

# Drop links this repo made that no longer resolve — a skill renamed, moved, or deleted.
# Only ever removes a SYMLINK pointing into $SRC whose target is gone; real directories, and
# links pointing anywhere else, are never touched.
prune() {
  local dir="$1" existing
  [ -d "$dir" ] || return 0
  for existing in "$dir"/*; do
    [ -L "$existing" ] || continue
    case "$(readlink "$existing")" in "$SRC"/*) ;; *) continue ;; esac
    [ -e "$existing" ] && continue          # target still resolves — keep it
    run rm -f "$existing"
    say "  prune $(basename "$existing") (no longer in the repo)"
  done
}

# ---- install ----------------------------------------------------------------
install_all() {
  local row name skills_dir rules agents_dir skill agent exe
  while IFS= read -r row; do
    name="$(field "$row" 1)"; skills_dir="$(field "$row" 3)"; rules="$(field "$row" 4)"; agents_dir="$(field "$row" 5)"
    say "==> $name"
    run mkdir -p "$skills_dir"
    while IFS= read -r skill; do
      [ -f "$skill/SKILL.md" ] || continue
      link "$skill" "$skills_dir/$(basename "$skill")"
    done < <(skills)
    prune "$skills_dir"
    if [ -n "$agents_dir" ]; then
      run mkdir -p "$agents_dir"
      while IFS= read -r agent; do link "$agent" "$agents_dir/${agent##*/}"; done < <(agents)
      prune "$agents_dir"
    fi
    [ -n "$rules" ] && link "$SRC/rules/global.md" "$rules"
  done < <(selected)

  run mkdir -p "$HOME/.local/bin"
  while IFS= read -r exe; do link "$exe" "$HOME/.local/bin/${exe##*/}"; done < <(executables scripts)
  prune "$HOME/.local/bin"

  # Commit-message name guard. githooks/ is git's, not the agent hooks below, and the setting is
  # this checkout's own config — nothing outside the repo changes.
  if [ "$GITHOOKS" = 1 ] && in_checkout; then
    say "==> git hooks"
    run git -C "$SRC" config --local core.hooksPath githooks
  fi

  # Hooks are macOS-only and Claude/Codex-only; see hooks/README.md.
  [ "$(uname -s)" = "Darwin" ] || { say "==> hooks: skip (macOS only)"; return; }
  say "==> hooks"
  while IFS= read -r exe; do link "$exe" "$HOME/.local/bin/${exe##*/}"; done < <(executables hooks)
  have_tool codex  && link "$SRC/hooks/codex-hooks.json" "$HOME/.codex/hooks.json"
  have_tool claude && merge_claude_hooks
  if [ "$SCHEDULER" != 0 ]; then
    if [ "$DRY" = 1 ] || { [ -L "$HOME/.local/bin/agent-gc" ] \
      && [ "$(readlink "$HOME/.local/bin/agent-gc")" = "$SRC/scripts/agent-gc" ]; }; then
      run "$SRC/scripts/agent-gc" install-scheduler
    else
      say "  skip  agent-gc scheduler (agent-gc link is not owned by this repo)"
    fi
  fi
  return 0
}

# Claude Code holds NO sleep assertion of its own in remote-control / sdk-cli sessions —
# the 2026-08-15 claim that it did was measured on an interactive session and is wrong for
# the unattended case (see hooks/agent-awake-turn). So Claude gets agent-awake-turn, which
# acquires on turn start and releases on Stop.
#
# Merged into settings.json rather than a separate file, because Claude Code has no
# equivalent of ~/.codex/hooks.json. The merge strips every hook owned by this repo first,
# so re-running is idempotent and old entries get cleaned out. Any other hook is left alone.
merge_claude_hooks() {
  local f="$HOME/.claude/settings.json" src="$SRC/hooks/claude-hooks.json" tmp
  [ -f "$src" ] || return 0
  if ! command -v jq >/dev/null 2>&1; then
    say "  skip  settings.json (needs jq: brew install jq)"; return
  fi
  if [ ! -f "$f" ]; then
    if [ "$DRY" = 1 ]; then
      say "  would: create and merge ai-skills hooks into $f"
      return
    fi
    printf '{}\n' > "$f"
  fi
  if ! jq -e . "$f" >/dev/null 2>&1; then
    say "  skip  settings.json (not valid JSON — fix it first)"; return
  fi
  if [ "$DRY" = 1 ]; then say "  would: merge ai-skills hooks into $f"; return; fi
  tmp="$(mktemp)"
  jq --argjson new "$(jq '.hooks' "$src")" '
      .hooks //= {}
    # strip previous repo-owned entries, then drop groups/events left empty
    | .hooks |= ( with_entries(.value |= ( map(.hooks |= map(select(.command | test("agent-(awake|posterity|lifecycle|guard)|order-guard|instructions-log|memory-check|(^|/)drift-check$") | not)))
                                         | map(select((.hooks | length) > 0)) ))
                | with_entries(select((.value | length) > 0)) )
    | reduce ($new | to_entries[]) as $e (.; .hooks[$e.key] = ((.hooks[$e.key] // []) + $e.value))
  ' "$f" > "$tmp" && mv "$tmp" "$f"
  say "  merge settings.json (ai-skills hooks)"
}

# ---- verify -----------------------------------------------------------------
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); }
bad() { FAIL=$((FAIL+1)); say "  FAIL  $*"; }

verify_codex_runtime() {
  local hooks
  if ! command -v codex >/dev/null 2>&1; then
    bad "codex hooks: codex binary unavailable; runtime registration unverified"
    return
  fi
  hooks="$({ printf '%s\n' \
      '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"ai-skills-installer","version":"1"}}}' \
      '{"jsonrpc":"2.0","method":"initialized","params":{}}' \
      '{"jsonrpc":"2.0","id":2,"method":"hooks/list","params":{}}'; sleep 2; } \
    | codex app-server 2>/dev/null \
    | jq -sc --arg src "$HOME/.codex/hooks.json" '
        [ .[] | select(.id == 2) | .result.data[].hooks[]
          | select(.sourcePath == $src) ]
      ')" || true
  if [ -n "$hooks" ] && jq -e --argjson actual "$hooks" '
      def identity: {eventName, handlerType, command, matcher};
      [.hooks | to_entries[] | .key as $event | .value[]
       | .matcher as $matcher | .hooks[]
       | {eventName: (($event | .[0:1] | ascii_downcase) + $event[1:]),
          handlerType: .type, command, matcher: $matcher}]
      | sort_by(.eventName, .handlerType, .command, .matcher) as $expected
      | ($actual | map(identity) | sort_by(.eventName, .handlerType, .command, .matcher)) == $expected
        and all($actual[]; .trustStatus == "trusted" and .enabled == true)
    ' "$SRC/hooks/codex-hooks.json" >/dev/null 2>&1; then
    ok
  else
    bad "codex hooks: expected registrations must match event/command/matcher and be enabled and trusted (review with /hooks)"
  fi
}

# Passes only if dest is a symlink resolving to the expected source — a real file
# sitting there means something replaced our link and the repo is no longer live.
want_link() {
  local src="$1" dest="$2" label="$3"
  if [ ! -L "$dest" ]; then
    if [ -e "$dest" ]; then
      bad "$label: real file, not a link ($dest)"
    else
      bad "$label: missing ($dest)"
    fi
    return
  fi
  if [ "$(cd "$(dirname "$dest")" && readlink "$dest")" != "$src" ]; then
    bad "$label: links to $(readlink "$dest"), expected $src"; return
  fi
  [ -e "$dest" ] || { bad "$label: broken link ($dest)"; return; }
  ok
}

verify() {
  local row name skills_dir rules agents_dir skill agent n exe want
  say ""; say "==> verify"
  while IFS= read -r row; do
    name="$(field "$row" 1)"; skills_dir="$(field "$row" 3)"; rules="$(field "$row" 4)"; agents_dir="$(field "$row" 5)"
    n=0
    while IFS= read -r skill; do
      [ -f "$skill/SKILL.md" ] || continue
      want_link "$skill" "$skills_dir/$(basename "$skill")" "$name/$(basename "$skill")"
      n=$((n+1))
    done < <(skills)
    if [ -n "$agents_dir" ]; then
      while IFS= read -r agent; do want_link "$agent" "$agents_dir/${agent##*/}" "$name/agents/${agent##*/}"; done < <(agents)
    fi
    [ -n "$rules" ] && want_link "$SRC/rules/global.md" "$rules" "$name/rules"
    say "  $name: $n skills$([ -n "$rules" ] && printf ' + rules')"
  done < <(selected)

  while IFS= read -r exe; do
    want_link "$exe" "$HOME/.local/bin/${exe##*/}" "scripts/${exe##*/}"
  done < <(executables scripts)
  for exe in "$SRC"/scripts/* "$SRC"/hooks/*; do
    if [ -f "$exe" ] && [ ! -x "$exe" ] && [ "$(head -c 2 "$exe")" = '#!' ]; then
      bad "${exe#"$SRC"/}: a script without +x is not linked"
    fi
  done

  if [ "$GITHOOKS" = 1 ] && in_checkout; then
    if [ "$(git -C "$SRC" config --local --get core.hooksPath || true)" = githooks ]; then
      ok
    else
      bad "git hooks: core.hooksPath is not githooks (re-run install)"
    fi
    for exe in "$SRC"/githooks/*; do
      [ -x "$exe" ] || bad "githooks/${exe##*/}: not executable, so git skips it"
    done
  fi

  if [ "$(uname -s)" = "Darwin" ]; then
    while IFS= read -r exe; do
      want_link "$exe" "$HOME/.local/bin/${exe##*/}" "hooks/${exe##*/}"
    done < <(executables hooks)
    have_tool codex && \
      want_link "$SRC/hooks/codex-hooks.json" "$HOME/.codex/hooks.json" "codex/hooks.json"
    if have_tool codex; then
      if ! command -v jq >/dev/null 2>&1; then
        bad "codex/hooks.json: jq is required to verify hooks"
      else
        for ev in UserPromptSubmit PreToolUse Stop; do
          if jq -e --arg ev "$ev" \
               '[.hooks[$ev][]?.hooks[]?.command | select(endswith("/agent-awake"))] | length > 0' \
               "$HOME/.codex/hooks.json" >/dev/null 2>&1; then
            ok
          else
            bad "codex/hooks.json: no agent-awake hook on $ev (re-run install)"
          fi
        done
        if jq -e '[.hooks.PreToolUse[]? | select(.matcher == "Bash") | .hooks[]?.command | select(endswith("/agent-guard"))] | length > 0' \
             "$HOME/.codex/hooks.json" >/dev/null 2>&1; then
          ok
        else
          bad "codex/hooks.json: no agent-guard hook on PreToolUse Bash (re-run install)"
        fi
        if jq -e '[.hooks.PreToolUse[]? | select(.matcher == "mcp__.*") | .hooks[]?.command | select(endswith("/order-guard"))] | length == 1' \
             "$HOME/.codex/hooks.json" >/dev/null 2>&1; then
          ok
        else
          bad "codex/hooks.json: no order-guard hook on PreToolUse MCP (re-run install)"
        fi
        verify_codex_runtime
      fi
    fi
    # Claude Code must have agent-awake-turn on all three events — without the Stop hook it
    # would acquire the assertion and never release it. Assert the presence of each.
    if have_tool claude; then
      if ! command -v jq >/dev/null 2>&1; then
        bad "claude/settings.json: jq is required to install and verify hooks"
      elif [ ! -f "$HOME/.claude/settings.json" ]; then
        bad "claude/settings.json: missing (re-run install)"
      elif ! jq -e . "$HOME/.claude/settings.json" >/dev/null 2>&1; then
        bad "claude/settings.json: invalid JSON"
      else
        for ev in UserPromptSubmit PreToolUse Stop; do
          if jq -e --arg ev "$ev" \
               '[.hooks[$ev][]?.hooks[]?.command | select(test("agent-awake-turn"))] | length > 0' \
               "$HOME/.claude/settings.json" >/dev/null 2>&1; then
            ok
          else
            bad "claude/settings.json: no agent-awake-turn hook on $ev (re-run install)"
          fi
        done
        for want in "PreToolUse agent-guard" "PreToolUse order-guard" "InstructionsLoaded instructions-log" "SessionStart memory-check" "PostToolUse drift-check" "PostToolUseFailure drift-check"; do
          # The group's matcher must equal the template's, or a hook that never fires would pass.
          if jq -e --arg ev "${want% *}" --arg cmd "${want#* }" --slurpfile tpl "$SRC/hooks/claude-hooks.json" \
               '($tpl[0].hooks[$ev][] | select(any(.hooks[]; .command | endswith("/" + $cmd))) | .matcher) as $m
                | [.hooks[$ev][]? | select(.matcher == $m) | .hooks[]?
                   | select(.type == "command" and (.command | endswith("/" + $cmd)))] | length > 0' \
               "$HOME/.claude/settings.json" >/dev/null 2>&1; then
            ok
          else
            bad "claude/settings.json: no ${want#* } hook on ${want% *} (re-run install)"
          fi
        done
      fi
    fi
    if [ "$SCHEDULER" = 1 ]; then
      local plist="$HOME/Library/LaunchAgents/com.hwhh.ai-skills-gc.plist"
      if [ -f "$plist" ] && plutil -lint "$plist" >/dev/null 2>&1; then
        ok
      else
        bad "agent-gc scheduler: missing or invalid ($plist)"
      fi
      if launchctl print "gui/$(id -u)/com.hwhh.ai-skills-gc" >/dev/null 2>&1; then
        ok
      else
        bad "agent-gc scheduler: not loaded"
      fi
    fi
    say "  hooks: script + configs"
  fi

  if [ "$CHECK" = 1 ] && in_checkout; then
    local branch; branch="$(git -C "$SRC" symbolic-ref --short -q HEAD || true)"
    if [ "$branch" = main ]; then ok; else bad "checkout: on ${branch:-a detached HEAD}, not main — the links serve it"; fi
    if [ -z "$(git -C "$SRC" status --porcelain)" ]; then ok; else bad "checkout: uncommitted changes — the links serve them"; fi
  fi

  local total=$((PASS + FAIL))
  say ""
  if [ "$FAIL" -eq 0 ]; then
    say "verified: $PASS/$total OK"
  else
    say "verified: $PASS/$total OK, $FAIL FAILED"
    return 1
  fi
}

# ---- go ---------------------------------------------------------------------
if [ -z "$(selected)" ]; then
  say "no tools found. looked for: $(registry | cut -d'|' -f1 | tr '\n' ' ')"
  say "override with --tools=claude,codex"
  exit 1
fi

if [ "$CHECK" = 1 ]; then
  verify
  exit $?
fi

if [ "$DRY" = 0 ] && [ "$FORCE" = 0 ]; then
  live="$(live_markers)"
  if [ -n "$live" ]; then
    say "agent turns are running (live markers):"; say "  ${live//$'\n'/$'\n'  }"
    say "re-run when they finish, or pass --force"
    exit 3
  fi
fi

install_all
say ""
say "skills: $(skills | wc -l | tr -d ' ') -> $(selected | cut -d'|' -f1 | tr '\n' ' ')"
[ -d "$BACKUP" ] && say "backups: $BACKUP"

if [ "$DRY" = 1 ]; then
  say "(dry run — nothing changed)"
  exit 0
fi
verify
