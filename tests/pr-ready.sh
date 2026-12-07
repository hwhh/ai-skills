#!/usr/bin/env bash
# shellcheck disable=SC2016 # jq programs are single-quoted on purpose
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/scripts/pr-ready"
TEST_ROOT="$(mktemp -d)"
BIN="$TEST_ROOT/bin"
BASE="$TEST_ROOT/base"
FIXTURES="$TEST_ROOT/fixtures"
REF="acme/widgets#7"
REVIEWER="ci / claude-review"
ARGS=("$REF" --reviewer "$REVIEWER")
HEAD=1111111111111111111111111111111111111111
OLD=2222222222222222222222222222222222222222

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

trap '[ ! -d "$TEST_ROOT" ] || find "$TEST_ROOT" -depth -delete' EXIT

# Stands in for gh: serves page streams from $FIXTURES, keyed by the SHA in the request path.
# Any call other than the nine pr-ready needs exits 99, so it cannot go unnoticed.
# FAKE_GH_FAIL=<name> makes that call exit 1; FAKE_GH_GARBAGE=<name> makes it print truncated JSON.
mkdir -p "$BIN"
cat > "$BIN/gh" <<'EOF'
#!/usr/bin/env bash
args="$*"
case "$args" in
  *"node(id"*) for a in "$@"; do case "$a" in id=*) name="thread-${a#id=}" ;; esac; done ;;
  *reviewThreads*) name=threads ;;
  *latestOpinionatedReviews*) name=reviews ;;
  *mergeStateStatus*) name=pr ;;
  */check-runs*)
    case "$args" in *filter=latest*) ;; *) echo "check-runs without filter=latest: $args" >&2; exit 99 ;; esac
    name="checks-$(sed -E 's#.*/commits/([0-9a-f]+)/.*#\1#' <<<"$args")" ;;
  "api user"*) echo "${FAKE_GH_USER:-owner}"; exit 0 ;;
  */pulls/*/files*) name=files ;;
  */issues/comments/*) name="comment-${args##*/}" ;;
  */statuses*) name="statuses-$(sed -E 's#.*/commits/([0-9a-f]+)/.*#\1#' <<<"$args")" ;;
  *) echo "unexpected gh call: $args" >&2; exit 99 ;;
esac
short="${name%%-*}"
if [ "${FAKE_GH_FAIL:-}" = "$short" ]; then echo "gh: HTTP 502" >&2; exit 1; fi
if [ "${FAKE_GH_GARBAGE:-}" = "$short" ]; then echo '{"data":'; exit 0; fi
file="$FIXTURES/$name.json"
if [ ! -f "$file" ]; then
  case "$short" in checks) file="$FIXTURES/empty-checks.json" ;; statuses) file="$FIXTURES/empty-statuses.json" ;; esac
fi
case "$short" in
  pr) cat "$file"; exit 0 ;;
  comment) [ -f "$file" ] || { echo "gh: HTTP 404" >&2; exit 1; }; cat "$file"; exit 0 ;;
  *) case "$args" in *--paginate*) ;; *) echo "unpaginated call: $args" >&2; exit 99 ;; esac ;;
esac
case "$args" in *--slurp*) jq -s . "$file" ;; *) cat "$file" ;; esac
EOF
chmod +x "$BIN/gh"

mkdir -p "$BASE"
jq -nc --arg head "$HEAD" '{data: {repository: {pullRequest: {
  state: "OPEN", isDraft: false, mergeStateStatus: "CLEAN", headRefOid: $head,
  additions: 40, deletions: 10, author: {login: "agent"},
  commits: {nodes: [{commit: {committedDate: "2026-01-01T00:00:00Z"}}]}}}}}' > "$BASE/pr.json"
jq -nc '{data: {repository: {pullRequest: {latestOpinionatedReviews: {
  pageInfo: {hasNextPage: false, endCursor: null},
  nodes: [{state: "APPROVED", authorAssociation: "COLLABORATOR", author: {login: "teammate", __typename: "User"}}]}}}}}' > "$BASE/reviews.json"
jq -nc '{data: {repository: {pullRequest: {reviewThreads: {
  pageInfo: {hasNextPage: false, endCursor: null}, nodes: []}}}}}' > "$BASE/threads.json"
jq -nc '{total_count: 2, check_runs: [
  {name: "ci / claude-review", status: "completed", conclusion: "success"},
  {name: "ci / test", status: "completed", conclusion: "success"}]}' > "$BASE/checks-$HEAD.json"
jq -nc '[{context: "evidence/verified", state: "success", creator: {login: "owner"}, target_url: "https://github.com/acme/widgets/pull/7#issuecomment-55"}]' \
  > "$BASE/statuses-$HEAD.json"
jq -nc --arg head "$HEAD" '{body: "evidence\n\nverdict: verified @ \($head)\n", created_at: "2026-01-02T00:00:00Z", user: {login: "owner"},
  issue_url: "https://api.github.com/repos/acme/widgets/issues/7"}' > "$BASE/comment-55.json"
echo '[{"filename":"scripts/pr-ready"},{"filename":"docs/notes.md"}]' > "$BASE/files.json"
echo '{"total_count":0,"check_runs":[]}' > "$BASE/empty-checks.json"
echo '[]' > "$BASE/empty-statuses.json"

reset() { rm -rf "$FIXTURES"; cp -R "$BASE" "$FIXTURES"; }

# edit <fixture> <jq filter> [jq args]: rewrites every page in the fixture.
edit() {
  local name=$1 file="$FIXTURES/$1.json" filter=$2
  shift 2
  jq -c "$@" "$filter" "$file" > "$file.new"
  # Edits to a thread's opening comment apply to the same comment in its reply list.
  if [ "$name" = threads ]; then
    jq -c 'if (.data.repository.pullRequest.reviewThreads.nodes | type) == "array" then
      .data.repository.pullRequest.reviewThreads.nodes |= map(if (.opening.nodes | length) > 0 and (.comments.nodes | length) > 0
        then .comments.nodes[0] = (.opening.nodes[0] + {url: .comments.nodes[0].url}) else . end) else . end' "$file.new" > "$file.sync"
    mv "$file.sync" "$file.new"
  fi
  mv "$file.new" "$file"
}
pr_set() { edit pr ".data.repository.pullRequest.$1"; }
check_is() { # <name> <status> <conclusion, empty for none>
  edit "checks-$HEAD" '(.check_runs[] | select(.name == $n)) |= (.status = $s | .conclusion = ($c | if . == "" then null else . end))' \
    --arg n "$1" --arg s "$2" --arg c "$3"
}
evidence_is() { edit "statuses-$HEAD" '.[0].state = $s' --arg s "$1"; }
add_run() { # <name> <suite> <started_at, empty for null> <status> <conclusion, empty for null>
  edit "checks-$HEAD" '.check_runs += [{name: $n, check_suite: {id: $i}, status: $s,
    started_at: ($t | if . == "" then null else . end), conclusion: ($c | if . == "" then null else . end)}]' \
    --arg n "$1" --argjson i "$2" --arg t "$3" --arg s "$4" --arg c "$5"
}
add_review() { # <state> <association> <login> <typename>
  edit reviews '.data.repository.pullRequest.latestOpinionatedReviews.nodes += [{state: $s, authorAssociation: $a, author: {login: $l, __typename: $t}}]' --arg s "$1" --arg a "$2" --arg l "$3" --arg t "$4"
}
thread_node() { # <resolved> <url> <commenter...>: opener first, latest last; "stranger" is an outsider
  local resolved=$1 url=$2
  shift 2
  jq -nc --argjson r "$resolved" --arg u "$url" \
    '[$ARGS.positional[] | {url: $u, authorAssociation: (if . == "stranger" or . == "mallory" then "NONE" else "COLLABORATOR" end),
        author: {login: ., __typename: "User"}}] as $c
    | {id: "T1", isResolved: $r, opening: {nodes: [$c[0] | del(.url)]},
       comments: {pageInfo: {hasNextPage: false, endCursor: null}, nodes: $c}}' --args "$@"
}
reply() { # <login> <association>: appends a reply to every thread
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].comments |=
    (.nodes += [{url: .nodes[0].url, authorAssociation: $a, author: {login: $l, __typename: "User"}}])' \
    --arg l "$1" --arg a "$2"
}
# Thread ids are unique, as on GitHub: the first thread is T1, later ones T2, T3, ...
add_thread() {
  edit threads '.data.repository.pullRequest.reviewThreads.nodes |= (length as $n | . + [$t | if $n > 0 then .id = "T\($n + 1)" else . end])' \
    --argjson t "$(thread_node "$@")"
}
add_thread_page() {
  jq -c '.data.repository.pullRequest.reviewThreads.nodes = [$t | .id = "page-\(.comments.nodes[0].url | gsub("[^A-Za-z0-9]"; "-"))"]' --argjson t "$(thread_node "$@")" \
    "$BASE/threads.json" >> "$FIXTURES/threads.json"
}

