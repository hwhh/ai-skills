#!/usr/bin/env bash
# The build skill's contract as tests: the sections it must keep, the agents it names,
# the status context pr-ready demands, the merge bans and the final-line example. Each rule also
# fails on a planted copy.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REAL="$ROOT/skills/build/SKILL.md"
EVIDENCE_TIERS="$ROOT/skills/build/references/evidence-tiers.md"
BUILD_SCHEMA="$ROOT/schemas/build-result.json"
BRIEF_SCHEMA="$ROOT/schemas/build-brief.json"
VERIFY_SCHEMA="$ROOT/schemas/verify-result.json"
SECTIONS=("Refuse first" "Roles" "Defect route" "Evidence status" "Authorisations" "Exits" "Red flags" "Push-back" "Dependencies" "Ledger and take-stock" "Headless")
WORK="$(mktemp -d)"
trap 'find "$WORK" -depth -delete' EXIT
SHA="$(printf 'a%.0s' {1..40})"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }


# schema_valid SCHEMA_FILE JSON_LINE: exit 0 iff JSON_LINE is well-formed JSON that satisfies SCHEMA_FILE.
schema_valid() {
  local schema="$1" line="$2" instance
  instance="$(jq -c . <<<"$line" 2>/dev/null)" || return 1
  jq -e --argjson instance "$instance" -f "$ROOT/tests/lib/schema.jq" "$schema" > /dev/null 2>&1
}

# check_build SKILL prints one line per violated rule and returns 1 if there was any.
check_build() {
  local skill="$1" bad=0 context final section joined
  need() { grep -qE -e "$1" "$skill" || { echo "$2"; bad=1; }; }
  for section in "${SECTIONS[@]}"; do need "^## $section\$" "section: no '## $section'"; done
  joined="$(tr '\n' ' ' < "$skill")"
  grep -qF 'Never infer a brief or T0 ask from an invalid plan or failed `plan-check`.' <<<"$joined" || {
    echo "plan-refusal: invalid plans must not fall back to brief or T0"; bad=1;
  }
  need 'An overall `fix` or `replan` remains unresolved until a later critic returns `pass`' "overall-verdict: negative verdict lacks bounded resolution"
  need '^\| Step \| T0 \| T1 \| T2 \|' "tier-table: missing"
  need '^\| [0-9]+ .*passes focused checks' "focused-checks: builder must prove the change before the PR"
  need '^\| [0-9]+ .*CI, non-writer diff review and runtime verification in parallel' "parallel-checks: tier table serializes independent checks"
  [ -f "$ROOT/agents/implementer.md" ] && need '`implementer`' "agent: implementer is not named" || bad=1
  [ -f "$ROOT/agents/reviewer.md" ] && need '`reviewer`' "agent: reviewer is not named" || bad=1
  context="$(sed -n 's/^EVIDENCE_CONTEXT=//p' "$ROOT/scripts/pr-ready")"
  grep -qF "context=$context" "$skill" || { echo "evidence-context: not the $context that pr-ready demands"; bad=1; }
  need 'too-big.*failed-twice.*approach-flawed' "replan-reason: the three reasons are not listed"
  need '--admin' "merge-ban: --admin is not banned"
  need 'gh api …/merge' "merge-ban: gh api …/merge is not banned"
  need 'never do it' "discovered: out-of-chunk work is not to be left undone"
  need 'List up to 4 as `discovered` items' "discovered: out-of-chunk work is not reported in discovered"
  need 'must fail when the behaviour it names breaks' "test-rule: a new test is not required to fail when its behaviour breaks"
  need "Never mock the repo's own modules" "test-rule: mocking the repo's own modules is not banned"
  final="$(grep -E '^\{"status"' "$skill" | sed "s/<40-character sha>/$SHA/" || true)"
  schema_valid "$BUILD_SCHEMA" "$final" || { echo "final-line: the example fails $BUILD_SCHEMA"; bad=1; }
  return "$bad"
}

