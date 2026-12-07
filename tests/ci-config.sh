#!/usr/bin/env bash
# Invariants of the public-repo CI config: test.yml is plain tests on a GitHub-hosted runner with no
# secrets, no self-hosted runner, no private reusable workflow and no review workflow. check_workflow
# takes a workflow file and prints one line per violation; it runs on the real file, which must pass,
# and on planted copies, each of which must be rejected for its own reason.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
CASES=0
trap 'find "$WORK" -depth -delete' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; CASES=$((CASES + 1)); }

# The checker parses the workflow with ruby's stdlib YAML (on macOS and on ubuntu-24.04) so that flow,
# block and quoted spellings of the same structure are judged alike. A missing ruby fails closed.
CHECK_RB='
require "yaml"
file = ARGV[0]
text = File.read(file)
wf = YAML.safe_load(text)
bad = []
v = ->(m) { bad << m }
on = wf.key?("on") ? wf["on"] : wf[true] # YAML 1.1 reads a bare on: as true
v.("trigger: must run on pull_request and push to main") unless on.is_a?(Hash) && on.keys.sort == %w[pull_request push] &&
  on["push"] == { "branches" => ["main"] } && (on["pull_request"].nil? || on["pull_request"].is_a?(Hash) && (on["pull_request"].keys - ["types"]).empty?)
# A types filter can drop the fresh check on a push, so only the default activity set may be named.
pr = on.is_a?(Hash) ? on["pull_request"] : nil
v.("pr-types: pull_request may not filter activity types") if pr.is_a?(Hash) && pr.key?("types") && pr["types"].sort != %w[opened reopened synchronize]
v.("pull_request_target: not allowed") if text.include?("pull_request_target")
v.("secrets: no secrets. reference is allowed") if text.include?("secrets.")
v.("self-hosted: a self-hosted label is not allowed") if text.include?("self-hosted")
v.("permissions: top level must be permissions: {}") unless wf["permissions"] == {}
jobs = wf["jobs"]
v.("job: the only job must be named test") unless jobs.is_a?(Hash) && jobs.keys == ["test"]
job = jobs.is_a?(Hash) ? jobs["test"] : nil
job = {} unless job.is_a?(Hash)
v.("job-uses: a job may not call a reusable workflow") if job.key?("uses")
v.("runner: the job must run on ubuntu-24.04 and nothing else") unless job["runs-on"] == "ubuntu-24.04"
v.("permissions: the job must grant contents: read only") unless job["permissions"] == { "contents" => "read" }
steps = job["steps"].is_a?(Array) ? job["steps"] : []
steps.each do |st|
  next unless st["uses"]
  v.("unpinned-action: #{st["uses"]}") unless st["uses"] =~ /\A[^@ ]+@[0-9a-f]{40}\z/
end
gate = steps.select { |st| st["run"] == "bash tests/run.sh" }
v.("gate: job test must run exactly bash tests/run.sh, unconditionally") unless gate.size == 1 && !gate[0].key?("if") && !job.key?("if")
runs = steps.map { |st| st["run"].to_s }
# Without this step name-guard exits 2 under CI=true, which is what keeps the guard from passing blind.
v.("name-guard: must write a synthetic denylist and run name-guard under CI=true") unless (job["env"] || {})["CI"] == "true" &&
  runs.any? { |r| r =~ /AI_SKILLS_DENYLIST=.*>> "\$GITHUB_ENV"/ } && runs.any? { |r| r.include?("scripts/name-guard") }
puts bad
exit(bad.empty? ? 0 : 1)
'

check_workflow() {
  command -v ruby >/dev/null || { echo "parser: ruby is required to read the workflow"; return 1; }
  ruby -e "$CHECK_RB" "$1"
}

# The workflows directory must hold test.yml and nothing else (.yml or .yaml), or another file could
# run outside these checks.
check_dir() { # check_dir DIR
  local files
  files="$(ls -A "$1")"
  [ "$files" = "test.yml" ] || { echo "workflows: .github/workflows must hold only test.yml, found: $(echo "$files" | tr '\n' ' ')"; return 1; }
}