# expect <name> <exit code> <jq predicate on stdout> [pr-ready args]
expect() {
  local name=$1 want=$2 predicate=$3 out code=0
  shift 3
  out=$(PATH="$BIN:$PATH" FIXTURES="$FIXTURES" "$SCRIPT" "$@" 2>"$TEST_ROOT/stderr") || code=$?
  [ "$code" -eq "$want" ] || fail "$name: exit $code, want $want: $out $(cat "$TEST_ROOT/stderr")"
  jq -e "$predicate" <<<"$out" >/dev/null || fail "$name: output fails '$predicate': $out"
  jq -e '(has("reasons") | not) or ((.codes | length) == (.reasons | length))' <<<"$out" >/dev/null ||
    fail "$name: codes do not match reasons one to one: $out"
  pass "$name"
}
not_ready() { expect "$1" 1 ".ready == false and (.reasons | any(test(\"$2\")))" "${ARGS[@]}"; }
error() { expect "$1" 2 '.ready == false and (.error | length > 0)' "${ARGS[@]}"; }

test_ready() {
  reset
  expect "ready exits 0" 0 \
    ".ready and .eligible and .reasons == [] and .rebutted == [] and .head == \"$HEAD\" and .warning == null" "${ARGS[@]}"
  [ "$(PATH="$BIN:$PATH" FIXTURES="$FIXTURES" "$SCRIPT" "${ARGS[@]}" | wc -l)" -eq 1 ] || fail "output is not one line"
  reset; check_is "ci / test" completed neutral
  expect "neutral non-reviewer check passes" 0 '.ready' "${ARGS[@]}"
  reset; check_is "ci / test" completed skipped
  expect "skipped non-reviewer check passes" 0 '.ready' "${ARGS[@]}"
}

test_pull_request_state() {
  reset; pr_set 'isDraft = true'; not_ready "draft" "draft"
  reset; pr_set 'state = "CLOSED"'; not_ready "closed" "closed"
  reset; pr_set 'state = "MERGED"'; not_ready "merged" "merged"
  local state
  for state in BLOCKED UNKNOWN UNSTABLE BEHIND DIRTY HAS_HOOKS DRAFT; do
    reset; pr_set "mergeStateStatus = \"$state\""; not_ready "mergeStateStatus $state" "$state"
  done
  reset; add_review CHANGES_REQUESTED COLLABORATOR teammate User
  not_ready "latest review requests changes" "changes requested by teammate"
}

test_checks() {
  local conclusion
  reset; check_is "ci / claude-review" in_progress ""; not_ready "reviewer pending" "ci / claude-review is in_progress"
  reset; check_is "ci / claude-review" queued ""; not_ready "reviewer queued" "ci / claude-review is queued"
  for conclusion in failure skipped neutral cancelled timed_out action_required; do
    reset; check_is "ci / claude-review" completed "$conclusion"
    not_ready "reviewer $conclusion" "check-run ci / claude-review $conclusion"
  done
  reset; edit "checks-$HEAD" '.check_runs |= map(select(.name != "ci / claude-review"))'
  not_ready "reviewer check missing" "claude-review missing"
  reset; mv "$FIXTURES/checks-$HEAD.json" "$FIXTURES/checks-$OLD.json"
  not_ready "reviewer success only on an older sha" "claude-review missing"
  reset; check_is "ci / test" in_progress ""; not_ready "other check pending" "check-run ci / test is in_progress"
  for conclusion in failure cancelled timed_out action_required startup_failure; do
    reset; check_is "ci / test" completed "$conclusion"; not_ready "other check $conclusion" "ci / test $conclusion"
  done
  reset; edit "checks-$HEAD" '.check_runs[1].conclusion = null'
  not_ready "completed check without a conclusion" "ci / test"
  reset; edit "checks-$HEAD" '.check_runs |= map(select(.name != "ci / claude-review"))'
  jq -c '.check_runs |= map(select(.name == "ci / claude-review"))' "$BASE/checks-$HEAD.json" >> "$FIXTURES/checks-$HEAD.json"
  expect "reviewer check found on page 2" 0 '.ready' "${ARGS[@]}"
  reset; jq -c '.check_runs = [{name: "ci / lint", status: "queued", conclusion: null}]' "$BASE/checks-$HEAD.json" \
    >> "$FIXTURES/checks-$HEAD.json"
  not_ready "pending check on page 2" "ci / lint is queued"
}

test_check_run_selection() {
  local early=2026-01-01T00:00:00Z late=2026-01-02T00:00:00Z name
  reset; add_run "ci / test" 1 $early completed failure
  not_ready "two same-name runs, the failing one older" "check-run ci / test failure"
  reset; add_run "ci / test" 1 $late completed failure
  not_ready "two same-name runs, the failing one newer" "check-run ci / test failure"
  reset; add_run "ci / test" 1 "" completed failure
  not_ready "two same-name runs, the failing one without started_at" "check-run ci / test failure"
  reset; add_run "ci / test" 1 "" completed success
  expect "two same-name runs, both green" 0 '.ready' "${ARGS[@]}"

  reset; edit "checks-$HEAD" '.check_runs[1].check_suite = {id: 2} | .check_runs[1].started_at = "'$late'"'
  add_run "ci / test" 1 $early completed failure
  not_ready "same name in two suites, the older suite failing" "check-run ci / test failure"
  reset; edit "checks-$HEAD" '.check_runs[1].check_suite = {id: 2} | .check_runs[1].started_at = "'$early'"'
  add_run "ci / test" 1 $late completed failure
  not_ready "same name in two suites, the newer suite failing" "check-run ci / test failure"
  reset; add_run "ci / claude-review" 1 $early completed failure
  not_ready "reviewer name in two suites, one failing" "check-run ci / claude-review failure"
  reset; add_run "ci / claude-review" 1 $early completed skipped
  not_ready "reviewer name in two suites, one skipped" "check-run ci / claude-review skipped"
  reset; add_run "ci / claude-review" 1 "" in_progress ""
  not_ready "reviewer re-run in progress beside a success" "check-run ci / claude-review is in_progress"
  reset; add_run "ci / claude-review" 1 $early completed success; add_run "ci / test" 1 $early completed skipped
  expect "reviewer and other names green in two suites" 0 '.ready' "${ARGS[@]}"

  reset; add_run "ci / lint" 1 "" queued ""
  not_ready "queued run" "check-run ci / lint is queued"
  reset; add_run "ci / test" 1 "" queued ""
  not_ready "queued re-run beside a success" "check-run ci / test is queued"
  reset; add_run "ci / lint" 1 "" waiting ""
  not_ready "waiting run" "check-run ci / lint is waiting"

  reset; add_run "ci / lint" 1 "" completed success
  expect "completed success with null started_at is judged on its conclusion" 0 '.ready' "${ARGS[@]}"
  reset; edit "checks-$HEAD" '.check_runs |= map(del(.started_at))'
  expect "completed success with no started_at field is judged on its conclusion" 0 '.ready' "${ARGS[@]}"
  reset; add_run "ci / lint" 1 "" completed failure
  not_ready "completed failure with null started_at" "check-run ci / lint failure"
  reset; add_run "ci / test" 1 "" completed failure
  not_ready "completed failure with null started_at beside a dated success" "check-run ci / test failure"
  reset; edit "checks-$HEAD" '.check_runs[1].started_at = "'$late'"'; add_run "ci / test" 1 "" completed failure
  not_ready "completed failure with null started_at beside a later success" "check-run ci / test failure"
  reset; add_run "ci / claude-review" 1 "" completed failure
  not_ready "reviewer failure with null started_at" "check-run ci / claude-review failure"

  for name in status conclusion; do
    reset; edit "checks-$HEAD" ".check_runs[1] |= del(.$name)"
    not_ready "run without $name" "check-run ci / test"
  done
  reset; edit "checks-$HEAD" '.check_runs[1].status = "paused"'
  not_ready "unknown status" "check-run ci / test is paused"
  reset; edit "checks-$HEAD" '.check_runs[1].conclusion = "stale"'
  not_ready "unknown conclusion" "check-run ci / test stale"
  reset; add_run none 1 "" completed failure
  expect "a run named none is still judged under --reviewer none" 1 '.reasons | any(test("check-run none failure"))' "$REF" --reviewer none

  reset; for name in lint build docs; do add_run "ci / $name" 1 $early completed success; add_run "ci / $name" 2 $late completed neutral; done
  expect "every run green" 0 '.ready and .reasons == []' "${ARGS[@]}"
}

