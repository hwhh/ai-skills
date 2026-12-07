#!/usr/bin/env bash
# hooks/instructions-log in a scratch HOME: one line per event, an error line for bad input, and
# exit 0 whatever happens, because an observability hook must never block a session.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK="$ROOT/hooks/instructions-log"
WORK="$(mktemp -d)"
CASES=0
trap 'chmod -R u+rwx "$WORK" 2>/dev/null || true; find "$WORK" -depth -delete' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

NEW_HOME=0
fresh_home() { NEW_HOME=$((NEW_HOME + 1)); H="$WORK/home$NEW_HOME"; LOG="$H/.claude/instructions-loaded.log"; mkdir -p "$H"; }
run() { # run INPUT -> sets out; the hook must exit 0 and print nothing
  out="$(HOME="$H" "$HOOK" <<<"$1" 2>&1)" || fail "exit $? on: $1"
  [ -z "$out" ] || fail "the hook printed output on: $1 -> $out"
  CASES=$((CASES + 1))
}
last_line() { tail -n 1 "$LOG"; }
lines() { wc -l < "$LOG" | tr -d ' '; }

fresh_home
event='{"session_id":"983cd429-ffe8-4a12-aec6-edd1b15b895c","transcript_path":"/t.jsonl","cwd":"/w","hook_event_name":"InstructionsLoaded","file_path":"/srv/me/.claude/CLAUDE.md","memory_type":"User","load_reason":"session_start"}'
run "$event"
[ "$(lines)" -eq 1 ] || fail "one event did not make one line"
grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z 983cd429-ffe8-4a12-aec6-edd1b15b895c /srv/me/\.claude/CLAUDE\.md$' "$LOG" \
  || fail "the line is not '<utc time> <session> <path>': $(last_line)"
run '{"session_id":"s2","file_path":"/repo/.claude/rules/a.md"}'
[ "$(lines)" -eq 2 ] || fail "a second event did not append"
case "$(last_line)" in *" s2 /repo/.claude/rules/a.md") ;; *) fail "second line wrong: $(last_line)" ;; esac
pass "each InstructionsLoaded event appends '<utc time> <session> <path>' to ~/.claude/instructions-loaded.log"

run '{"session_id":"s3","file_path":"/srv/me/My Projects/CLAUDE.md"}'
case "$(last_line)" in *" s3 /srv/me/My Projects/CLAUDE.md") ;; *) fail "a path with spaces was altered: $(last_line)" ;; esac
before="$(lines)"
run "$(jq -cn '{session_id: "s4", file_path: "/a\nb\r/c"}')"
[ "$(($(lines) - before))" -eq 1 ] || fail "a newline in the path split the log line"
case "$(last_line)" in *" s4 /a b /c") ;; *) fail "a newline in the path was not flattened: $(last_line)" ;; esac
pass "a path keeps its spaces and cannot forge a second line"

fresh_home
before=0
for input in '' 'not json' '{' '[]' 'null' '"s"' '{}' '{"session_id":"s"}' '{"file_path":"/x"}' \
    '{"session_id":5,"file_path":"/x"}' '{"session_id":"s","file_path":null}' '{"session_id":"","file_path":"/x"}'; do
  run "$input"
  [ "$(($(lines) - before))" -eq 1 ] || fail "bad input did not leave exactly one line: $input"
  case "$(last_line)" in *" error: malformed InstructionsLoaded input") ;; *) fail "bad input logged no error line: $input -> $(last_line)" ;; esac
  before="$(lines)"
done
pass "malformed input logs one error line and exits 0"

fresh_home
mkdir -p "$H/.claude" && : > "$H/.claude/instructions-loaded.log" && chmod 444 "$H/.claude/instructions-loaded.log"
run "$event"
fresh_home
: > "$H/.claude"
run "$event"
fresh_home
mkdir -p "$WORK/real-bin"
for tool in cat date mkdir; do ln -sf "$(command -v "$tool")" "$WORK/real-bin/$tool"; done
out="$(PATH="$WORK/real-bin" HOME="$H" /bin/bash "$HOOK" <<<"$event" 2>&1)" || fail "missing jq made the hook exit non-zero"
[ -z "$out" ] || fail "missing jq made the hook print: $out"
case "$(last_line)" in *" error: jq not found") CASES=$((CASES + 1)) ;; *) fail "missing jq logged no error line" ;; esac
out="$(env -u HOME "$HOOK" <<<"$event" 2>&1)" || fail "an unset HOME made the hook exit non-zero"
[ -z "$out" ] || fail "an unset HOME made the hook print: $out"
pass "a read-only log, an unusable ~/.claude, a missing jq and an unset HOME all exit 0 quietly"

echo "PASS: instructions-log ($CASES cases)"