# The ruleset may only require contexts that a job reports, plus evidence/verified, which the verifier
# posts as a commit status.
check_ruleset() { # check_ruleset RULESET WORKFLOW
  command -v ruby >/dev/null || { echo "parser: ruby is required to read the ruleset"; return 1; }
  ruby -ryaml -rjson -e '
    jobs = YAML.safe_load(File.read(ARGV[1]))["jobs"].map { |id, j| j["name"] || id }
    rules = JSON.parse(File.read(ARGV[0]))["rules"]
    req = rules.select { |r| r["type"] == "required_status_checks" }.flat_map { |r| r["parameters"]["required_status_checks"].map { |c| c["context"] } }
    orphans = req - jobs - ["evidence/verified"]
    puts "ruleset: requires #{orphans.join(", ")} but no job reports it" unless orphans.empty?
    exit(orphans.empty? ? 0 : 1)' "$1" "$2"
}

passes() { # passes WHAT FILE
  local out
  out="$(check_workflow "$2")" || fail "$1: $out"
  pass "$1"
}
must_fail() { # must_fail WHAT FRAGMENT FILE
  local out code=0
  out="$(check_workflow "$3")" || code=$?
  [ "$code" -ne 0 ] || fail "$1: the check passed"
  case "$out" in *"$2"*) ;; *) fail "$1: expected '$2', got: $out" ;; esac
  pass "$1"
}
# plant NAME SED-ARGS...: a copy of test.yml edited with sed.
plant() {
  local name="$1"; shift
  sed "$@" "$ROOT/.github/workflows/test.yml" > "$WORK/$name.yml"
}

[ ! -e "$ROOT/.github/workflows/review.yml" ] || fail "review.yml must not exist: no hosted review in a public repo"
pass "no review.yml"
passes "test.yml passes" "$ROOT/.github/workflows/test.yml"

plant self-hosted 's|^    runs-on: .*|    runs-on: [self-hosted, ci-fresh]|'
must_fail "a self-hosted runner" "self-hosted" "$WORK/self-hosted.yml"
plant other-runner 's|ubuntu-24.04|ubuntu-latest|'
must_fail "an unpinned hosted runner image" "runner:" "$WORK/other-runner.yml"
plant secret 's|^      CI: "true"|      CI: "true"\
      TOKEN: ${{ secrets.TOKEN }}|'
must_fail "a secrets reference" "secrets:" "$WORK/secret.yml"
plant target 's|^  pull_request:|  pull_request_target:|'
must_fail "pull_request_target" "pull_request_target" "$WORK/target.yml"
plant tag 's|actions/checkout@[0-9a-f]\{40\} # v7.0.1|actions/checkout@v7|'
must_fail "an action pinned to a tag" "unpinned-action" "$WORK/tag.yml"
plant short 's|\(actions/checkout@[0-9a-f]\{39\}\)[0-9a-f]|\1|'
must_fail "an action pinned to a 39-digit sha" "unpinned-action" "$WORK/short.yml"
plant reusable 's|^    runs-on: .*|    uses: example-org/shared-ci/.github/workflows/pr-review.yml@0123456789abcdef0123456789abcdef01234567|'
must_fail "a job-level reusable workflow, even pinned to a full sha" "job-uses" "$WORK/reusable.yml"
plant step-branch 's|^      - name: Tests|      - uses: example-org/shared-ci/.github/actions/x@main\
      - name: Tests|'
must_fail "a step action on a branch" "unpinned-action" "$WORK/step-branch.yml"
plant top-perms 's|^permissions: {}|permissions:\
  contents: read|'
must_fail "top-level permissions that grant access" "permissions: top level" "$WORK/top-perms.yml"
plant job-perms 's|^      contents: read|      contents: write|'
must_fail "a job that can write" "permissions: the job" "$WORK/job-perms.yml"
plant extra-perm 's|^      contents: read|      contents: read\
      pull-requests: write|'
must_fail "a job with an extra permission" "permissions: the job" "$WORK/extra-perm.yml"
plant other-branch 's|^    branches: \[main\]|    branches: [main, release]|'
must_fail "a push to another branch" "trigger:" "$WORK/other-branch.yml"
plant any-branch 's|^    branches: \[main\]|    branches: ["**"]|'
must_fail "a push to every branch" "trigger:" "$WORK/any-branch.yml"
plant extra-trigger 's|^  push:|  workflow_dispatch:\
  push:|'