test_check_run_pagination() {
  local green
  green=$(jq -nc '[range(100) | {name: "ci / job \(.)", status: "completed", conclusion: "success"}]')
  reset; jq -c --argjson g "$green" '.check_runs = $g' "$BASE/checks-$HEAD.json" > "$FIXTURES/checks-$HEAD.json"
  jq -c '.check_runs = [{name: "ci / claude-review", status: "completed", conclusion: "success"}]' "$BASE/checks-$HEAD.json" \
    >> "$FIXTURES/checks-$HEAD.json"
  expect "101 green runs over two pages" 0 '.ready' "${ARGS[@]}"
  jq -c '.check_runs = [{name: "ci / late", status: "completed", conclusion: "failure"}]' "$BASE/checks-$HEAD.json" \
    >> "$FIXTURES/checks-$HEAD.json"
  not_ready "failing run as the 102nd" "check-run ci / late failure"
}

test_evidence() {
  local state
  reset; rm "$FIXTURES/statuses-$HEAD.json"; not_ready "evidence status missing" "evidence/verified is missing"
  reset; mv "$FIXTURES/statuses-$HEAD.json" "$FIXTURES/statuses-$OLD.json"
  not_ready "evidence stale on an old sha" "evidence/verified is missing"
  for state in failure error pending; do
    reset; evidence_is "$state"; not_ready "evidence $state" "evidence/verified is $state"
  done
  reset; edit "statuses-$HEAD" '[.[0], {context: "evidence/verified", state: "failure"}]'
  expect "newest evidence status wins when success" 0 '.ready' "${ARGS[@]}"
  reset; edit "statuses-$HEAD" '[{context: "evidence/verified", state: "failure"}, .[0]]'
  not_ready "newest evidence status wins when failure" "evidence/verified is failure"
  reset; edit "statuses-$HEAD" '[{context: "other/context", state: "success"}]'
  not_ready "success from another context is not evidence" "evidence/verified is missing"
}

test_verdict() {
  local url=https://github.com/acme/widgets/pull/7#issuecomment-55
  status_url() { edit "statuses-$HEAD" '.[0].target_url = $u' --arg u "$1"; }
  comment_is() { edit comment-55 ".$1"; }
  reset; edit "statuses-$HEAD" '.[0] |= del(.target_url)'
  not_ready "status without target_url" "no verdict for the head: no linked comment"
  reset; status_url "https://example.test/not-github"
  not_ready "target_url that is not a comment" "no linked comment"
  reset; status_url "https://github.com/acme/widgets/pull/7#issuecomment-55"
  expect "owner/repo casing differs between the ref and the comment URL" 0 '.ready' Acme/Widgets#7 --reviewer "$REVIEWER"
  reset; status_url "https://github.com/acme/widgets/pull/8#issuecomment-55"
  not_ready "target_url on another PR" "no linked comment"
  reset; status_url "https://github.com/acme/widgets/pull/7#issuecomment-99"
  not_ready "target_url to a comment GitHub cannot find" "no linked comment"
  reset; comment_is 'issue_url = "https://api.github.com/repos/acme/widgets/issues/8"'
  not_ready "comment id belongs to another issue" "another issue"
  reset; comment_is "body = \"verdict: verified @ $OLD\""
  not_ready "verdict naming a different sha" "no verdict line for the head"
  reset; comment_is "body = \"verdict: verified @ ${HEAD:0:7}\""
  not_ready "verdict with a short sha" "no verdict line for the head"
  reset; comment_is 'body = "verified, no verdict line"'
  not_ready "comment without a verdict line" "no verdict line for the head"
  reset; comment_is 'created_at = "2025-12-31T23:59:59Z"'
  not_ready "verdict comment older than the head commit" "not newer than the head commit"
  reset; comment_is 'created_at = "2026-01-01T00:00:00Z"'
  not_ready "verdict comment created at the head commit's second" "not newer than the head commit"
  reset; comment_is "body = \"notes\\r\\nverdict: verified @ $HEAD\\r\\nmore\""
  expect "verdict line among other text with CRLF" 0 '.ready' "${ARGS[@]}"
  reset; edit "statuses-$HEAD" '.[0].creator.login = "mallory"'
  not_ready "status created by someone other than the verifier" "not the verifier owner"
  reset; edit comment-55 '.user.login = "mallory"'
  not_ready "comment written by someone other than the verifier" "not the verifier owner"
  reset; edit "statuses-$HEAD" '.[0].creator.login = "mallory"'; edit comment-55 '.user.login = "mallory"'
  expect "an impostor status and comment that match each other are rejected" 1 \
    '.codes == [{code: "verdict-missing", class: "wait"}]' "${ARGS[@]}"
  reset; edit "statuses-$HEAD" '.[0] |= del(.creator)'
  not_ready "status without a creator" "not the verifier"
  reset; edit comment-55 'del(.user)'
  not_ready "comment without an author" "not the verifier"
  reset; edit "statuses-$HEAD" '.[0].creator.login = "mallory"'; edit comment-55 '.user.login = "mallory"'
  out=$(PATH="$BIN:$PATH" FIXTURES="$FIXTURES" FAKE_GH_USER=mallory "$SCRIPT" "${ARGS[@]}") ||
    fail "verifier identity follows the gh user: $out"
  jq -e '.ready' <<<"$out" >/dev/null || fail "verifier identity follows the gh user: $out"
  pass "verifier identity is the authenticated gh user"
  reset; evidence_is failure; status_url "$url"
  expect "an unsuccessful status reports only its own state" 1 '.codes == [{code: "evidence-failure", class: "rework"}]' "${ARGS[@]}"
  reset; status_url "https://example.test/x"
  expect "verdict-missing is a wait" 1 '.codes == [{code: "verdict-missing", class: "wait"}]' "${ARGS[@]}"
}

