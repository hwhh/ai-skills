#!/usr/bin/env bash
# scripts/run-limited: exit codes, the group kill, and bad arguments. tests/xreview.sh covers its use
# there (timeouts, SIGINT, SIGKILL to the caller, orphans).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RL="$ROOT/scripts/run-limited"
WORK="$(mktemp -d)"
CASES=0
trap 'find "$WORK" -depth -delete' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; CASES=$((CASES + 1)); }

code=0 out=""
rl() { code=0; out="$("$RL" "$@" 2>&1)" || code=$?; }
gone() { local i; for i in $(seq 1 30); do kill -0 "$1" 2>/dev/null || return 0; sleep 0.1; done; return 1; }

rl 5 true
[ "$code" -eq 0 ] || fail "a command that succeeds: exit $code"
rl 5 bash -c 'exit 3'
[ "$code" -eq 3 ] || fail "a command that exits 3: exit $code"
rl 5 bash -c 'kill -TERM $$'
[ "$code" -eq 143 ] || fail "a command killed by TERM: exit $code, want 143"
rl 5 /nonexistent/command
[ "$code" -eq 127 ] || fail "a command that cannot be run: exit $code, want 127"
rl 5 bash -c 'echo out; echo err >&2'
[ "$out" = "$(printf 'out\nerr')" ] || fail "the command's output was altered: $out"
pass "the command's own status and output pass through; a missing command is 127"

# The background sleep ignores INT (non-interactive shell), so only the group KILL after 2 s stops it.
printf '%s\n' '#!/usr/bin/env bash' 'echo $$ > "$1/main"' 'sleep 30 &' 'echo $! > "$1/child"' 'wait' > "$WORK/hang"
chmod +x "$WORK/hang"
started=$SECONDS
rl 1 "$WORK/hang" "$WORK"
[ "$code" -eq 142 ] || fail "a command past its limit: exit $code, want 142: $out"
[ $((SECONDS - started)) -le 10 ] || fail "a 1s limit took $((SECONDS - started))s"
gone "$(cat "$WORK/main")" || fail "the timed-out command is still running"
gone "$(cat "$WORK/child")" || fail "the timed-out command's background child is still running"
pass "a command past its limit exits 142 and its whole process group is gone"

ran="$WORK/ran"
for args in "" "5" "0 touch $ran" "abc touch $ran" "05 touch $ran" "-1 touch $ran" "1.5 touch $ran"; do
  # shellcheck disable=SC2086 # the cases are word-split on purpose
  rl $args
  [ "$code" -eq 2 ] || fail "bad arguments '$args': exit $code, want 2"
  [ ! -e "$ran" ] || fail "bad arguments '$args' still ran the command"
done
case "$out" in *usage:*) ;; *) fail "no usage message: $out" ;; esac
pass "no limit, a zero, non-numeric, negative or fractional limit, and no command are usage errors that run nothing"

echo "PASS: run-limited ($CASES cases)"