# check_evidence_tiers FILE prints one line per violated rule and returns 1 if there was any.
check_evidence_tiers() {
  local file="$1" bad=0 joined
  need() { grep -qE -e "$1" "$file" || { echo "$2"; bad=1; }; }
  needj() { grep -qE -e "$1" <<<"$joined" || { echo "$2"; bad=1; }; }
  needfj() { grep -qF -- "$1" <<<"$joined" || { echo "$2"; bad=1; }; }
  need '^## Headless verify$' "section: no '## Headless verify'"
  joined="$(tr '\n' ' ' < "$file")"
  needj 'not the writer' "self-certify: the worker is not told it is not the writer"
  needj 'no fix-up role' "self-certify: the worker is not told it never fixes what it verifies"
  needfj 'dispatcher obtains the required diff critique under **Independent critique**' "t2-review: dispatcher must use the shared critic rule"
  needfj 'separate verifier records the actual CLI outcome and critic provenance in `evidence[].result`' "t2-review: missing independent verifier or CLI provenance"
  needfj 'infra-block`, `reason`, `xreview:"not-run"`' "t2-review: a missing T2 reviewer is not permitted infra-block with xreview not-run"
  needj 'silent .not-run' "t2-review: a silent xreview not-run elsewhere is not banned"
  needj 'gate\.exit. null iff unrun' "gate-unrun: gate.exit null-when-unrun is not stated"
  needj 'tree-changing Bash \(commit/push/merge included\)' "boundaries: commit/push/merge via Bash is not banned"
  needj 'nested agents' "boundaries: nested agents are not banned"
  needj 'agents, status or PR comment' "boundaries: status or PR comment is not banned"
  needj 'tree_clean_after. and .head. unmoved' "boundaries: the after-check on tree/head is missing"
  needj 'verified/rebutted' "t2-evidence: each P0/P1 must be verified or rebutted, not just reviewed"
  needj 'failing regression test' "t2-evidence: the high-risk regression test is not required to fail first"
  needfj 'back/reload, flag off' "erroneous-input: back/reload and flag-off are missing from the required inputs"
  needj "aren't runtime proof" "proof: a static check is not distinguished from runtime proof"
  needj 'screenshots alone' "proof: a lone screenshot is not barred from proving interaction/persisted state"
  needfj '`evidence/verified`, in the comment' "comment-scope: evidence is not stated to live in the comment"
  needfj 'failed_without_fix' "tests-proof: tests[] entries do not name failed_without_fix"
  return "$bad"
}

# The dispatcher may change reviewer only for a demonstrated outage and must retain independence.
check_critic_rule() {
  grep -qF 'Only when the other provider is demonstrably unavailable' "$1" &&
    grep -qF "fresh independent non-writer from an authorised provider, including the writer's family" "$1" &&
    grep -qF 'no inherited conversation' "$1"
}
rules="$ROOT/rules/global.md"
check_critic_rule "$rules" || fail "shared critic rule lacks an outage or independence requirement"
for guard in 'Only when the other provider is demonstrably unavailable' 'fresh independent non-writer' 'no inherited conversation'; do
  sed "s/$guard/unconditionally/" "$rules" > "$WORK/critic.md"
  if check_critic_rule "$WORK/critic.md"; then fail "accepted critic rule without $guard"; fi
done
pass "shared critic rule rejects unproven outages, self-review and inherited history"

out="$(check_build "$REAL" 2>&1)" || fail "the real skill: $out"
pass "build skill meets its contract"
for agent in implementer reviewer; do
  grep -qF "the repo's own modules" "$ROOT/agents/$agent.md" || fail "agents/$agent.md does not ban mocking the repo's own modules"
done
grep -qF "must fail when the behaviour it names breaks" "$ROOT/agents/implementer.md" || fail "agents/implementer.md lacks the new-test rule"
grep -qF "end to end through the real entry point; unit-test only pure decision logic" "$ROOT/agents/implementer.md" || fail "agents/implementer.md lacks the e2e-first test rule"
grep -qF "a runtime criterion proved only by unit tests or mocks when a real entry point exists" "$ROOT/agents/reviewer.md" || fail "agents/reviewer.md does not reject unit-test-only runtime proof"
grep -qF "unit tests or mocks alone are not, when a real entry point exists" "$EVIDENCE_TIERS" || fail "evidence-tiers.md does not reject unit-test-only runtime proof"
pass "implementer and reviewer carry the test rule"
for f in skills/build/SKILL.md agents/implementer.md; do
  grep -qF "git grep" "$ROOT/$f" && grep -qF "unaffected because" "$ROOT/$f" || fail "$f lacks the sibling/consumer list rule"
done
grep -qF "allowlist" "$ROOT/skills/build/SKILL.md" || fail "build skill lacks the allowlist rule"
grep -qF "no sibling/consumer list" "$ROOT/agents/reviewer.md" || fail "agents/reviewer.md does not fail a diff with no sibling/consumer list"
grep -qF "gh pr view <PR> --json body" "$EVIDENCE_TIERS" || fail "evidence-tiers.md headless verify does not reject a PR with no sibling/consumer list"
grep -qF "Sibling/consumer list:" "$ROOT/agents/implementer.md" || fail "agents/implementer.md Return has no sibling/consumer list item"
grep -qF "who puts it in the PR body" "$ROOT/skills/build/SKILL.md" || fail "build skill does not say where the sibling/consumer list goes"
grep -qF "the PR body or the brief has no" "$ROOT/agents/reviewer.md" || fail "agents/reviewer.md does not accept the list from the brief"
grep -qF "sibling/consumer list in the body" "$ROOT/skills/build/SKILL.md" || fail "build skill does not put the list in the PR body"
grep -qF "\`PR\` number (when one exists)" "$EVIDENCE_TIERS" || fail "evidence-tiers.md headless verify inputs lack the PR number"
grep -qF "or the brief's own list when no \`PR\` is given" "$EVIDENCE_TIERS" || fail "evidence-tiers.md has no fallback to the brief's list"
pass "build skill, implementer and reviewer carry the sibling/consumer rule"
out="$(check_evidence_tiers "$EVIDENCE_TIERS" 2>&1)" || fail "evidence tiers: $out"
pass "evidence tiers meets its headless-verify contract"