test_threads() {
  reset; add_thread false "https://example.test/open" reviewer-bot
  expect "unresolved thread" 1 '.ready == false and (.reasons | any(test("unresolved review thread https://example.test/open")))' "${ARGS[@]}"
  reset; add_thread true "https://example.test/resolved" reviewer-bot
  expect "resolved thread" 0 '.ready and .rebutted == []' "${ARGS[@]}"
  reset; add_thread false "https://example.test/rebutted" reviewer-bot agent
  expect "thread opened by another and answered by the PR author is rebutted and listed" 0 \
    '.ready and .reasons == [] and .rebutted == ["https://example.test/rebutted"]' "${ARGS[@]}"
  reset; add_thread false "https://example.test/own" agent
  expect "thread opened by the PR author alone is unresolved" 1 \
    '(.reasons | any(test("unresolved review thread https://example.test/own"))) and .rebutted == []' "${ARGS[@]}"
  reset; add_thread false "https://example.test/reopened" reviewer-bot agent reviewer-bot
  expect "thread the reviewer answered again is unresolved" 1 \
    '(.reasons | any(test("unresolved review thread https://example.test/reopened"))) and .rebutted == []' "${ARGS[@]}"
  reset; add_thread false "https://example.test/rebutted" reviewer-bot agent; add_thread false "https://example.test/open" reviewer-bot
  expect "rebutted thread does not hide an open one" 1 \
    '(.reasons | length) == 1 and .rebutted == ["https://example.test/rebutted"]' "${ARGS[@]}"
  reset; add_thread_page false "https://example.test/page2" reviewer-bot
  not_ready "unanswered thread on page 2" "page2"
  reset; add_thread_page false "https://example.test/page2" reviewer-bot agent
  expect "rebutted thread on page 2 is listed" 0 '.ready and .rebutted == ["https://example.test/page2"]' "${ARGS[@]}"
  reset; edit threads '.data.repository.pullRequest.reviewThreads.nodes += [{isResolved: false, opening: {nodes: []}, comments: {nodes: []}}]'
  error "unresolved thread without an opening comment"
  reset; edit threads '.data.repository.pullRequest.reviewThreads.nodes += [{id: "T2", isResolved: false,
    opening: {nodes: [{authorAssociation: "OWNER", author: {login: "teammate", __typename: "User"}}]}, comments: {pageInfo: {hasNextPage: false, endCursor: null}, nodes: [{url: "t", authorAssociation: "OWNER", author: {login: "teammate", __typename: "User"}},
      {url: "u", authorAssociation: "NONE", author: null}]}}]'
  not_ready "trusted thread whose last author was deleted" "unresolved review thread t"
}

# A public PR takes comments from anyone: only OWNER/MEMBER/COLLABORATOR authors and named bots count.
test_trusted_feedback() {
  local assoc
  for assoc in OWNER MEMBER COLLABORATOR; do
    reset; add_thread false "https://x/t" teammate; edit threads '.data.repository.pullRequest.reviewThreads.nodes[].opening.nodes[0].authorAssociation = $a' --arg a "$assoc"
    not_ready "thread by a $assoc blocks" "unresolved review thread https://x/t"
    reset; add_review CHANGES_REQUESTED "$assoc" teammate User
    not_ready "changes requested by a $assoc blocks" "changes requested by teammate"
  done
  for assoc in NONE CONTRIBUTOR FIRST_TIME_CONTRIBUTOR FIRST_TIMER MANNEQUIN; do
    reset; add_thread false "https://x/t" mallory; edit threads '.data.repository.pullRequest.reviewThreads.nodes[].opening.nodes[0].authorAssociation = $a' --arg a "$assoc"
    expect "thread by a $assoc is ignored" 0 '.ready and .codes == []' "${ARGS[@]}"
    reset; add_review CHANGES_REQUESTED "$assoc" mallory User
    expect "changes requested by a $assoc is ignored" 0 '.ready and .codes == []' "${ARGS[@]}"
  done
  local bot
  for bot in github-actions "github-actions[bot]"; do
    reset; add_thread false "https://x/t" "$bot"
    edit threads '.data.repository.pullRequest.reviewThreads.nodes[].opening.nodes[0] |= (.authorAssociation = "NONE" | .author.__typename = "Bot")'
    not_ready "thread by named bot $bot blocks" "unresolved review thread https://x/t"
    reset; add_review CHANGES_REQUESTED NONE "$bot" Bot
    not_ready "changes requested by named bot $bot blocks" "changes requested by"
  done
  reset; add_thread false "https://x/t" other-app
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].opening.nodes[0] |= (.authorAssociation = "NONE" | .author.__typename = "Bot")'
  expect "thread by an unlisted Bot is ignored" 0 '.ready' "${ARGS[@]}"
  reset; add_review CHANGES_REQUESTED NONE other-app Bot
  expect "changes requested by an unlisted Bot is ignored" 0 '.ready' "${ARGS[@]}"
  reset; add_thread false "https://x/t" github-actions
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].opening.nodes[0] |= (.authorAssociation = "NONE")'
  expect "a User named like a listed bot is ignored" 0 '.ready' "${ARGS[@]}"
  reset; add_thread false "https://x/t" teammate
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].opening.nodes[0] |= (.author = null)'
  expect "thread by a deleted account is ignored" 0 '.ready' "${ARGS[@]}"
  reset; edit reviews '.data.repository.pullRequest.latestOpinionatedReviews.nodes += [{state: "CHANGES_REQUESTED", authorAssociation: "OWNER", author: null}]'
  expect "changes requested by a deleted account is ignored" 0 '.ready' "${ARGS[@]}"
  reset; add_thread false "https://x/t" mallory
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].opening.nodes[0].authorAssociation = "NONE"'
  add_thread false "https://x/own" teammate
  expect "a stranger's thread does not hide a trusted one" 1 '.reasons == ["unresolved review thread https://x/own"]' "${ARGS[@]}"

  reset; add_review CHANGES_REQUESTED OWNER teammate User
  edit reviews '.data.repository.pullRequest.latestOpinionatedReviews.nodes[1] |= del(.authorAssociation)'
  error "review without authorAssociation"
  reset; add_review APPROVED OWNER teammate User
  edit reviews '.data.repository.pullRequest.latestOpinionatedReviews.nodes[1] |= del(.author)'
  error "review without author key"
  reset; add_review APPROVED OWNER teammate User
  edit reviews '.data.repository.pullRequest.latestOpinionatedReviews.nodes[1].author |= del(.login)'
  error "review author without login"
  reset; add_review APPROVED OWNER teammate User
  edit reviews '.data.repository.pullRequest.latestOpinionatedReviews.nodes[1].author |= del(.__typename)'
  error "review author without __typename"
  reset; add_thread false "https://x/t" teammate
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].opening.nodes[0] |= del(.authorAssociation)'
  error "thread opening without authorAssociation"
  reset; add_thread false "https://x/t" teammate
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].opening.nodes[0] |= del(.author)'
  error "thread opening without author key"
  reset; add_thread false "https://x/t" teammate
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].opening.nodes[0].author |= del(.login)'
  error "thread opening author without login"
  reset; add_thread false "https://x/t" teammate
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].opening.nodes[0].author |= del(.__typename)'
  error "thread opening author without __typename"
}

