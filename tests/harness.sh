#!/usr/bin/env bash
# run.sh's test_files, lifted out of run.sh and pointed at fixture test directories, so the
# real function is exercised without running the whole suite.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'find "$WORK" -depth -delete' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

LIFTED="$(grep '^fail()' "$ROOT/tests/run.sh"; sed -n '/^test_files() {/,/^}/p' "$ROOT/tests/run.sh")"
case "$LIFTED" in *"test_files()"*) ;; *) fail "test_files not found in tests/run.sh" ;; esac

mktest() { mkdir -p "$WORK/$1/tests"; printf '%s\n' "$3" > "$WORK/$1/tests/$2"; }

run_files() {
  code=0
  out="$(bash -c 'set -euo pipefail; ROOT="$1"; TEST_ROOT="$2"; eval "$3"; test_files' _ "$WORK/$1" "$WORK" "$LIFTED" 2>&1)" || code=$?
}

mktest all a.sh 'echo "PASS: a"; exit 0'
mktest all b.sh 'echo "ALL B TESTS PASSED"'
mktest all run.sh 'echo "ran run.sh"; exit 1'
run_files all
[ "$code" -eq 0 ] || fail "good files: exit $code: $out"
case "$out" in *"==> a.sh"*"==> b.sh"*) ;; *) fail "an exiting test file stopped the run, or b.sh was not found: $out" ;; esac
case "$out" in *"ran run.sh"*) fail "run.sh ran itself: $out" ;; esac
pass "every tests/*.sh except run.sh runs as its own subprocess"

mktest failing bad.sh 'echo "PASS: early"; exit 3'
mktest failing good.sh 'echo "PASS: good"'
run_files failing
[ "$code" -ne 0 ] || fail "a failing test file did not fail the run: $out"
case "$out" in *"test files failed: bad.sh") ;; *) fail "the failing file is not named alone: $out" ;; esac
case "$out" in *"==> good.sh"*) ;; *) fail "files after a failing one did not run: $out" ;; esac
pass "a failing test file fails the run, is named, and does not stop the others"

mktest silent quiet.sh 'echo "starting"; exit 0'
mktest silent fine.sh 'echo "PASS: fine"'
run_files silent
[ "$code" -ne 0 ] || fail "a test file that printed no PASS line passed: $out"
case "$out" in *"test files failed: quiet.sh") ;; *) fail "the silent file is not named alone: $out" ;; esac
pass "a test file that exits 0 without a PASS line fails the run"

echo "PASS: harness (3 cases)"