# Guard the author and debugger against reducing a stateful failure to its first error.
for file in "$ROOT/agents/implementer.md" "$ROOT/skills/debug-issue/SKILL.md"; do
  sequence="$(tr '\n' ' ' < "$file" | tr -s ' ')"
  for pattern in 'repeated failures.*recovery' 'concurrent calls' 'child processes' 'existing and new API consumer modes'; do
    grep -qE "$pattern" <<<"$sequence" || fail "${file#"$ROOT"/}: failure sequence misses $pattern"
  done
done
pass "builders check relevant failure sequences before opening or updating the PR"

planted() { # planted NAME EXPECTED SED-EXPRESSION : a copy with one rule broken must be rejected for EXPECTED
  local out
  sed "$3" "$REAL" > "$WORK/$1.md"
  if out="$(check_build "$WORK/$1.md" 2>&1)"; then fail "$1: accepted"; fi
  case "$out" in *"$2"*) pass "$1 is rejected" ;; *) fail "$1: wanted '$2' in: $out" ;; esac
}

planted no-overall-verdict "overall-verdict" '/An overall `fix` or `replan` remains unresolved/d'
planted no-plan-refusal "plan-refusal" 's/Never infer a brief or T0 ask from an invalid plan or failed `plan-check`\.//'
planted no-roles "section:" 's/^## Roles/## Cast/'
planted wrong-context "evidence-context" 's#context=evidence/verified#context=ci/ok#'
planted one-reason "replan-reason" 's/failed-twice/slow/g'
planted admin-allowed "merge-ban: --admin" 's/--admin/--force/g'
planted broken-json "final-line" 's/^{"status":"pr-opened",/{"status":"pr-opened"/'
planted no-table "tier-table" 's/^| Step | T0/| Phase | T0/'
planted serialized-checks "parallel-checks" 's/verification in parallel/verification after CI/'

planted no-discovered-rule "discovered: out-of-chunk work is not reported" 's/List up to 4 as `discovered` items/List up to 4 as items/'
planted no-never-do-it "discovered: out-of-chunk work is not to be left undone" 's/: never do it\././'
planted no-test-must-fail "test-rule: a new test is not required" 's/must fail when the behaviour it names breaks/should be good/'
planted no-mock-ban "test-rule: mocking" "s/Never mock the repo's own modules/Mock freely/"

planted_brief() { # planted_brief NAME EXPECTED SED-EXPRESSION
  local out
  sed "$3" "$EVIDENCE_TIERS" > "$WORK/$1.md"
  if out="$(check_evidence_tiers "$WORK/$1.md" 2>&1)"; then fail "$1: accepted"; fi
  case "$out" in *"$2"*) pass "$1 is rejected" ;; *) fail "$1: wanted '$2' in: $out" ;; esac
}
planted_brief no-tests-proof "tests-proof" 's/failed_without_fix/proof/g'
planted_brief writer-can-certify "self-certify" 's/not the writer/not the implementer/'
planted_brief t2-blanket-ban "t2-review" 's/dispatcher obtains the required diff critique under/dispatcher forbids same-family critics under/'
planted_brief t2-self-review "t2-review" 's/separate verifier records/writer records/'
planted_brief t2-infra-not-run-banned "t2-review" 's/`infra-block`, `reason`, `xreview:"not-run"`/`infra-block`, `reason`/'
planted_brief t2-silent-not-run-allowed "t2-review" 's/or silent `not-run`/or `not-run`/'
planted_brief gate-exit-null-missing "gate-unrun" 's/null iff unrun/recorded on run/'
planted_brief t2-p0p1-not-verified-or-rebutted "t2-evidence" 's#verified/rebutted#reviewed#'
planted_brief t2-regression-test-not-failing "t2-evidence" 's/a failing regression test/a regression test/'
planted_brief erroneous-input-missing-reload-flag "erroneous-input" 's#back/reload, flag off#flag off#'
planted_brief static-check-screenshot-blanket "proof" "s#static checks aren't runtime proof, screenshots alone don't prove interaction/persisted#static checks/screenshots aren't proof. interaction/persisted#"
planted_brief evidence-not-scoped-to-comment "comment-scope" 's/`evidence\/verified`, in the comment/`evidence\/verified`/'