# Outsiders can reply anywhere on a public PR: their replies must neither undo a rebuttal nor block a nit.
test_untrusted_replies() {
  reset; add_thread false "https://x/rebut" teammate agent stranger
  expect "a stranger's reply does not undo a rebuttal" 0 '.ready and .rebutted == ["https://x/rebut"]' "${ARGS[@]}"
  reset; add_thread false "https://x/reopen" teammate agent stranger teammate
  not_ready "a trusted reply after the rebuttal reopens the thread" "unresolved review thread https://x/reopen"
  nit_fixture; reply stranger NONE
  expect "a stranger's reply keeps a Shipyard nit optional" 0 '.ready and .codes == []' "${ARGS[@]}"
  nit_fixture; reply teammate COLLABORATOR
  expect "a trusted reply to a Shipyard nit blocks" 1 '.codes == [{code: "unresolved-thread", class: "rework"}]' "${ARGS[@]}"
  nit_fixture; reply agent NONE
  expect "the PR author's reply to a Shipyard nit blocks as a rebuttal" 0 '.ready and .rebutted == ["https://example.test/shipyard-nit"]' "${ARGS[@]}"
  reset; add_thread false "https://x/t" teammate
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].comments.nodes += [{url: "u", author: {login: "stranger", __typename: "User"}}]
'
  error "reply without authorAssociation"
  reset; add_thread false "https://x/t" teammate; reply stranger NONE
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].comments.nodes[1] |= del(.author)'
  error "reply without author key"
  reset; add_thread false "https://x/t" teammate; reply stranger NONE
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].comments.nodes[1].author |= del(.login)'
  error "reply author without login"
  reset; add_thread false "https://x/t" teammate; reply stranger NONE
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].comments.nodes[1].author |= del(.__typename)'
  error "reply author without __typename"
  reset; add_thread false "https://x/rebut" teammate agent; reply stranger NONE
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].comments.nodes[2].author = null'
  expect "a deleted reply author is untrusted, not malformed" 0 '.ready and .rebutted == ["https://x/rebut"]' "${ARGS[@]}"
}

# A thread's replies, as the API pages them: 100 per page, the first page in the thread listing.
spam() { jq -nc --argjson n "$1" '[range($n) | {url: "https://x/spam\(.)", authorAssociation: "NONE", author: {login: "mallory", __typename: "User"}}]'; }
# long_thread <resolved> <total replies> [jq program editing the reply list]: an outsider's thread with total replies.
long_thread() {
  local all="$TEST_ROOT/all.json"
  spam "$2" | jq -c "${3:-.}" > "$all"
  reset; add_thread "$1" "https://x/long" mallory
  jq -c '.data.repository.pullRequest.reviewThreads.nodes[].comments |= {nodes: $all[0][:100],
    pageInfo: {hasNextPage: ($all[0] | length > 100), endCursor: "c1"}}' --slurpfile all "$all" "$FIXTURES/threads.json" > "$FIXTURES/threads.new"
  mv "$FIXTURES/threads.new" "$FIXTURES/threads.json"
  jq -nc --slurpfile all "$all" '$all[0] as $all | [$all[100:] | _nwise(100)] as $p | $p | to_entries[]
    | {data: {node: {comments: {nodes: .value, pageInfo: {hasNextPage: (.key < ($p | length - 1)), endCursor: "c\(.key + 2)"}}}}}' \
    > "$FIXTURES/thread-T1.json"
}
test_long_threads() {
  long_thread true 150
  expect "a resolved thread with 150 replies is skipped" 0 '.ready' "${ARGS[@]}"
  long_thread true 3
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].comments.nodes[1].authorAssociation = "SURPRISE"'
  expect "a resolved thread with a malformed reply is skipped" 0 '.ready' "${ARGS[@]}"
  long_thread false 150
  expect "an unresolved thread with 150 outsider replies is fetched in full and ignored" 0 '.ready and .codes == []' "${ARGS[@]}"
  long_thread false 250 '.[120] |= (.authorAssociation = "COLLABORATOR" | .author.login = "teammate" | .url = "https://x/objection")'
  not_ready "a trusted objection on the second reply page blocks" "unresolved review thread https://x/objection"
  long_thread false 250 '.[220] |= (.authorAssociation = "COLLABORATOR" | .author.login = "teammate" | .url = "https://x/objection")'
  not_ready "a trusted objection on the third reply page blocks" "unresolved review thread https://x/objection"
  long_thread false 150
  FAKE_GH_FAIL=thread error "reply pages that cannot be fetched"
  long_thread false 150; rm "$FIXTURES/thread-T1.json"
  error "reply pages missing"
  long_thread false 150
  edit thread-T1 '.data.node.comments.nodes[0].authorAssociation = "SURPRISE"'
  error "a malformed reply on a later page"
  long_thread false 250
  edit thread-T1 '.data.node.comments.pageInfo.hasNextPage = true'
  error "reply pagination that never ends"
  long_thread false 150
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[] |= del(.id)'
  error "a thread with more replies but no id"
  long_thread false 150
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].id = ""'
  error "a thread with more replies and an empty id"
  long_thread false 150
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].comments.pageInfo.endCursor = ""'
  error "a thread with more replies and an empty cursor"
  long_thread false 150
  edit threads '.data.repository.pullRequest.reviewThreads.nodes += [.data.repository.pullRequest.reviewThreads.nodes[0]]'
  error "two threads sharing one id"
  # Replies fetched for the paginated thread would be merged into every node with its id, so a second
  # unresolved thread with the same id (an unanswered objection here) would count as rebutted.
  long_thread false 150 '.[0] |= (.authorAssociation = "COLLABORATOR" | .author.login = "teammate") | .[-1] |= (.authorAssociation = "OWNER" | .author.login = "agent")'
  add_thread false "https://x/objection" teammate
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[1].id = "T1"'
  error "a paginated and a non-paginated unresolved thread sharing one id"
  reset; add_thread true "https://x/r1" teammate; add_thread true "https://x/r2" teammate
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].id = "T1"'
  error "two resolved threads sharing one id"
  reset; add_thread false "https://x/t" teammate
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[] |= del(.id)'
  error "an unresolved thread with no id and no further pages"
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].id = "bad id"'
  error "an unresolved thread with a malformed id and no further pages"
  # "T1\nT1" would split into two ids that match no thread, so the trusted objection on page 2 would never merge.
  long_thread false 250 '.[120] |= (.authorAssociation = "COLLABORATOR" | .author.login = "teammate" | .url = "https://x/objection")'
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].id = "T1\nT1"'
  error "a thread id containing a newline"
  long_thread false 250 '.[120] |= (.authorAssociation = "COLLABORATOR" | .author.login = "teammate" | .url = "https://x/objection")'
  cp "$FIXTURES/thread-T1.json" "$FIXTURES/thread-T 1.json"
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].id = "T 1"'
  error "a thread id containing a space"
  # About 1 MB of reply pages: far past a single command-line argument, so no jq argument may carry them.
  long_thread false 3000 'map(.body = ("x" * 300)) | .[2900] |= (.authorAssociation = "COLLABORATOR" | .author.login = "teammate" | .url = "https://x/objection")'
  not_ready "a trusted objection among 3000 long replies blocks" "unresolved review thread https://x/objection"
}

# The reported URLs are the comments the gate counted, not an outsider's later reply.
test_counted_urls() {
  reset; add_thread false "https://x/t" teammate agent stranger
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].comments.nodes |= (to_entries | map(.value.url = "https://x/c\(.key)" | .value))'
  expect "the rebutted URL is the PR author's reply, not an outsider's" 0 '.ready and .rebutted == ["https://x/c1"]' "${ARGS[@]}"
  reset; add_thread false "https://x/t" teammate stranger
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].comments.nodes |= (to_entries | map(.value.url = "https://x/c\(.key)" | .value))'
  expect "the unresolved reason names the last counted comment, not an outsider's" 1 '.reasons == ["unresolved review thread https://x/c0"]' "${ARGS[@]}"
}

test_trusted_in_outsider_thread() {
  reset; add_thread false "https://x/o" mallory teammate
  not_ready "a maintainer's objection in an outsider's thread blocks" "unresolved review thread https://x/o"
  reset; add_thread false "https://x/o" mallory stranger
  expect "an outsider-only thread is ignored" 0 '.ready and .codes == []' "${ARGS[@]}"
  reset; add_thread false "https://x/o" mallory teammate agent
  expect "an outsider thread with an objection and an author reply is rebutted" 0 '.ready and .rebutted == ["https://x/o"]' "${ARGS[@]}"
  reset; add_thread false "https://x/o" mallory agent
  expect "an outsider thread answered only by the author is ignored" 0 '.ready and .rebutted == []' "${ARGS[@]}"
}

