#!/usr/bin/env bash
# Runs the same fixtures against the real gate, which must pass them all, and against mutants of it
# (an always-0 gate, and the gate with each `exit 1` turned into `exit 0`), each of which must fail some.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GATE="$ROOT/scripts/review-verdict-gate"
WORK="$(mktemp -d)"
SHA=1111111111111111111111111111111111111111
CASES=0 MISMATCHES=0
trap 'find "$WORK" -depth -delete' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

# verdict FINDINGS [SHA]: a verdict whose findings are the given JSON.
verdict() { printf '{"sha":"%s","verdict":"pass","findings":%s,"challenges":[]}' "${2:-$SHA}" "$1"; }
finding() { printf '{"sev":%s,"where":"a.sh:3","claim":"bad","evidence":"e","fix":"f"}' "$1"; }

# expect WANT FRAGMENT OUTCOME VERDICT WHAT: runs $gate and counts a MISMATCH unless the exit code is WANT and the output has FRAGMENT.
expect() {
  local want="$1" fragment="$2" outcome="$3" input="$4" what="$5" code=0 out
  out="$(printf '%s' "$input" | "$gate" --outcome "$outcome" --sha "$SHA" 2>&1)" || code=$?
  CASES=$((CASES + 1))
  if [ "$code" -ne "$want" ] || [ "${out#*"$fragment"}" = "$out" ]; then
    MISMATCHES=$((MISMATCHES + 1))
    echo "mismatch: $what: exit $code (want $want), output: $out" >> "$WORK/mismatches"
  fi
}

suite() {
  gate="$1"
  CASES=0 MISMATCHES=0
  : > "$WORK/mismatches"
  local clean
  clean="$(verdict '[]')"

  expect 0 "pass for $SHA" success "$clean" "a clean verdict"
  expect 0 "pass for $SHA" success $'\n\n '"$clean"$'\n\n' "a clean verdict with surrounding whitespace"
  expect 0 "[P2] a.sh:3: bad" success "$(verdict "[$(finding '"P2"')]")" "a P2 finding is listed but does not block"

  for decision in fix replan maybe null; do
    expect 1 "explicit pass" success "$(jq --arg decision "$decision" '.verdict = $decision' <<<"$clean")" "non-pass $decision"
  done
  expect 1 "explicit pass" success "$(jq 'del(.verdict)' <<<"$clean")" "missing verdict"
  expect 1 "explicit pass" success "$(jq '.verdict = "replan" | .challenges = [{claim:"change approach",evidence:"e",better_alternative:"b",recommendation:"r"}]' <<<"$clean")" "material challenge requires replan"

  for outcome in failure cancelled skipped ""; do
    expect 1 "is not success" "$outcome" "$clean" "reviewer outcome '$outcome'"
  done

  expect 1 "not exactly one JSON value" success "" "an empty verdict"
  expect 1 "not exactly one JSON value" success $' \n\t' "a blank verdict"
  expect 1 "not exactly one JSON value" success '{"sha":' "a truncated verdict"
  expect 1 "not exactly one JSON value" success "$clean oops" "trailing garbage"
  expect 1 "not exactly one JSON value" success "$clean$clean" "two verdicts"
  expect 1 "not exactly one JSON value" success "$clean}" "a stray closing brace"
  for value in null '[]' '"fine"' 42 true; do
    expect 1 "not a JSON object" success "$value" "a verdict of $value"
  done

  expect 1 "different commit" success "$(verdict '[]' 2222222222222222222222222222222222222222)" "a verdict for another commit"
  expect 1 "different commit" success '{"findings":[]}' "a verdict with no sha"
  expect 1 "different commit" success "$(verdict '[]' null)" "a verdict with a null sha"

  expect 1 "findings is not an array" success "{\"sha\":\"$SHA\"}" "no findings"
  for value in null '{}' '"none"' 0; do
    expect 1 "findings is not an array" success "$(verdict "$value")" "findings of $value"
  done

  expect 1 "known severity" success "$(verdict '["P0"]')" "a finding that is a string"
  expect 1 "known severity" success "$(verdict '[null]')" "a null finding"
  expect 1 "known severity" success "$(verdict '[{"where":"a.sh:3"}]')" "a finding with no severity"
  for sev in '"P3"' '"p1"' '"critical"' '""' null 1 '["P0"]'; do
    expect 1 "known severity" success "$(verdict "[$(finding "$sev")]")" "severity $sev"
  done
  expect 1 "known severity" success "$(verdict "[$(finding '"P2"'),$(finding '"P3"')]")" "an unknown severity after a known one"

  expect 1 "P0/P1 findings block" success "$(verdict "[$(finding '"P0"')]")" "a P0 finding"
  expect 1 "P0/P1 findings block" success "$(verdict "[$(finding '"P1"')]")" "a P1 finding"
  expect 1 "P0/P1 findings block" success "$(verdict "[$(finding '"P2"'),$(finding '"P2"'),$(finding '"P1"')]")" "a P1 finding after P2 findings"
}

gate=""
suite "$GATE"
[ "$MISMATCHES" -eq 0 ] || fail "the gate fails its own fixtures: $(cat "$WORK/mismatches")"
pass "the gate passes all $CASES fixtures"

# Model-written text must not be able to open a workflow command: every output line starts with a severity.
injected="$(verdict "[{\"sev\":\"P2\",\"where\":\"a.sh:3\",\"claim\":\"x\\n::error::y\",\"evidence\":\"e\",\"fix\":\"f\"}]")"
out="$(printf '%s' "$injected" | "$GATE" --outcome success --sha "$SHA")"
printf '%s\n' "$out" | grep -q '^::' && fail "a finding opened a workflow command: $out"
pass "a finding's newline cannot start a line with ::"

for args in "" "--outcome success" "--outcome success --sha abc" "--outcome success --sha $SHA extra"; do
  code=0
  # shellcheck disable=SC2086 # $args is split on purpose
  "$GATE" $args </dev/null >/dev/null 2>&1 || code=$?
  [ "$code" -eq 2 ] || fail "arguments '$args': exit $code, want 2"
done
pass "bad arguments exit 2"

mutants=0
printf '#!/usr/bin/env bash\nexit 0\n' > "$WORK/always-0"
chmod +x "$WORK/always-0"
suite "$WORK/always-0"
[ "$MISMATCHES" -gt 0 ] || fail "an always-0 gate passes every fixture"
pass "an always-0 gate fails $MISMATCHES fixtures"

while IFS=: read -r line _; do
  mutants=$((mutants + 1))
  sed "${line}s/exit 1/exit 0/" "$GATE" > "$WORK/mutant"
  chmod +x "$WORK/mutant"
  cmp -s "$GATE" "$WORK/mutant" && fail "mutating line $line changed nothing"
  suite "$WORK/mutant"
  [ "$MISMATCHES" -gt 0 ] || fail "the gate with line $line mutated to exit 0 passes every fixture: $(sed -n "${line}p" "$GATE")"
done < <(grep -n 'exit 1' "$GATE")
[ "$mutants" -gt 0 ] || fail "found no 'exit 1' in the gate to mutate"
pass "each of the $mutants 'exit 1' sites turned into 'exit 0' is caught by a fixture"

echo "PASS: review-verdict-gate ($CASES fixtures, $((mutants + 1)) mutants killed)"