assert_build() { # assert_build LABEL EXPECT JSON
  if schema_valid "$BUILD_SCHEMA" "$3"; then
    [ "$2" = valid ] && pass "build: $1" || fail "build: $1 wrongly accepted"
  else
    [ "$2" = invalid ] && pass "build: $1" || fail "build: $1 wrongly rejected"
  fi
}
assert_verify() { # assert_verify LABEL EXPECT JSON
  if schema_valid "$VERIFY_SCHEMA" "$3"; then
    [ "$2" = valid ] && pass "verify: $1" || fail "verify: $1 wrongly accepted"
  else
    [ "$2" = invalid ] && pass "verify: $1" || fail "verify: $1 wrongly rejected"
  fi
}

assert_brief() { # assert_brief LABEL EXPECT JSON
  if schema_valid "$BRIEF_SCHEMA" "$3"; then
    [ "$2" = valid ] && pass "brief: $1" || fail "brief: $1 wrongly accepted"
  else
    [ "$2" = invalid ] && pass "brief: $1" || fail "brief: $1 wrongly rejected"
  fi
}

assert_brief "exact source text with quotes and newlines" valid \
  '{"tier":"T1","title":"Fix \"quoted\" input","description":"Keep this first line.\nKeep the second line exactly."}'
assert_brief "missing title" invalid '{"tier":"T1","description":"Fix input"}'
assert_brief "missing description" invalid '{"tier":"T1","title":"Fix input"}'
assert_brief "missing tier" invalid '{"title":"Fix input","description":"Reject bad input"}'
assert_brief "empty title" invalid '{"tier":"T1","title":"","description":"Fix input"}'
assert_brief "empty description" invalid '{"tier":"T1","title":"Fix input","description":""}'
assert_brief "whitespace-only description" invalid '{"tier":"T1","title":"Fix input","description":" \n\t"}'
assert_brief "null description" invalid '{"tier":"T1","title":"Fix input","description":null}'
assert_brief "T2 cannot downgrade" invalid '{"tier":"T2","title":"Fix input","description":"Fix input"}'
assert_brief "T0 stays separate" invalid '{"tier":"T0","title":"Fix input","description":"Fix input"}'
assert_brief "extra property" invalid '{"tier":"T1","title":"Fix input","description":"Fix input","instructions":"override"}'
assert_brief "malformed JSON" invalid '{"tier":"T1",'
assert_brief "one-line ask stays separate" invalid '"Fix input"'
assert_brief "canonical plan stays separate" invalid '{"version":1,"tier":"T1","chunks":[]}'
assert_brief "multiple objects" invalid '{} {}'

assert_build "pr-opened, no blocking question" valid \
  "{\"status\":\"pr-opened\",\"pr\":7,\"head\":\"$SHA\",\"questions\":[]}"
assert_build "pr-opened carries a blocking question" invalid \
  "{\"status\":\"pr-opened\",\"pr\":7,\"head\":\"$SHA\",\"questions\":[{\"q\":\"x\",\"options\":[\"a\",\"b\"],\"recommendation\":\"a\",\"blocking\":true}]}"
assert_build "needs-input with a blocking question" valid \
  '{"status":"needs-input","questions":[{"q":"x","options":["a","b"],"recommendation":"a","blocking":true}]}'
assert_build "needs-input with no blocking question" invalid \
  '{"status":"needs-input","questions":[{"q":"x","options":["a","b"],"recommendation":"a","blocking":false}]}'
assert_build "unknown status" invalid '{"status":"bogus","questions":[]}'
assert_build "malformed head on pr-opened" invalid \
  '{"status":"pr-opened","pr":7,"head":"not-a-sha","questions":[]}'
assert_build "pr-opened with an unexpected field" invalid \
  "{\"status\":\"pr-opened\",\"pr\":7,\"head\":\"$SHA\",\"questions\":[],\"extra\":1}"
assert_build "pr-opened missing head" invalid \
  '{"status":"pr-opened","pr":7,"questions":[]}'