test_actor_identity() {
  local bad
  for bad in '{login: "github-actions", __typename: ""}' '{login: "github-actions", __typename: "Alien"}' '{login: "", __typename: "User"}'; do
    reset; add_review CHANGES_REQUESTED COLLABORATOR x User
    edit reviews '.data.repository.pullRequest.latestOpinionatedReviews.nodes[-1].author = $a' --argjson a "$(jq -nc "$bad")"
    error "review author $bad"
    reset; add_thread false "https://x/t" teammate
    edit threads '.data.repository.pullRequest.reviewThreads.nodes[].opening.nodes[0].author = $a' --argjson a "$(jq -nc "$bad")"
    error "thread opener author $bad"
    reset; add_thread false "https://x/t" teammate; reply stranger NONE
    edit threads '.data.repository.pullRequest.reviewThreads.nodes[].comments.nodes[1].author = $a' --argjson a "$(jq -nc "$bad")"
    error "reply author $bad"
  done
}

test_association_allowlist() {
  reset; add_review CHANGES_REQUESTED "" mallory User
  error "empty authorAssociation on a review"
  reset; add_review CHANGES_REQUESTED SURPRISE mallory User
  error "unknown authorAssociation on a review"
  reset; add_thread false "https://x/t" teammate
  edit threads '.data.repository.pullRequest.reviewThreads.nodes[].opening.nodes[0].authorAssociation = ""'
  error "empty authorAssociation on a thread opener"
  reset; add_thread false "https://x/t" teammate; reply stranger SURPRISE
  error "unknown authorAssociation on a reply"
}

test_review_pages() {
  reset; add_review CHANGES_REQUESTED NONE mallory User
  jq -c '.data.repository.pullRequest.latestOpinionatedReviews |= (.pageInfo.hasNextPage = true | .pageInfo.endCursor = "c1")' "$FIXTURES/reviews.json" > "$FIXTURES/r.new"
  jq -c '.data.repository.pullRequest.latestOpinionatedReviews.nodes = [{state: "COMMENTED", authorAssociation: "NONE", author: {login: "other", __typename: "User"}}]' \
    "$BASE/reviews.json" >> "$FIXTURES/r.new"
  mv "$FIXTURES/r.new" "$FIXTURES/reviews.json"
  expect "two pages of untrusted reviews are ready" 0 '.ready and .codes == []' "${ARGS[@]}"
  edit reviews '(.data.repository.pullRequest.latestOpinionatedReviews | select(.pageInfo.hasNextPage | not)).nodes += [{state: "CHANGES_REQUESTED", authorAssociation: "OWNER", author: {login: "boss", __typename: "User"}}]'
  not_ready "a trusted change request on page 2 blocks" "changes requested by boss"
  edit reviews '(.data.repository.pullRequest.latestOpinionatedReviews.pageInfo | select(.endCursor == null)).hasNextPage = true'
  error "last review page claims another page"
  reset; edit reviews '.data.repository.pullRequest.latestOpinionatedReviews.pageInfo.hasNextPage = "no"'
  error "review hasNextPage not a boolean"
  reset; edit reviews 'del(.data.repository.pullRequest.latestOpinionatedReviews.pageInfo)'
  error "review pageInfo missing"
  reset; edit reviews '.data.repository.pullRequest.latestOpinionatedReviews.nodes[0] |= del(.state)'
  error "review without a state"
  reset; edit reviews '.data.repository.pullRequest.latestOpinionatedReviews.nodes[0].state = "BOGUS"'
  error "review with an unknown state"
  for state in PENDING COMMENTED APPROVED CHANGES_REQUESTED DISMISSED; do
    reset; edit reviews '.data.repository.pullRequest.latestOpinionatedReviews.nodes[0].state = $s' --arg s "$state"
    expect "review state $state is accepted" "$([ "$state" = CHANGES_REQUESTED ] && echo 1 || echo 0)" '.ready != null' "${ARGS[@]}"
  done
}

# The outer reviewThreads pages are checked like the review pages: a hidden last page could hold an objection.
test_thread_pages() {
  reset; edit threads '.data.repository.pullRequest.reviewThreads.pageInfo.hasNextPage = true'
  error "last thread page claims another page"
  reset; add_thread_page false "https://x/t" teammate
  edit threads '(.data.repository.pullRequest.reviewThreads | select(.nodes == [])).pageInfo.hasNextPage = "yes"'
  error "thread hasNextPage not a boolean on a middle page"
  reset; add_thread_page false "https://x/t" teammate
  edit threads '(.data.repository.pullRequest.reviewThreads | select(.nodes == [])) |= del(.pageInfo)'
  error "thread pageInfo missing on a middle page"
}

nit_fixture() {
  local path=${1:-app.txt} message=${2:-$'Use a clearer name.\nContinuation of the finding.'} body
  printf -v body '<!-- shipyard-finding:readable-name -->\n**[nit]** `%s:2` — %s' "$path" "$message"
  reset
  edit threads '.data.repository.pullRequest.reviewThreads.pageInfo = {hasNextPage: true, endCursor: "next"}'
  add_thread_page false "https://example.test/shipyard-nit" github-actions
  edit threads '(.data.repository.pullRequest.reviewThreads.nodes[]) |=
    (.path = $path | .opening.nodes[0] |= (.author.__typename = "Bot" | .body = $body))' \
    --arg path "$path" --arg body "$body"
}

reject_nit() {
  nit_fixture
  edit threads "(.data.repository.pullRequest.reviewThreads.nodes[].opening.nodes[0]) |= ($2)"
  not_ready "$1" "unresolved review thread https://example.test/shipyard-nit"
}