must_fail "an extra trigger" "trigger:" "$WORK/extra-trigger.yml"
{ cat "$ROOT/.github/workflows/test.yml"; printf '  other:\n    runs-on: ubuntu-24.04\n    steps:\n      - run: true\n'; } > "$WORK/extra-job.yml"
must_fail "an extra job" "job:" "$WORK/extra-job.yml"
plant top-write-all 's|^permissions: {}|permissions: write-all|'
must_fail "top-level permissions: write-all" "permissions: top level" "$WORK/top-write-all.yml"
plant top-flow 's|^permissions: {}|permissions: { contents: write }|'
must_fail "top-level permissions in flow style" "permissions: top level" "$WORK/top-flow.yml"
plant job-flow 's|^    permissions:|    permissions: { contents: read, issues: write }\
    x-ignored:|; /^      contents: read$/d'
must_fail "job permissions in flow style with an extra key" "permissions: the job" "$WORK/job-flow.yml"
plant job-read-all '/^    permissions:/,/^      contents: read$/c\
    permissions: read-all'
must_fail "job permissions: read-all" "permissions: the job" "$WORK/job-read-all.yml"
plant no-perms '/^    permissions:/,/^      contents: read$/d'
must_fail "a job with no permissions block" "permissions: the job" "$WORK/no-perms.yml"
plant no-push '/^  push:/,/^    branches/d'
must_fail "a workflow that skips push to main" "trigger:" "$WORK/no-push.yml"
plant no-denylist '/^      - name: Write a synthetic name denylist/,/^$/d'
must_fail "a job with no synthetic denylist step" "name-guard:" "$WORK/no-denylist.yml"
plant no-ci '/^      CI: "true"/d'
must_fail "a job that does not set CI=true" "name-guard:" "$WORK/no-ci.yml"
plant no-gate '/^      - name: Tests/,/^$/d'
must_fail "a job that no longer runs the project gate" "gate:" "$WORK/no-gate.yml"
plant step-if 's|^        run: bash tests/run.sh|        if: ${{ false }}\
        run: bash tests/run.sh|'
must_fail "a gate step with an if" "gate:" "$WORK/step-if.yml"
plant job-if 's|^    runs-on: ubuntu-24.04|    if: ${{ false }}\
    runs-on: ubuntu-24.04|'
must_fail "a job with an if" "gate:" "$WORK/job-if.yml"
plant types-opened 's|^  pull_request:|  pull_request:\
    types: [opened]|'
must_fail "pull_request limited to types: [opened]" "pr-types:" "$WORK/types-opened.yml"
mkdir "$WORK/wf"; cp "$ROOT/.github/workflows/test.yml" "$WORK/wf/"
check_dir "$WORK/wf" >/dev/null || fail "a directory holding only test.yml was rejected"
pass "a workflows dir holding only test.yml"
check_dir "$ROOT/.github/workflows" || fail "the real workflows dir"
pass "the real workflows dir holds only test.yml"
printf 'on: push\n' > "$WORK/wf/other.yaml"
code=0; out="$(check_dir "$WORK/wf")" || code=$?
[ "$code" -ne 0 ] && case "$out" in *"workflows:"*) true ;; *) false ;; esac || fail "an extra other.yaml passed: $out"
pass "an extra workflow file other.yaml is rejected"
plant renamed 's|^  test:$|  check:|'
must_fail "a job not named test" "job:" "$WORK/renamed.yml"

check_ruleset "$ROOT/docs/ruleset-main.json" "$ROOT/.github/workflows/test.yml" || fail "the checked-in ruleset requires a check no job reports"
pass "the ruleset requires only checks a job reports, plus evidence/verified"
sed 's|"context": "test"|"context": "ci / claude-review"|' "$ROOT/docs/ruleset-main.json" > "$WORK/orphan-ruleset.json"
code=0
out="$(check_ruleset "$WORK/orphan-ruleset.json" "$ROOT/.github/workflows/test.yml")" || code=$?
[ "$code" -ne 0 ] && case "$out" in *"ci / claude-review"*) true ;; *) false ;; esac || fail "a ruleset requiring an unreported check passed: $out"
pass "a ruleset requiring a check no job reports is rejected"

# name-guard must refuse an empty denylist under CI=true, so a missing step fails the job.
: > "$WORK/empty-denylist"
code=0
out="$(CI=true AI_SKILLS_DENYLIST="$WORK/empty-denylist" "$ROOT/scripts/name-guard" "$ROOT/README.md" 2>&1)" || code=$?
[ "$code" = 2 ] && case "$out" in *"refusing to pass under CI=true"*) true ;; *) false ;; esac \
  || fail "name-guard with an empty denylist under CI=true: exit $code: $out"
pass "name-guard dies on an empty denylist under CI=true"

echo "PASS: ci-config ($CASES cases)"