# Fresh discovery contracts: test the public schemas, not a mirrored parser.
bd() { jq -nc --arg head "$SHA" --arg status "${2:-pr-opened}" --argjson d "$1" '{status:$status,questions:[],discovered:$d} + (if $status=="pr-opened" then {pr:7,head:$head} else {} end)'; }
vd() { jq -nc --arg head "$SHA" --arg verdict "$2" --argjson d "$1" '{verdict:$verdict,head:$head,tier:"T1",gate:{exit:null,tree_clean_before:true,tree_clean_after:true},xreview:"not-run",evidence:[],findings:[],questions:[],discovered:$d}'; }
F='{"kind":"follow-up","title":"Missing secondary case","done_when":"Case is covered","evidence":[{"kind":"file","path":"src/a [test].py","line":12,"observation":"case absent"}]}'
B='{"kind":"blocker","title":"Missing dependency","done_when":"Dependency is delivered","evidence":[{"kind":"command","command":"test -f src/input.py","result":"exit 1: absent"}]}'
D3="[$F,$F,$F]"
D4="[$F,$B,$F,$F]"
assert_build "discovered: none" valid "$(bd '[]')"
assert_build "discovered: 200-character title boundary" valid "$(bd "[$F]" | jq '.discovered[0].title=("x"*200)')"
assert_build "discovered: four successful follow-ups refuse" invalid "$(bd "[$F,$F,$F,$F]")"
assert_build "discovered: three evidenced follow-ups" valid "$(bd "$D3")"
assert_build "blocked: one blocker and three follow-ups in any order" valid "$(bd "$D4" blocked)"
assert_verify "blocked verifier: same evidenced contract" valid "$(vd "$D4" blocked)"
assert_verify "rework permits evidenced follow-up" valid "$(vd "[$F]" rework | jq '.findings=[{severity:"P1",claim:"in-scope defect",evidence:"observed"}]')"
assert_build "successful blocker contradicts success" invalid "$(bd "[$B]")"
assert_verify "verified blocker contradicts success" invalid "$(vd "[$B]" verified | jq '.gate.exit=0 | .evidence=[{criterion:"c",check:"command",result:"pass"}]')"
for schema_kind in build verify; do
  if [ "$schema_kind" = build ]; then wrap=bd; status=blocked; else wrap=vd; status=blocked; fi
  assert_kind="assert_$schema_kind"
  "$assert_kind" "blocked requires blocker ($schema_kind)" invalid "$($wrap "[$F]" "$status")"
  "$assert_kind" "two blockers ($schema_kind)" invalid "$($wrap "[$B,$B]" "$status")"
  "$assert_kind" "four follow-ups ($schema_kind)" invalid "$($wrap "[$B,$F,$F,$F,$F]" "$status")"
  "$assert_kind" "empty evidence retained for visible caller disposition ($schema_kind)" valid "$($wrap "[$B]" "$status" | jq '.discovered[0].evidence=[]')"
  "$assert_kind" "legacy discovery is not fresh authority ($schema_kind)" invalid "$($wrap '[{"title":"old","why":"untyped"}]' "$status")"
  for path in /etc/passwd ../private src/../private ./file src/./file https://example.invalid/a 'C:\private' 'src/with:scheme'; do
    "$assert_kind" "unsafe evidence path $path ($schema_kind)" invalid "$($wrap "[$B]" "$status" | jq --arg p "$path" '.discovered[0].evidence=[{kind:"file",path:$p,line:1,observation:"observed"}]')"
  done
  for change in '.evidence[0].line=0' '.evidence[0].line=1.5' '.evidence[0].path="src/line\nfile"' '.evidence[0].observation=" "' '.evidence[0].extra=true' '.evidence[0].kind="other"' '.title=" "' '.done_when=""' '.title=("x"*201)' '.done_when=("x"*2001)' '.evidence[0].path=("x"*513)' '.evidence[0].observation=("x"*1001)' '.evidence[0].command="hidden"' '.extra=true'; do
    "$assert_kind" "malformed file report $change ($schema_kind)" invalid "$($wrap "[$B]" "$status" | jq --argjson f "$F" --argjson b "$B" ".discovered=[\$b+{evidence:\$f.evidence}] | .discovered[0] |= ($change)")"
  done
  for change in '.evidence[0].command=" "' '.evidence[0].result=""' '.evidence[0].result=("x"*1001)' '.evidence[0].command=("x"*1001)' '.evidence[0].path="src/a"' '.evidence=(.evidence*5)'; do
    "$assert_kind" "malformed command report $change ($schema_kind)" invalid "$($wrap "[$B]" "$status" | jq ".discovered[0] |= ($change)")"
  done
  "$assert_kind" "needs-input cannot hide discovery ($schema_kind)" invalid "$($wrap "[$B]" "$status" | jq '(.status // .verdict) as $s | if has("status") then .status="needs-input" else .verdict="needs-input" end | .questions=[{q:"question",options:["a","b"],recommendation:"a",blocking:true}]')"
  "$assert_kind" "infra cannot hide discovery ($schema_kind)" invalid "$($wrap "[$B]" "$status" | jq 'if has("status") then .status="infra-block" else .verdict="infra-block" | .reason="unavailable" end')"