test_optional_shipyard_nits() {
  reject_nit "human cannot forge a nit using the Shipyard marker" '.author = {__typename: "User", login: "teammate"}'
  nit_fixture; edit threads '(.data.repository.pullRequest.reviewThreads.nodes[].opening.nodes[0].author) |= del(.__typename)'
  error "a nit author without __typename is malformed"
  reject_nit "another bot cannot forge a Shipyard nit" '.author.login = "another-bot"'
  nit_fixture; edit threads '(.data.repository.pullRequest.reviewThreads.nodes[].opening.nodes[0]) |= (.author = null)'
  expect "a deleted opening author is untrusted, not a nit" 0 '.ready and .codes == []' "${ARGS[@]}"
  reject_nit "malformed fingerprint" '.body |= sub("readable-name"; "INVALID_name")'
  reject_nit "fingerprint outside the publisher length limits" '.body |= sub("readable-name"; "ab")'
  reject_nit "marker must be on the first line" '.body |= "intro\n" + .'
  reject_nit "Shipyard blocking finding" '.body |= sub("nit"; "blocking")'
  reject_nit "unknown Shipyard severity" '.body |= sub("nit"; "warning")'
  reject_nit "marker and severity alone do not form a Shipyard finding" '.body |= split(" `")[0]'
  reject_nit "Shipyard nit with a nonpositive source line" '.body |= sub(":2`"; ":0`")'
  reject_nit "a source location in the message cannot repair an invalid header" \
    '.body |= sub(":2`.*"; ":0` — See `other.txt:2` — details")'
  reject_nit "the finding path must match the review thread path" '.body |= sub("app.txt"; "other.txt")'
  reject_nit "non-string opening body" '.body = false'

  nit_fixture
  expect "unanswered Shipyard nit on page 2 is optional" 0 '.ready and .codes == [] and .rebutted == []' "${ARGS[@]}"
  edit threads '(.data.repository.pullRequest.reviewThreads | select(.pageInfo.hasNextPage)).nodes += [$t]' \
    --argjson t "$(thread_node false "https://example.test/human" teammate)"
  expect "a Shipyard nit does not hide human feedback" 1 \
    '.reasons == ["unresolved review thread https://example.test/human"]' "${ARGS[@]}"

  nit_fixture
  reply teammate COLLABORATOR
  expect "a human reply in a Shipyard nit thread is unresolved" 1 \
    '.codes == [{code: "unresolved-thread", class: "rework"}] and .rebutted == []' "${ARGS[@]}"
  reply agent COLLABORATOR
  expect "a PR author reply to the human in a nit thread is rebutted" 0 \
    '.ready and .codes == [] and .rebutted == ["https://example.test/shipyard-nit"]' "${ARGS[@]}"

  nit_fixture 'app`[1].txt'
  expect "a publisher file name with a backtick is matched literally" 0 '.ready' "${ARGS[@]}"
  nit_fixture app.txt "$(jq -nr '"x" * 4001')"
  not_ready "a nit payload beyond the publisher limit is unresolved" "unresolved review thread https://example.test/shipyard-nit"
  nit_fixture app.txt "$(jq -nr --arg base "$OLD" --arg head "$HEAD" '
    "x" * 4000 + "\n\n<!-- shipyard-reviewed:\($base):\($head) -->\n\n✅ **Resolved by the latest completed Shipyard review.**"')"
  expect "the size limit excludes publisher metadata and the resolution notice" 0 '.ready' "${ARGS[@]}"

  nit_fixture
  edit threads '(.data.repository.pullRequest.reviewThreads.nodes[]) |=
    (.opening.nodes[0].body |= sub("nit"; "blocking"))'
  reply agent COLLABORATOR
  expect "a PR author reply to a blocker retains the existing rebuttal treatment" 0 \
    '.ready and .codes == [] and .rebutted == ["https://example.test/shipyard-nit"]' "${ARGS[@]}"

  nit_fixture; check_is "$REVIEWER" completed failure
  expect "a Shipyard nit still requires reviewer success" 1 '.codes == [{code: "check-failed", class: "rework"}]' "${ARGS[@]}"
  nit_fixture; edit "checks-$HEAD" '.check_runs |= map(select(.name != "ci / claude-review"))'
  expect "a Shipyard nit still requires a reviewer" 1 '.codes == [{code: "reviewer-missing", class: "unknown"}]' "${ARGS[@]}"
  cp "$BASE/checks-$HEAD.json" "$FIXTURES/checks-$OLD.json"
  expect "reviewer success on an old head is insufficient with a Shipyard nit" 1 \
    '.codes == [{code: "reviewer-missing", class: "unknown"}]' "${ARGS[@]}"
  nit_fixture; rm "$FIXTURES/statuses-$HEAD.json"
  expect "a Shipyard nit still requires evidence" 1 '.codes == [{code: "evidence-missing", class: "wait"}]' "${ARGS[@]}"
  nit_fixture; pr_set 'mergeStateStatus = "BLOCKED"'
  expect "a Shipyard nit still requires CLEAN" 1 '.codes == [{code: "merge-state-blocked", class: "wait"}]' "${ARGS[@]}"
  nit_fixture; edit files '. += [{filename: ".github/workflows/review.yml"}]'
  expect "a Shipyard nit still requires approval for a protected path" 3 '.eligible == false' "${ARGS[@]}"
}

test_size_warning() {
  reset; pr_set 'additions = 1000 | .data.repository.pullRequest.deletions = 0'
  expect "1000 changed lines does not warn" 0 '.ready and .warning == null' "${ARGS[@]}"
  reset; pr_set 'additions = 1200 | .data.repository.pullRequest.deletions = 301'
  expect "1501 changed lines warns but is still ready" 0 \
    '.ready and (.warning | test("1501")) and .size == {additions: 1200, deletions: 301}' "${ARGS[@]}"
}

test_gate_files() {
  local path
  gate_blocked() { # <name> <files fixture> <regex the reason must contain>
    reset; printf '%s\n' "$2" > "$FIXTURES/files.json"
    expect "$1" 3 ".ready == false and .eligible == false and (.reason | test(\"^gate files changed: .*$3\"))" "${ARGS[@]}"
  }
  gate_blocked "workflow file" '[{"filename":".github/workflows/pr.yml"}]' '\\.github/workflows/pr\\.yml'
  gate_blocked "composite action" '[{"filename":".github/actions/x/action.yml"}]' 'actions/x/action\\.yml'
  gate_blocked "rename from workflows" \
    '[{"filename":"ci/pr.yml","previous_filename":".github/workflows/pr.yml"}]' 'workflows/pr\\.yml'
  gate_blocked "rename into workflows" \
    '[{"filename":".github/workflows/pr.yml","previous_filename":"ci/pr.yml"}]' 'workflows/pr\\.yml'
  gate_blocked "mixed-case workflow path" '[{"filename":".GitHub/Workflows/PR.yml"}]' 'Workflows/PR\\.yml'
  gate_blocked "gate file on page 2" '[{"filename":"a.md"}]
[{"filename":".github/workflows/pr.yml"}]' 'workflows/pr\\.yml'
  for path in CODEOWNERS .github/CODEOWNERS docs/CODEOWNERS; do
    gate_blocked "$path" "[{\"filename\":\"$path\"}]" "$path"
  done
  for path in docs/.github-notes.md src/github/workflows.py src/.github/workflows/x.yml docs/CODEOWNERS.md; do
    reset; printf '[{"filename":"%s"}]\n' "$path" > "$FIXTURES/files.json"
    expect "$path is not a gate file" 0 '.ready' "${ARGS[@]}"
  done
  reset; echo '[{"filename":".github/workflows/pr.yml"}]' > "$FIXTURES/files.json"
  expect "gate files stop --reviewer none too" 3 '.eligible == false and (.reason | test("gate files"))' "$REF" --reviewer none
  reset; jq -nc '[range(3000) | {filename: "f\(.)"}]' > "$FIXTURES/files.json"
  error "3000 files may be truncated"
  reset; jq -nc '[range(2999) | {filename: "f\(.)"}]' > "$FIXTURES/files.json"
  expect "2999 files is complete" 0 '.ready' "${ARGS[@]}"
  reset; echo '{"message":"Server Error"}' > "$FIXTURES/files.json"; error "files response not an array"
}

test_owner_approved_gate_change() {
  local token="$REF@$HEAD" invalid
  reset
  for invalid in "$REF" "$REF@${HEAD:0:39}" "$REF@${HEAD}0" "$REF@gggggggggggggggggggggggggggggggggggggggg" \
    "widgets#7@$HEAD" "$REF@$HEAD " "acme/widgets#x@$HEAD"; do
    expect "malformed approval token $invalid" 2 '.ready == false and has("error")' \
      "${ARGS[@]}" --owner-approved-gate-change "$invalid"
  done
  expect "missing approval token" 2 'has("error")' "${ARGS[@]}" --owner-approved-gate-change
  expect "empty approval token" 2 'has("error")' "${ARGS[@]}" --owner-approved-gate-change ""
  expect "duplicate approval option" 2 'has("error")' "${ARGS[@]}" \
    --owner-approved-gate-change "$token" --owner-approved-gate-change "$token"
  for invalid in "other/widgets#7@$HEAD" "acme/other#7@$HEAD" "acme/widgets#8@$HEAD" "$REF@$OLD"; do
    reset
    expect "mismatched approval token $invalid without gate files" 3 \
      '.ready == false and .eligible == false and (.reason | test("does not match"))' \
      "${ARGS[@]}" --owner-approved-gate-change "$invalid"
    echo '[{"filename":".github/workflows/pr.yml"}]' > "$FIXTURES/files.json"
    expect "mismatched approval token $invalid with gate files" 3 \
      '.ready == false and .eligible == false and (.reason | test("does not match"))' \
      "${ARGS[@]}" --owner-approved-gate-change "$invalid"
  done
  reset
  expect "matching token without gate files" 0 '.ready' "${ARGS[@]}" --owner-approved-gate-change "$token"

  # Reuse the readiness regressions with a protected file and the matching token: approval
  # admits evaluation, so none of those conditions may be short-circuited.
  local original_files
  original_files=$(cat "$BASE/files.json")
  echo '[{"filename":".github/workflows/pr.yml"}]' > "$BASE/files.json"
  ARGS+=(--owner-approved-gate-change "$token")
  test_ready
  test_pull_request_state
  test_checks
  test_check_run_pagination
  test_evidence
  test_threads
  test_errors
  reset; edit comment-55 '.body = "verdict: verified @ old-head"'
  not_ready "matching token with a stale verifier verdict" "no verdict line for the head"
  reset; edit comment-55 '.created_at = "2025-12-31T23:59:59Z"'
  not_ready "matching token with a verifier comment older than the head" "not newer than the head commit"
  reset
  expect "matching token cannot make reviewer none eligible" 3 \
    '.ready == false and .eligible == false and .reasons == []' \
    "$REF" --reviewer none --owner-approved-gate-change "$token"
  ARGS=("$REF" --reviewer "$REVIEWER")
  printf '%s\n' "$original_files" > "$BASE/files.json"
}

