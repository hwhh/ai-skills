#!/usr/bin/env bash
# hooks/drift-check through its real stdin: silent for 24 calls, a PostToolUse checkpoint on the 25th
# and 50th, sessions counted apart, parallel calls lose no count, and bad input, a corrupt counter or a
# planted symlink exits 0 without output; failed calls count too.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK="$ROOT/hooks/drift-check"
WORK="$(mktemp -d)"
trap 'chmod -R u+rwx "$WORK" 2>/dev/null || true; find "$WORK" -depth -delete' EXIT
export CLAUDE_CONFIG_DIR="$WORK/cfg"
DIR="$CLAUDE_CONFIG_DIR/drift-check"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }
call() { out="$(printf '%s' "$1" | "$HOOK" 2>&1)" || fail "exit $? on input: $1"; }
calls() { # calls SESSION N: N tool calls; sets out to the last one's output
  local _
  for _ in $(seq 1 "$2"); do call "{\"session_id\":\"$1\",\"tool_name\":\"Bash\"}"; done
}
nudged() {
  printf '%s' "$out" | jq -e --arg n "$1 tool calls" '.hookSpecificOutput.hookEventName == "PostToolUse"
    and (.hookSpecificOutput.additionalContext | contains($n) and contains("Done"))' >/dev/null \
    || fail "call $1 did not add a checkpoint: $out"
}

calls s1 24
[ -z "$out" ] || fail "call 24 was not silent: $out"
calls s1 1
nudged 25
calls s1 24
[ -z "$out" ] || fail "call 49 was not silent: $out"
calls s1 1
nudged 50
pass "a checkpoint on calls 25 and 50 and silence between"

printf '3\n' > "$DIR/stale"
touch -t 202001010000 "$DIR/stale"
calls fresh 24
[ -e "$DIR/stale" ] || fail "a stale counter was swept off the beat"
calls fresh 1
[ ! -e "$DIR/stale" ] && [ -e "$DIR/s1" ] || fail "a checkpoint did not sweep only the day-old counter"
pass "a checkpoint sweeps counters older than a day and keeps live ones"

calls s2 24
[ -z "$out" ] || fail "session s2 shared s1's count: $out"
pass "each session counts its own calls"

mkdir -p "$WORK/par"
for i in $(seq 1 50); do
  printf '{"session_id":"par"}' | "$HOOK" > "$WORK/par/$i" &
done
wait
[ "$(cat "$DIR/par")" = 50 ] || fail "50 parallel calls counted $(cat "$DIR/par")"
[ "$(grep -l '"PostToolUse"' "$WORK"/par/* | wc -l | tr -d ' ')" -eq 2 ] \
  || fail "50 parallel calls did not give exactly 2 checkpoints"
pass "50 parallel calls in one session count 50 and give exactly 2 checkpoints"

before="$(find "$WORK" -type f | wc -l | tr -d ' ')"
for bad in 'not json' '[]' '{}' '{"session_id":""}' '{"session_id":7}' '{"session_id":"../escape"}' '{"session_id":"a/b"}'; do
  call "$bad"
  [ -z "$out" ] || fail "bad input printed: $bad -> $out"
done
[ ! -e "$CLAUDE_CONFIG_DIR/escape" ] && [ "$(find "$WORK" -type f | wc -l | tr -d ' ')" -eq "$before" ] \
  || fail "bad input wrote a counter: $(find "$WORK" -type f)"
pass "malformed or unsafe session ids exit 0, print nothing and write nothing"

printf 'garbage\n' > "$DIR/s3"
calls s3 24
[ -z "$out" ] || fail "a corrupt counter did not restart at zero: $out"
calls s3 1
nudged 25
printf '08\n' > "$DIR/s4"
calls s4 17
nudged 25
pass "a corrupt counter restarts and a zero-padded one is read as decimal"

printf 'keep\n' > "$WORK/target"
ln -s "$WORK/target" "$DIR/s5"
calls s5 25
[ -z "$out" ] && [ "$(cat "$WORK/target")" = keep ] || fail "the hook followed a planted symlink: $out"
pass "a symlinked counter is refused silently and its target is untouched"

for _ in $(seq 1 12); do
  call '{"session_id":"mix","hook_event_name":"PostToolUse"}'
  call '{"session_id":"mix","hook_event_name":"PostToolUseFailure"}'
done
call '{"session_id":"mix","hook_event_name":"PostToolUseFailure"}'
printf '%s' "$out" | jq -e '.hookSpecificOutput.hookEventName == "PostToolUseFailure"' >/dev/null \
  || fail "failed calls were not counted with successful ones: $out"
call '{"session_id":"mix","hook_event_name":"PreToolUse"}'
[ -z "$out" ] && [ "$(cat "$DIR/mix")" = 25 ] || fail "another hook event was counted"
pass "failed and successful calls share one count; the checkpoint names the event that fired it"

mkdir -p "$WORK/docs" "$WORK/linked"
printf 'mine\n' > "$WORK/docs/old"
touch -t 202001010000 "$WORK/docs/old"
ln -s "$WORK/docs" "$WORK/linked/drift-check"
out="$(printf '{"session_id":"s1"}' | CLAUDE_CONFIG_DIR="$WORK/linked" "$HOOK" 2>&1)" || fail "exit $? on a symlinked state dir"
[ -z "$out" ] && [ -e "$WORK/docs/old" ] && [ ! -e "$WORK/docs/s1" ] || fail "the hook worked through a symlinked state dir"
pass "a symlinked state dir is refused: nothing written or swept through it"

chmod 500 "$DIR"
if [ "$(id -u)" -ne 0 ]; then
  calls s6 30
  [ -z "$out" ] || fail "an unwritable state dir printed: $out"
fi
chmod 700 "$DIR"
pass "an unwritable state dir is silent"