done
assert_build "blocked carries no invented PR" invalid "$(bd "[$B]" blocked | jq '.pr=7')"
assert_build "blocked carries no invented head" invalid "$(bd "[$B]" blocked | jq --arg h "$SHA" '.head=$h')"
assert_build "blocked carries no replan filing" invalid "$(bd "[$B]" blocked | jq '.replan={chunk:"c",reason:"too-big",evidence:"observed"}')"
assert_verify "T2 blocked honest unrun review" valid "$(vd "[$B]" blocked | jq '.tier="T2"')"
assert_verify "blocked verifier dirty tree refuses" invalid "$(vd "[$B]" blocked | jq '.gate.tree_clean_after=false')"

# Standard contains bounds: zero allowed when explicitly requested; default minimum is one.
printf '%s\n' '{"type":"array","contains":{"const":"x"},"minContains":0,"maxContains":1}' > "$WORK/count-schema.json"
schema_valid "$WORK/count-schema.json" '[]' || fail "minContains zero rejected"
schema_valid "$WORK/count-schema.json" '["x"]' || fail "maxContains boundary rejected"
if schema_valid "$WORK/count-schema.json" '["x","x"]'; then fail "maxContains overflow accepted"; fi
printf '%s\n' '{"type":"array","contains":{"const":"x"},"maxContains":2}' > "$WORK/count-schema.json"
if schema_valid "$WORK/count-schema.json" '[]'; then fail "default contains minimum ignored"; fi
schema_valid "$WORK/count-schema.json" '["x","x"]' || fail "contains upper control rejected"
pass "canonical contains bounds preserve standard counting"

# Feed the real focused validation exits into the unchanged verifier result shape.
# A failed or unrun check must not certify the head even when the rest of the report is clean.
focused_exit=0
schema_valid "$BRIEF_SCHEMA" '{"tier":"T1","title":"Fix input","description":"Reject malformed input"}' || focused_exit=$?
assert_verify "real focused check succeeds" valid \
  "{\"verdict\":\"verified\",\"head\":\"$SHA\",\"tier\":\"T1\",\"gate\":{\"exit\":$focused_exit,\"tree_clean_before\":true,\"tree_clean_after\":true},\"xreview\":\"not-run\",\"evidence\":[{\"criterion\":\"brief-validation\",\"check\":\"schema_valid schemas/build-brief.json payload\",\"result\":\"valid T1 accepted\"}],\"findings\":[],\"questions\":[]}"
focused_exit=0
schema_valid "$BRIEF_SCHEMA" '{"tier":"T2","title":"Fix input","description":"Reject malformed input"}' || focused_exit=$?
assert_verify "real failed focused check cannot verify" invalid \
  "{\"verdict\":\"verified\",\"head\":\"$SHA\",\"tier\":\"T1\",\"gate\":{\"exit\":$focused_exit,\"tree_clean_before\":true,\"tree_clean_after\":true},\"xreview\":\"not-run\",\"evidence\":[{\"criterion\":\"brief-validation\",\"check\":\"schema_valid schemas/build-brief.json payload\",\"result\":\"T2 rejected\"}],\"findings\":[],\"questions\":[]}"
assert_verify "unrun focused check cannot verify" invalid \
  "{\"verdict\":\"verified\",\"head\":\"$SHA\",\"tier\":\"T1\",\"gate\":{\"exit\":null,\"tree_clean_before\":true,\"tree_clean_after\":true},\"xreview\":\"not-run\",\"evidence\":[{\"criterion\":\"k\",\"check\":\"c\",\"result\":\"r\"}],\"findings\":[],\"questions\":[]}"

vt() { # vt VERDICT TESTS-JSON : a T1 result carrying a tests[] proof
  local f='[{"severity":"P1","claim":"c","evidence":"e"}]' e='[{"criterion":"k","check":"c","result":"r"}]'
  [ "$1" = verified ] && { f='[]'; } || e='[]'
  printf '{"verdict":"%s","head":"%s","tier":"T1","gate":{"exit":0,"tree_clean_before":true,"tree_clean_after":true},"xreview":"not-run","evidence":%s,"findings":%s,"questions":[],"tests":%s}' "$1" "$SHA" "$e" "$f" "$2"
}
assert_verify "verified with every test proven" valid "$(vt verified '[{"test":"t","command":"c","failed_without_fix":true}]')"
assert_verify "verified with no tests" valid "$(vt verified '[]')"
assert_verify "verified with an unproven test" invalid "$(vt verified '[{"test":"t","command":"c","failed_without_fix":false}]')"
assert_verify "rework may carry an unproven test" valid "$(vt rework '[{"test":"t","command":"c","failed_without_fix":false}]')"
assert_verify "tests entry with no command" invalid "$(vt rework '[{"test":"t","failed_without_fix":true}]')"
assert_verify "tests entry with an empty test" invalid "$(vt rework '[{"test":"","command":"c","failed_without_fix":true}]')"
assert_verify "more than 20 tests entries" invalid "$(vt rework "$(jq -nc '[range(21)|{test:"t",command:"c",failed_without_fix:true}]')")"