test_reviewer_none() {
  reset
  expect "--reviewer none with all else holding exits 3" 3 \
    '.ready == false and .eligible == false and .reasons == []' "$REF" --reviewer none
  reset; check_is "ci / claude-review" completed failure
  expect "--reviewer none still fails on a red check-run" 1 '.eligible == false and (.reasons | length) == 1' \
    "$REF" --reviewer none
  reset; pr_set 'isDraft = true'
  expect "--reviewer none and draft exits 1" 1 '.reasons | any(test("draft"))' "$REF" --reviewer none
  reset; rm "$FIXTURES/statuses-$HEAD.json"
  expect "--reviewer none without evidence exits 1" 1 '.reasons | any(test("evidence"))' "$REF" --reviewer none
  reset; pr_set 'mergeStateStatus = "BLOCKED"'
  expect "--reviewer none and blocked exits 1" 1 '.reasons | any(test("BLOCKED"))' "$REF" --reviewer none
}

test_errors() {
  local name
  reset
  expect "no arguments" 2 '.error | test("usage")'
  expect "missing --reviewer" 2 '.error | test("usage")' "$REF"
  expect "--reviewer without a value" 2 '.error | test("usage")' "$REF" --reviewer
  expect "empty --reviewer value" 2 '.error | test("usage")' "$REF" --reviewer ""
  expect "missing PR ref" 2 '.error | test("usage")' --reviewer none
  expect "unknown flag" 2 '.error | test("usage")' "$REF" --reviewer none --human-paths x
  expect "two PR refs" 2 '.error | test("usage")' "$REF" "$REF" --reviewer none
  for name in "acme/widgets" "acme/widgets#" "acme/widgets#x" "widgets#7" "acme/widgets/extra#7" "https://github.com/acme/widgets/pull/7"; do
    expect "bad PR ref $name" 2 '.error | test("usage")' "$name" --reviewer none
  done

  for name in pr files reviews threads checks statuses; do
    FAKE_GH_FAIL=$name error "gh exits non-zero for $name"
    FAKE_GH_GARBAGE=$name error "malformed JSON from gh for $name"
  done

  reset; edit pr 'del(.data.repository.pullRequest.isDraft)'; error "isDraft missing"
  reset; pr_set 'commits.nodes = []'; error "head commit date missing"
  reset; pr_set 'mergeStateStatus = null'; error "mergeStateStatus null"
  reset; pr_set 'headRefOid = "main"'; error "head sha is not a sha"
  reset; edit pr 'del(.data.repository.pullRequest.author)'; error "author missing"
  reset; pr_set 'additions = "many"'; error "additions not a number"
  reset; edit pr '.data.repository.pullRequest = null'; error "pull request not found"
  reset; edit pr '.errors = [{type: "NOT_FOUND"}] | .data.repository = null'; error "repository not found"
  reset; edit threads '.data.repository.pullRequest.reviewThreads.nodes = null'; error "threads nodes null"
  reset; edit threads '.data.repository.pullRequest = null'; error "threads pull request null"
  reset; edit "checks-$HEAD" '.check_runs = null'; error "check_runs null"
  reset; edit "statuses-$HEAD" '{message: "Server Error"}'; error "statuses not an array"
  reset; : > "$FIXTURES/statuses-$HEAD.json"; error "no statuses pages"
}

# codes <name> <code> <class>: the only reason in the output has this code and class.
codes() {
  expect "$1" 1 ".reasons | length == 1" "${ARGS[@]}"
  expect "$1 code" 1 ".codes == [{code: \"$2\", class: \"$3\"}]" "${ARGS[@]}"
}

test_codes() {
  reset; expect "ready has empty codes" 0 '.codes == []' "${ARGS[@]}"
  reset; pr_set 'state = "CLOSED"'; codes "closed PR" pr-closed closed
  reset; pr_set 'state = "MERGED"'; codes "merged PR" pr-merged closed
  reset; pr_set 'isDraft = true'; pr_set 'mergeStateStatus = "CLEAN"'; codes "draft" pr-draft rework
  local row
  for row in UNKNOWN:wait BLOCKED:wait UNSTABLE:wait DIRTY:rework BEHIND:rework DRAFT:rework \
    HAS_HOOKS:unknown SOMETHING_NEW:unknown; do
    reset; pr_set "mergeStateStatus = \"${row%%:*}\""
    codes "mergeStateStatus ${row%%:*}" "merge-state-$(tr 'A-Z' 'a-z' <<<"${row%%:*}")" "${row##*:}"
  done
  reset; add_review CHANGES_REQUESTED COLLABORATOR teammate User
  codes "changes requested" changes-requested rework
  for row in queued:wait in_progress:wait waiting:wait requested:wait pending:wait weird:unknown; do
    reset; check_is "ci / test" "${row%%:*}" ""; codes "check status ${row%%:*}" check-pending "${row##*:}"
  done
  for row in failure:rework cancelled:rework timed_out:rework action_required:rework startup_failure:rework \
    stale:rework weird:unknown; do
    reset; check_is "ci / test" completed "${row%%:*}"; codes "check conclusion ${row%%:*}" check-failed "${row##*:}"
  done
  reset; check_is "ci / claude-review" completed neutral; codes "reviewer neutral" check-failed unknown
  reset; edit "checks-$HEAD" '.check_runs |= map(select(.name != "ci / claude-review"))'
  codes "reviewer missing" reviewer-missing unknown
  reset; echo '[]' > "$FIXTURES/statuses-$HEAD.json"
  codes "evidence missing" evidence-missing wait
  for row in pending:wait failure:rework error:rework weird:unknown; do
    reset; evidence_is "${row%%:*}"; codes "evidence ${row%%:*}" "evidence-${row%%:*}" "${row##*:}"
  done
  reset; add_thread false "https://x/1" teammate
  codes "unresolved thread" unresolved-thread rework
  reset; pr_set 'state = "CLOSED"'; pr_set 'isDraft = true'
  expect "codes keep reasons order" 1 \
    '.codes | map(.code) == ["pr-closed", "pr-draft"]' "${ARGS[@]}"
  reset; pr_set 'mergeStateStatus = null'
  expect "malformed response has no codes" 2 '.ready == false and (.error | length > 0) and (has("codes") | not)' "${ARGS[@]}"
}

test_ready
test_codes
test_pull_request_state
test_checks
test_check_run_selection
test_check_run_pagination
test_evidence
test_verdict
test_threads
test_trusted_feedback
test_optional_shipyard_nits
test_untrusted_replies
test_trusted_in_outsider_thread
test_long_threads
test_counted_urls
test_actor_identity
test_association_allowlist
test_review_pages
test_thread_pages
test_size_warning
test_gate_files
test_reviewer_none
test_owner_approved_gate_change
test_errors
echo "ALL PR-READY TESTS PASSED"