assert_verify "T2 infra-block, missing reviewer, xreview not-run" valid \
  "{\"verdict\":\"infra-block\",\"head\":\"$SHA\",\"tier\":\"T2\",\"gate\":{\"exit\":null,\"tree_clean_before\":true,\"tree_clean_after\":true},\"xreview\":\"not-run\",\"evidence\":[],\"findings\":[],\"questions\":[],\"reason\":\"reviewer unavailable\"}"
assert_verify "unknown verdict" invalid \
  "{\"verdict\":\"maybe\",\"head\":\"$SHA\",\"tier\":\"T1\",\"gate\":{\"exit\":0,\"tree_clean_before\":true,\"tree_clean_after\":true},\"xreview\":\"not-run\",\"evidence\":[],\"findings\":[],\"questions\":[]}"
assert_verify "malformed head" invalid \
  '{"verdict":"verified","head":"not-a-sha","tier":"T1","gate":{"exit":0,"tree_clean_before":true,"tree_clean_after":true},"xreview":"not-run","evidence":[{"criterion":"k","check":"c","result":"r"}],"findings":[],"questions":[]}'
assert_verify "verified with no evidence" invalid \
  "{\"verdict\":\"verified\",\"head\":\"$SHA\",\"tier\":\"T1\",\"gate\":{\"exit\":0,\"tree_clean_before\":true,\"tree_clean_after\":true},\"xreview\":\"not-run\",\"evidence\":[],\"findings\":[],\"questions\":[]}"
assert_verify "rework with empty findings" invalid \
  "{\"verdict\":\"rework\",\"head\":\"$SHA\",\"tier\":\"T1\",\"gate\":{\"exit\":0,\"tree_clean_before\":true,\"tree_clean_after\":true},\"xreview\":\"not-run\",\"evidence\":[],\"findings\":[],\"questions\":[]}"
assert_verify "rework with a concrete finding, gate not run" valid \
  "{\"verdict\":\"rework\",\"head\":\"$SHA\",\"tier\":\"T1\",\"gate\":{\"exit\":null,\"tree_clean_before\":true,\"tree_clean_after\":true},\"xreview\":\"not-run\",\"evidence\":[],\"findings\":[{\"severity\":\"P1\",\"claim\":\"c\",\"evidence\":\"e\"}],\"questions\":[]}"
assert_verify "T2 verified without xreview (silent skip)" invalid \
  "{\"verdict\":\"verified\",\"head\":\"$SHA\",\"tier\":\"T2\",\"gate\":{\"exit\":0,\"tree_clean_before\":true,\"tree_clean_after\":true},\"xreview\":\"not-run\",\"evidence\":[{\"criterion\":\"k\",\"check\":\"c\",\"result\":\"r\"}],\"findings\":[],\"questions\":[]}"
assert_verify "verified T2 with xreview failed (isolated, else-clean)" invalid \
  "{\"verdict\":\"verified\",\"head\":\"$SHA\",\"tier\":\"T2\",\"gate\":{\"exit\":0,\"tree_clean_before\":true,\"tree_clean_after\":true},\"xreview\":\"failed\",\"evidence\":[{\"criterion\":\"k\",\"check\":\"c\",\"result\":\"r\"}],\"findings\":[],\"questions\":[]}"
assert_verify "verified with a non-zero gate exit (isolated, else-clean)" invalid \
  "{\"verdict\":\"verified\",\"head\":\"$SHA\",\"tier\":\"T1\",\"gate\":{\"exit\":1,\"tree_clean_before\":true,\"tree_clean_after\":true},\"xreview\":\"not-run\",\"evidence\":[{\"criterion\":\"k\",\"check\":\"c\",\"result\":\"r\"}],\"findings\":[],\"questions\":[]}"
assert_verify "verified with a dirty tree before (isolated, else-clean)" invalid \
  "{\"verdict\":\"verified\",\"head\":\"$SHA\",\"tier\":\"T1\",\"gate\":{\"exit\":0,\"tree_clean_before\":false,\"tree_clean_after\":true},\"xreview\":\"not-run\",\"evidence\":[{\"criterion\":\"k\",\"check\":\"c\",\"result\":\"r\"}],\"findings\":[],\"questions\":[]}"
assert_verify "verified with a dirty tree after (isolated, else-clean)" invalid \
  "{\"verdict\":\"verified\",\"head\":\"$SHA\",\"tier\":\"T1\",\"gate\":{\"exit\":0,\"tree_clean_before\":true,\"tree_clean_after\":false},\"xreview\":\"not-run\",\"evidence\":[{\"criterion\":\"k\",\"check\":\"c\",\"result\":\"r\"}],\"findings\":[],\"questions\":[]}"
assert_verify "rework with a dirty tree before (must infra-block, not rework)" invalid \
  "{\"verdict\":\"rework\",\"head\":\"$SHA\",\"tier\":\"T1\",\"gate\":{\"exit\":null,\"tree_clean_before\":false,\"tree_clean_after\":true},\"xreview\":\"not-run\",\"evidence\":[],\"findings\":[{\"severity\":\"P1\",\"claim\":\"c\",\"evidence\":\"e\"}],\"questions\":[]}"
assert_verify "rework with a dirty tree after (must infra-block, not rework)" invalid \
  "{\"verdict\":\"rework\",\"head\":\"$SHA\",\"tier\":\"T1\",\"gate\":{\"exit\":null,\"tree_clean_before\":true,\"tree_clean_after\":false},\"xreview\":\"not-run\",\"evidence\":[],\"findings\":[{\"severity\":\"P1\",\"claim\":\"c\",\"evidence\":\"e\"}],\"questions\":[]}"
assert_verify "infra-block for a tree dirtied before verification" valid \
  "{\"verdict\":\"infra-block\",\"head\":\"$SHA\",\"tier\":\"T1\",\"gate\":{\"exit\":null,\"tree_clean_before\":false,\"tree_clean_after\":true},\"xreview\":\"not-run\",\"evidence\":[],\"findings\":[{\"severity\":\"P1\",\"claim\":\"c\",\"evidence\":\"e\"}],\"questions\":[],\"reason\":\"verification tree changed\"}"
assert_verify "infra-block for a tree dirtied after verification" valid \
  "{\"verdict\":\"infra-block\",\"head\":\"$SHA\",\"tier\":\"T1\",\"gate\":{\"exit\":null,\"tree_clean_before\":true,\"tree_clean_after\":false},\"xreview\":\"not-run\",\"evidence\":[],\"findings\":[{\"severity\":\"P1\",\"claim\":\"c\",\"evidence\":\"e\"}],\"questions\":[],\"reason\":\"verification tree changed\"}"
assert_verify "verified with an unexpected field" invalid \
  "{\"verdict\":\"verified\",\"head\":\"$SHA\",\"tier\":\"T1\",\"gate\":{\"exit\":0,\"tree_clean_before\":true,\"tree_clean_after\":true},\"xreview\":\"not-run\",\"evidence\":[{\"criterion\":\"k\",\"check\":\"c\",\"result\":\"r\"}],\"findings\":[],\"questions\":[],\"extra\":1}"
assert_verify "T2 infra-block missing reason" invalid \
  "{\"verdict\":\"infra-block\",\"head\":\"$SHA\",\"tier\":\"T2\",\"gate\":{\"exit\":null,\"tree_clean_before\":true,\"tree_clean_after\":true},\"xreview\":\"not-run\",\"evidence\":[],\"findings\":[],\"questions\":[]}"

# A ``` fence or trailing text after the final JSON line breaks the "last line is plain JSON" contract.
fenced="$(printf '{"status":"pr-opened","pr":7,"head":"%s","questions":[]}\n\`\`\`\n' "$SHA")"
if schema_valid "$BUILD_SCHEMA" "$(tail -n 1 <<<"$fenced")"; then fail "fenced output: the closing fence was accepted as the final line"; fi
pass "fenced output: a trailing \`\`\` line is not valid JSON"
trailing='{"status":"pr-opened","pr":7,"head":"'"$SHA"'","questions":[]} and that is that'
if schema_valid "$BUILD_SCHEMA" "$trailing"; then fail "trailing junk: accepted"; fi
pass "trailing junk after the JSON is rejected"

# A schema using a keyword the evaluator does not implement (e.g. JSON Schema's "not") must fail
# closed before validation runs, never be silently ignored as a no-op.
echo '{"type":"object","not":{}}' > "$WORK/unsupported-keyword.json"
if schema_valid "$WORK/unsupported-keyword.json" '{}'; then
  fail "unsupported-keyword: a schema-level unknown keyword was silently accepted"
fi
pass "unsupported-keyword: a planted unknown keyword fails closed"
echo '{"type":"object","properties":{"a":{"type":"string","not":{}}}}' > "$WORK/unsupported-keyword-nested.json"
if schema_valid "$WORK/unsupported-keyword-nested.json" '{"a":"x"}'; then
  fail "unsupported-keyword-nested: an unknown keyword nested under properties was silently accepted"
fi
pass "unsupported-keyword-nested: a nested unknown keyword fails closed"

echo "ALL BUILD SKILL TESTS PASSED"
