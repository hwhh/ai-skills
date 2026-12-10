#!/usr/bin/env bash
# The pr skill: its anchored rules as grep/structure assertions, and the blocks in
# skills/pr/references/gh.md run exactly as written against a mocked gh and pr-ready.
# Only synthetic terms appear here: the real denylist lives outside the repo.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SKILL="$ROOT/skills/pr/SKILL.md"
GH_MD="$ROOT/skills/pr/references/gh.md"
WORK="$(mktemp -d)"
CASES=0
trap 'find "$WORK" -depth -delete' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; CASES=$((CASES + 1)); }

flat() { tr '\n' ' ' < "$1" | tr -s ' '; }
has() { grep -qF -- "$1" <<<"$2"; } # has NEEDLE TEXT; a here-string, so grep -q exiting early cannot SIGPIPE a writer
need() { has "$2" "$3" || fail "$1: missing '$2'"; pass "$1"; }
block() { # block NAME: the body of the ```bash NAME fence in gh.md
  local body
  body="$(awk -v n="$1" '$0 == "```bash " n { on = 1; next } on && $0 == "```" { exit } on' "$GH_MD")"
  [ -n "$body" ] || fail "gh.md has no '$1' block"
  printf '%s\n' "$body"
}

# ---- anchors -------------------------------------------------------------------------------

lines=$(($(wc -l < "$SKILL")))
[ "$lines" -le 180 ] || fail "skills/pr/SKILL.md is $lines lines > 180"
[ ! -e "$ROOT/skills/open-pr" ] && [ ! -e "$ROOT/skills/review-loop" ] || fail "open-pr or review-loop still exists"
pass "pr is $lines lines (cap 180) and open-pr / review-loop are gone"

stale="$(grep -rnIE --exclude-dir=.git --exclude-dir=.worktrees --exclude-dir=tests 'open-pr|review-loop' "$ROOT" || true)"
[ -z "$stale" ] || fail "references to a retired skill: $stale"
pass "no reference to open-pr or review-loop remains"

S="$(flat "$SKILL")"
need "merge only at pr-ready exit 0" "Merge** only when \`pr-ready\` exits 0" "$S"
need "the verifier sign-off is the evidence/verified status" "verifier's \`evidence/verified\` commit status on the head" "$S"
need "merge command pins the head" "gh pr merge --squash --match-head-commit <sha>" "$S"
need "--auto is armed only after exit 0" "\`--auto\` armed after exit 0" "$S"

for file in "$SKILL" "$GH_MD"; do
  while IFS= read -r line; do
    grep -qiE 'never|do not' <<<"$line" || fail "${file#"$ROOT"/}: a line names a forbidden merge path without a prohibition: $line"
  done < <(grep -nE -- '--admin|api …/merge|api [^ ]*/merge|push to main' "$file" || true)
done
need "--admin is named only as forbidden" "Never \`--admin\`" "$S"
[ "$(grep -c 'gh pr merge' "$GH_MD")" -eq 1 ] || fail "gh.md merges in more than the merge block"
pass "forbidden merge paths appear only in prohibitions; gh pr merge appears once, in the merge block"

need "overall negative verdict needs bounded resolution" 'An overall `fix` or `replan` remains unresolved until a later critic returns `pass`' "$S"
need "findings are verified, then fixed or rebutted" "Verify each one, then fix it or rebut it with a reproduction." "$S"
need "every comment gets a reply" "Reply to every comment." "$S"
need "rebutted threads stay open and are listed" "Rebutted threads stay open and are listed." "$S"
need "exit 3 is terminal" "Exit 3** means only \"not eligible\": no reviewer check" "$S"
need "exit 3 asks nobody to merge" "terminal: no merge, and nobody is asked to merge" "$S"
need "--reviewer comes from the Reviewer check line" "\`Reviewer check:\` line in AGENTS.md" "$S"
need "evidence is a comment plus a status" "one comment plus the \`evidence/verified\` status" "$S"
need "the body is never edited after open" "title and body are never edited after open" "$S"
need "name-guard covers the body and every comment" "every comment and reply passes it before posting" "$S"
need "headless is one pass bounded by the wall clock" "One pass, bounded by the wall clock" "$S"
need "stacked PRs are not used and GitHub retargets" "it retargets any open PR based on it" "$S"
has "closed, not retargeted" "$S" && fail "the stacked-PR claim that GitHub closes the child is back"
grep -rqE 'gh pr edit' "$ROOT/skills/pr" && fail "pr edits a PR after open"
pass "no gh pr edit anywhere in the skill"

# Review the handoff sections as a unit. Merely naming CI or evidence elsewhere in
# the skill cannot satisfy the current-head join.
check_handoff() {
  local skill="$1" open checks findings
  open="$(sed -n '/^## 1\./,/^## 2\./p' "$skill" | tr '\n' ' ' | tr -s ' ')"
  checks="$(sed -n '/^## 2\./,/^## 3\./p' "$skill" | tr '\n' ' ' | tr -s ' ')"
  findings="$(sed -n '/^## 4\./,/^## 5\./p' "$skill" | tr '\n' ' ' | tr -s ' ')"
  has "after focused author checks pass at that head" "$open" || { echo "open before full CI"; return 1; }
  has "independent static review and required runtime verification while CI runs" "$checks" || { echo "overlap"; return 1; }
  has "CI owns the full project gate" "$checks" &&
    grep -qE 'local gate only when .*debug question' <<<"$checks" || { echo "gate ownership"; return 1; }
  grep -qE 'Join all required results before publication: successful CI.*passing non-writer review.*bad-input proof.*clean worktrees.*no outstanding blocking finding.*pinned head' <<<"$checks" &&
    has "Failed, unrun or stale checks block publication" "$checks" &&
    has "A non-writer verifier posts the evidence" "$checks" || { echo "publication join"; return 1; }
  grep -qE 'review of the delta.*Re-verify affected rows.*unchanged since <sha>' <<<"$checks" || { echo "delta evidence"; return 1; }
  grep -qE 'Verify the findings before grouping confirmed in-scope defects into a single repair batch' <<<"$findings" || { echo "repair batch"; return 1; }
}

out="$(check_handoff "$SKILL")" || fail "PR handoff: $out"
pass "CI overlaps with independent checks, then the same-head join gates publication and batched repairs reuse unaffected evidence"

for fault in stale dirty writer; do
  case "$fault" in
    stale) mutation='s/Failed, unrun or stale/Failed or unrun/' ;;
    dirty) mutation='s/clean worktrees/worktrees/' ;;
    writer) mutation='s/A non-writer verifier posts/The implementer posts/' ;;
  esac
  sed "$mutation" "$SKILL" > "$WORK/handoff.md"
  out="$(check_handoff "$WORK/handoff.md")" && fail "$fault publication control accepted"
  [ "$out" = "publication join" ] || fail "$fault publication control: $out"
done
pass "the publication contract rejects stale results, dirty worktrees and writer sign-off"

for name in create comment; do
  has 'scripts/name-guard' "$(block "$name")" || fail "the $name block does not run name-guard"
done
has 'pr-thread reply' "$(block reply)" || fail "the reply block does not use pr-thread"
for tool in pr-thread pr-evidence; do
  has 'scripts/name-guard' "$(cat "$ROOT/scripts/$tool")" || fail "$tool does not run name-guard"
done
pass "everything that posts text runs name-guard first (reply via pr-thread, sign-off via pr-evidence)"

# ---- mocks ---------------------------------------------------------------------------------

BIN="$WORK/bin"
FIX="$WORK/fix"
LOG="$WORK/calls.log"
REPO_DIR="$WORK/repo"
PLAIN_DIR="$WORK/plain"
mkdir -p "$BIN" "$FIX" "$REPO_DIR/scripts" "$PLAIN_DIR"
ln -s "$ROOT/scripts/name-guard" "$REPO_DIR/scripts/name-guard"
: > "$LOG"

# Stands in for gh. Posting calls are logged. A GraphQL listing is served page by page by cursor,
# the way gh --paginate drives it: only a query carrying $endCursor, after:$endCursor and
# pageInfo is paged, a second page appears only with --paginate, and a repeated cursor is a loop.
# FAKE_GH_MISSING=1 makes every read fail as GitHub does for a PR that does not exist;
# FAKE_GH_NULLPR=1 makes GraphQL answer a null pullRequest with exit 0.
cat > "$BIN/gh" <<'EOF'
#!/usr/bin/env bash
paginate=0 query="" jqx="" input=""
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
  case "${args[i]}" in
    --paginate) paginate=1 ;;
    --jq) jqx=${args[i + 1]} ;;
    --input) input=${args[i + 1]} ;;
    -f | -F) case "${args[i + 1]}" in query=*) query=${args[i + 1]#query=} ;; esac ;;
  esac
done
log() { printf '%s\n' "$*" >> "$FAKE_LOG"; }
missing() { echo "gh: Could not resolve to a PullRequest" >&2; exit 1; }
case "$*" in
  "pr create "*) log "$*"; echo https://example.test/pull/1; exit 0 ;;
  "pr comment "*) log "$*"; cat "${@: -1}" > "$FAKE_LOG.body"; echo https://example.test/pull/1#c1; exit 0 ;;
  "pr merge "*) log "$*"; exit 0 ;;
  "api user "*) jq -rc "$jqx" <<<'{"login":"agent","id":42}'; exit 0 ;;
  "api repos/"*"/git/blobs "*)
    [ -z "${FAKE_GH_REJECT:-}" ] || { echo "HTTP 422: synthetic rejection" >&2; exit 1; }
    log "$*"; cp "$input" "$FAKE_LOG.blob"; echo 3333333333333333333333333333333333333333; exit 0 ;;
  "api repos/"*"/git/trees "*) log "$*"; cp "$input" "$FAKE_LOG.tree"; echo 4444444444444444444444444444444444444444; exit 0 ;;
  "api repos/"*"/git/commits "*) log "$*"; cp "$input" "$FAKE_LOG.commit"; echo 2222222222222222222222222222222222222222; exit 0 ;;
esac
if [ "$1" = api ] && [ "${2:-}" = graphql ]; then
  [ -z "${FAKE_GH_MISSING:-}" ] || missing
  [ -z "${FAKE_GH_NULLPR:-}" ] || { echo '{"data":{"repository":{"pullRequest":null}}}'; exit 0; }
  case "$query" in *mutation*) log "$*"; exit 0 ;; esac
  cursor=first
  while :; do
    file=$FAKE_FIX/threads-$cursor.json
    [ -f "$file" ] || { echo "no page for cursor $cursor" >&2; exit 99; }
    log "page $cursor"
    jq -c "$jqx" "$file"
    [ "$paginate" = 1 ] || exit 0
    case "$query" in
      *'$endCursor:String'*'after:$endCursor'*'pageInfo{hasNextPage endCursor}'*) ;;
      *) echo "gh: query cannot be paged: needs \$endCursor, after:\$endCursor, pageInfo" >&2; exit 99 ;;
    esac
    next=$(jq -r '.data.repository.pullRequest.reviewThreads.pageInfo | if .hasNextPage then .endCursor else empty end' "$file")
    [ -n "$next" ] || exit 0
    [ "$next" != "$cursor" ] || { echo "same cursor twice: gh would loop forever" >&2; exit 99; }
    cursor=$next
  done
fi
case "$*" in
  *"/reviews"*) [ -z "${FAKE_GH_MISSING:-}" ] || missing; cat "$FAKE_FIX/reviews.json"; exit 0 ;;
  *"/issues/"*"/comments"*) [ -z "${FAKE_GH_MISSING:-}" ] || missing; cat "$FAKE_FIX/comments.json"; exit 0 ;;
  api*) log "$*"; exit 0 ;;
esac
echo "unexpected gh call: $*" >&2
exit 99
EOF
cat > "$BIN/pr-ready" <<'EOF'
#!/usr/bin/env bash
printf 'pr-ready %s\n' "$*" >> "$FAKE_LOG"
default='{}'
printf '%s\n' "${FAKE_PRREADY_JSON:-$default}"
exit "${FAKE_PRREADY_CODE:-0}"
EOF
# FAKE_WAIT=hang never returns and leaves a background sleep, which ignores INT in a non-interactive
# shell, so only the group KILL stops it. FAKE_WAIT_CODE is the exit status otherwise.
cat > "$BIN/agent-wait" <<'EOF'
#!/usr/bin/env bash
printf 'agent-wait %s\n' "$*" >> "$FAKE_LOG"
if [ "${FAKE_WAIT:-}" = hang ]; then
  echo $$ > "$FAKE_PIDS/wait.pid"
  sleep 30 &
  echo $! > "$FAKE_PIDS/child.pid"
  wait
fi
exit "${FAKE_WAIT_CODE:-0}"
EOF
chmod +x "$BIN"/*

printf 'plumbus\n' > "$WORK/denylist"
SHA=1111111111111111111111111111111111111111

out="" code=0
# run NAME DIR [VAR=value...]: runs the gh.md block as written, with the mocks first on PATH
run() {
  local name="$1" dir="$2"
  shift 2
  block "$name" > "$WORK/$name.sh"
  : > "$LOG"
  code=0
  out="$(cd "$dir" && env -u CI PATH="$BIN:$PATH" FAKE_LOG="$LOG" FAKE_FIX="$FIX" \
    AI_SKILLS_DENYLIST="$WORK/denylist" REPO=acme/widgets OWNER=acme NAME=widgets N=7 "$@" \
    bash "$WORK/$name.sh" 2>&1)" || code=$?
}
logged() { grep -qF -- "$1" "$LOG"; }
expect_code() { [ "$code" -eq "$1" ] || fail "$2: exit $code, want $1: $out"; }
expect_nonzero() { [ "$code" -ne 0 ] || fail "$1: exit 0, wanted a failure: $out"; }
no_denylisted() { has plumbus "$out" && fail "$1: printed the denylisted term: $out" || true; }

# ---- name-guard before anything is posted ----------------------------------------------------

printf 'Clean title\n' > "$WORK/clean.md"
printf 'A body that mentions the plumbus.\n' > "$WORK/dirty.md"

run create "$REPO_DIR" TITLE="Add a thing" BODY_FILE="$WORK/clean.md"
expect_code 0 "create with a clean body"
logged "pr create --title Add a thing --body-file $WORK/clean.md" || fail "a clean body did not reach gh pr create: $(cat "$LOG")"
pass "a clean title and body are created"

run create "$REPO_DIR" TITLE="Add a thing" BODY_FILE="$WORK/dirty.md"
expect_nonzero "a denylisted word in the body"
[ ! -s "$LOG" ] || fail "gh ran after a denylist hit: $(cat "$LOG")"
no_denylisted "create"
has "denylisted term #1" "$out" || fail "the hit was not reported: $out"
pass "a denylisted word in the body is blocked before gh pr create"

run create "$REPO_DIR" TITLE="About the PLUMBUS" BODY_FILE="$WORK/clean.md"
expect_nonzero "a denylisted word in the title"
[ ! -s "$LOG" ] || fail "gh ran after a title hit: $(cat "$LOG")"
pass "a denylisted word in the title is blocked (case-insensitively)"

run create "$REPO_DIR" CI=true AI_SKILLS_DENYLIST=/nonexistent TITLE="Add a thing" BODY_FILE="$WORK/clean.md"
expect_nonzero "name-guard erroring under CI"
[ ! -s "$LOG" ] || fail "gh ran although name-guard errored: $(cat "$LOG")"
pass "a name-guard error blocks the post (fails closed)"

run create "$PLAIN_DIR" TITLE="Add a thing" BODY_FILE="$WORK/dirty.md"
expect_code 0 "a repo that ships no name-guard"
logged "pr create" || fail "a repo without name-guard could not create"
pass "a repo that ships no scripts/name-guard is not blocked"

run comment "$REPO_DIR" FILE="$WORK/dirty.md"
expect_nonzero "a denylisted word in a comment"
[ ! -s "$LOG" ] || fail "a comment was posted after a hit: $(cat "$LOG")"
run comment "$REPO_DIR" FILE="$WORK/clean.md"
expect_code 0 "a clean comment"
logged "pr comment 7 --repo acme/widgets --body-file $WORK/clean.md" || fail "comment not posted: $(cat "$LOG")"
pass "comments are scanned before they are posted"

# sign ARGS...: scripts/pr-evidence as an agent runs it, from a repo that ships name-guard
sign() {
  : > "$LOG"
  code=0
  out="$(cd "$REPO_DIR" && env -u CI PATH="$BIN:$PATH" FAKE_LOG="$LOG" AI_SKILLS_DENYLIST="$WORK/denylist" \
    "$ROOT/scripts/pr-evidence" "$@" 2>&1)" || code=$?
}
COMMIT=2222222222222222222222222222222222222222
STATUS="api repos/acme/widgets/statuses/$SHA -f state=success -f context=evidence/verified -f target_url=https://example.test/pull/1#c1"

sign "acme/widgets#7" "$SHA" "$WORK/dirty.md"
expect_nonzero "a denylisted word in the evidence"
[ ! -s "$LOG" ] || fail "evidence reached gh after a hit: $(cat "$LOG")"
sign "acme/widgets#7" "$SHA" "$WORK/clean.md"
expect_code 0 "clean evidence"
logged "$STATUS" || fail "the evidence/verified status was not set on the verified sha: $(cat "$LOG")"
[ "$(grep -n 'pr comment' "$LOG" | cut -d: -f1)" -lt "$(grep -n 'statuses' "$LOG" | cut -d: -f1)" ] || fail "status posted before the comment"
[ "$(tail -n 1 "$LOG.body")" = "verdict: verified @ $SHA" ] || fail "the evidence comment lacks the verdict line: $(cat "$LOG.body")"
if logged "git/"; then fail "evidence without images wrote to the repository: $(cat "$LOG")"; fi
pass "evidence is a comment ending in the verdict line, then the evidence/verified status on the verified sha"

# 1.3 MB: as one argument its base64 would exceed ARG_MAX (1 MiB on macOS).
{ printf '\x89PNG\r\n\x1a\n'; head -c 1300000 /dev/urandom; } > "$WORK/after-login.png"
sign "acme/widgets#7" "$SHA" "$WORK/clean.md" "$WORK/after-login.png"
expect_code 0 "evidence with a screenshot"
jq -r .content "$LOG.blob" | base64 --decode | cmp -s - "$WORK/after-login.png" || fail "the upload did not carry the exact image bytes"
jq -e '.tree == [{path: "after-login.png", mode: "100644", type: "blob", sha: "3333333333333333333333333333333333333333"}]' \
  "$LOG.tree" >/dev/null || fail "the image is not the tree: $(cat "$LOG.tree")"
jq -e '.parents == [] and .author.email == "42+agent@users.noreply.github.com" and .committer == .author' \
  "$LOG.commit" >/dev/null || fail "the evidence commit is not a root commit by the noreply identity: $(cat "$LOG.commit")"
logged "api repos/acme/widgets/git/refs -f ref=refs/evidence/pr-7/$COMMIT -f sha=$COMMIT" || fail "no evidence ref in the PR's repository: $(cat "$LOG")"
has "![after-login.png](https://github.com/acme/widgets/blob/$COMMIT/after-login.png?raw=true)" "$(cat "$LOG.body")" \
  || fail "the comment does not embed the image by commit sha: $(cat "$LOG.body")"
[ "$(tail -n 1 "$LOG.body")" = "verdict: verified @ $SHA" ] || fail "images displaced the verdict line: $(tail -n 3 "$LOG.body")"
logged "$STATUS" || fail "no status after a comment with images"
pass "images go to refs/evidence/pr-N in the PR's own repository and are embedded by commit sha"

printf 'not an image\n' > "$WORK/notes.png"
cp "$WORK/after-login.png" "$WORK/has space.png"
for bad in "$WORK/absent.png" "$WORK/notes.png" "$WORK/has space.png"; do
  sign "acme/widgets#7" "$SHA" "$WORK/clean.md" "$WORK/after-login.png" "$bad"
  expect_nonzero "evidence with ${bad##*/}"
  [ ! -s "$LOG" ] || fail "${bad##*/} reached gh: $(cat "$LOG")"
done
sign "acme/widgets#7" "${SHA:0:7}" "$WORK/clean.md"
expect_code 2 "a short sha"
[ ! -s "$LOG" ] || fail "a short sha reached gh: $(cat "$LOG")"
pass "a missing file, a non-image, an unsafe name or a short sha is refused before anything reaches GitHub"

FAKE_GH_REJECT=1 sign "acme/widgets#7" "$SHA" "$WORK/clean.md" "$WORK/after-login.png"
expect_nonzero "a rejected upload"
has "HTTP 422: synthetic rejection" "$out" || fail "the upload error was hidden: $out"
if logged "pr comment" || logged "statuses"; then fail "a sign-off was posted after a failed upload: $(cat "$LOG")"; fi
pass "a rejected upload is reported and nothing is signed off"

printf 'Fixed in abc1234; the test failed before and passes now.\n' > "$WORK/reply.md"
ln -sf "$ROOT/scripts/pr-thread" "$BIN/pr-thread"
run reply "$REPO_DIR" THREAD=PRRT_kwDOabc-1_x FILE="$WORK/dirty.md" RESOLVE=1
expect_nonzero "a denylisted word in a reply"
[ ! -s "$LOG" ] || fail "a reply was posted (or a thread resolved) after a hit: $(cat "$LOG")"
run reply "$REPO_DIR" THREAD=PRRT_kwDOabc-1_x FILE="$WORK/reply.md"
expect_code 0 "a rebuttal"
[ "$(grep -c addPullRequestReviewThreadReply "$LOG")" -eq 1 ] || fail "want exactly one reply: $(cat "$LOG")"
logged "-f id=PRRT_kwDOabc-1_x" || fail "reply lacks the thread id: $(cat "$LOG")"
logged "-f b=$(cat "$WORK/reply.md")" || fail "reply lacks the body: $(cat "$LOG")"
logged resolveReviewThread && fail "a thread was resolved without RESOLVE"
run reply "$REPO_DIR" THREAD=PRRT_kwDOabc-1_x FILE="$WORK/reply.md" RESOLVE=1
expect_code 0 "a fix"
[ "$(grep -c addPullRequestReviewThreadReply "$LOG")" -eq 1 ] || fail "a fix: want exactly one reply: $(cat "$LOG")"
[ "$(grep -c resolveReviewThread "$LOG")" -eq 1 ] || fail "a fix: want exactly one resolve: $(cat "$LOG")"
logged "resolveReviewThread" && grep resolveReviewThread "$LOG" | grep -qF -- "-f id=PRRT_kwDOabc-1_x" || fail "resolve is for another thread: $(cat "$LOG")"
pass "a reply is scanned; only a fixed thread (RESOLVE set) is resolved"

: > "$WORK/empty.md"
bad_thread() { # bad_thread DESC ARGS...: pr-thread exits 2 and makes no gh call
  local desc="$1"
  shift
  : > "$LOG"
  code=0
  out="$(cd "$REPO_DIR" && env PATH="$BIN:$PATH" FAKE_LOG="$LOG" pr-thread "$@" 2>&1)" || code=$?
  expect_code 2 "pr-thread $desc"
  [ ! -s "$LOG" ] || fail "pr-thread $desc still called gh: $(cat "$LOG")"
}
bad_thread "no args"
bad_thread "an unknown subcommand" delete PRRT_abc
bad_thread "an empty body" reply PRRT_abc "$WORK/empty.md"
bad_thread "a missing body file" reply PRRT_abc "$WORK/nope.md"
bad_thread "a directory as the body" reply PRRT_abc "$WORK"
printf ' \n\n\t\n' > "$WORK/blank.md"
bad_thread "a whitespace-only body" reply PRRT_abc "$WORK/blank.md"
bad_thread "a comment id" reply 101 "$WORK/reply.md"
bad_thread "an extra argument" reply PRRT_abc "$WORK/reply.md" extra
bad_thread "a resolve with an extra argument" resolve PRRT_abc extra
bad_thread "a resolve of a comment id" resolve 101
pass "pr-thread rejects bad input with exit 2 and no gh call"

# ---- thread listing follows the cursor past page 1 -------------------------------------------

page() { # page CURSOR NEXT-CURSOR-or-empty NODES-JSON
  jq -nc --arg next "$2" --argjson nodes "$3" '{data: {repository: {pullRequest: {reviewThreads: {
    pageInfo: {hasNextPage: ($next != ""), endCursor: (if $next == "" then null else $next end)}, nodes: $nodes}}}}}' > "$FIX/threads-$1.json"
}
thread() { # thread ID RESOLVED COMMENT-ID
  jq -nc --arg id "$1" --argjson r "$2" --argjson c "$3" '{id: $id, isResolved: $r, path: "f.sh", line: 3,
    opening: {nodes: [{databaseId: $c, body: ("finding " + $id)}]},
    latest: {totalCount: 1, nodes: [{author: {login: "reviewer[bot]"}, body: ("finding " + $id)}]}}'
}
page first c1 "[$(thread T1 true 100), $(thread T2 false 101)]"
page c1 c2 "[$(thread T3 false 201)]"
page c2 "" "[$(thread T4 false 301)]"

run threads "$REPO_DIR"
expect_code 0 "threads"
for id in T2 T3 T4; do has "\"thread\":\"$id\"" "$out" || fail "threads: $id (past page 1) not listed: $out"; done
has '"thread":"T1"' "$out" && fail "threads: a resolved thread was listed"
has '"body":"finding T3"' "$out" || fail "threads: the body of a page-2 thread is missing: $out"
[ "$(grep -c '^page ' "$LOG")" -eq 3 ] || fail "threads: expected 3 pages fetched: $(cat "$LOG")"
pass "the thread snippet follows endCursor past page 1 (3 pages, resolved threads dropped)"

sed 's/ --paginate//' "$WORK/threads.sh" > "$WORK/threads-unpaged.sh"
: > "$LOG"
out="$(cd "$REPO_DIR" && PATH="$BIN:$PATH" FAKE_LOG="$LOG" FAKE_FIX="$FIX" OWNER=acme NAME=widgets N=7 bash "$WORK/threads-unpaged.sh" 2>&1)" || true
has '"thread":"T3"' "$out" && fail "mutation: the mock served page 2 without --paginate, so the test cannot fail"
pass "mutation: without --paginate only page 1 is read, and the test notices"

run threads "$REPO_DIR" FAKE_GH_MISSING=1
expect_nonzero "threads for a PR that does not exist"
[ -z "$(printf '%s' "$out" | grep -v '^gh:')" ] || fail "threads on a missing PR printed output: $out"
pass "a bogus PR number fails the thread listing, not an empty success"

printf '[{"id":1,"state":"COMMENTED","user":{"login":"reviewer[bot]"},"body":"page one"},{"id":2,"state":"APPROVED","user":{"login":"reviewer[bot]"},"body":""}][{"id":3,"state":"COMMENTED","user":{"login":"agent"},"body":"mine"},{"id":4,"state":"CHANGES_REQUESTED","user":{"login":"lead"},"body":"page two"}]\n' > "$FIX/reviews.json"
printf '[{"id":10,"user":{"login":"reviewer[bot]"},"body":"sticky summary"}][{"id":11,"user":{"login":"agent"},"body":"my evidence"}]\n' > "$FIX/comments.json"
run reviews "$REPO_DIR"
expect_code 0 "reviews"
for want in "review 1 COMMENTED" "review 4 CHANGES_REQUESTED lead: page two" "comment 10 reviewer[bot]: sticky summary"; do
  has "$want" "$out" || fail "reviews: missing '$want': $out"
done
for unwanted in "review 2" "review 3" "comment 11"; do has "$unwanted" "$out" && fail "reviews: listed '$unwanted'"; done
run reviews "$REPO_DIR" FAKE_GH_MISSING=1
expect_nonzero "reviews for a PR that does not exist"
pass "reviews and PR comments follow every page, skip your own, and fail on a bogus PR"

# ---- merge only at pr-ready 0 ----------------------------------------------------------------

READY="{\"ready\":true,\"reasons\":[],\"rebutted\":[],\"head\":\"$SHA\"}"
merge() { run merge "$REPO_DIR" REVIEWER="ci / claude-review" "$@"; }
merged() { logged "pr merge"; }

merge FAKE_PRREADY_CODE=0 FAKE_PRREADY_JSON="$READY"
expect_code 0 "pr-ready 0"
logged "pr-ready acme/widgets#7 --reviewer ci / claude-review" || fail "pr-ready was not given the reviewer: $(cat "$LOG")"
logged "pr merge 7 --repo acme/widgets --squash --match-head-commit $SHA" || fail "exit 0 did not merge the pinned head: $(cat "$LOG")"
logged "--admin" && fail "merged with --admin"
pass "pr-ready 0 merges with --squash --match-head-commit <head>"

merge FAKE_PRREADY_CODE=0 FAKE_PRREADY_JSON="$READY" AUTO=1
logged "--match-head-commit $SHA --auto" || fail "AUTO=1 did not arm --auto after exit 0: $(cat "$LOG")"
merge FAKE_PRREADY_CODE=0 FAKE_PRREADY_JSON="$READY" READY_ONLY=1
expect_code 0 "READY_ONLY"
merged && fail "READY_ONLY merged"
pass "--auto is armed only at exit 0, and READY_ONLY reads the verdict without merging"

NOT_ELIGIBLE='{"ready":false,"eligible":false,"reasons":[],"rebutted":[],"head":"'$SHA'"}'
merge FAKE_PRREADY_CODE=3 FAKE_PRREADY_JSON="$NOT_ELIGIBLE" AUTO=1
expect_code 3 "pr-ready 3"
merged && fail "pr-ready exit 3 merged"
logged "pr-ready acme/widgets#7" || fail "pr-ready did not run"
[ "$(grep -vc '^pr-ready ' "$LOG")" -eq 0 ] || fail "exit 3 made another gh call: $(cat "$LOG")"
has "terminal" "$out" || fail "exit 3 is not reported as terminal: $out"
pass "pr-ready exit 3 is never merged, not even with AUTO=1, and makes no other call"

sed 's/^  0) /  0|3) /' "$WORK/merge.sh" > "$WORK/merge-mutant.sh"
cmp -s "$WORK/merge.sh" "$WORK/merge-mutant.sh" && fail "mutation: the exit 3 branch was not found to mutate"
: > "$LOG"
(cd "$REPO_DIR" && PATH="$BIN:$PATH" FAKE_LOG="$LOG" REPO=acme/widgets N=7 REVIEWER=x FAKE_PRREADY_CODE=3 FAKE_PRREADY_JSON="$READY" \
  bash "$WORK/merge-mutant.sh" > /dev/null 2>&1 || true)
merged || fail "mutation: merging at exit 3 went unnoticed, so the exit 3 test cannot fail"
pass "mutation: a merge at exit 3 would be caught"

for c in 1 2 4 127; do
  merge FAKE_PRREADY_CODE=$c FAKE_PRREADY_JSON="$READY"
  expect_nonzero "pr-ready $c"
  merged && fail "pr-ready exit $c merged"
done
expect_code 2 "pr-ready 127"
pass "pr-ready 1, 2, 4 and 127 never merge and exit non-zero"

merge FAKE_PRREADY_CODE=0 FAKE_PRREADY_JSON='{"ready":true}'
expect_code 2 "exit 0 without a head"
merged && fail "merged without a head sha"
pass "exit 0 whose JSON has no head does not merge"

mkdir -p "$WORK/real-bin"
ln -sf "$ROOT/scripts/pr-ready" "$WORK/real-bin/pr-ready"
real_merge() { # real_merge ENV...: the real pr-ready against the mocked gh, for a PR that does not exist
  block merge > "$WORK/merge.sh"
  : > "$LOG"
  code=0
  out="$(cd "$REPO_DIR" && env PATH="$WORK/real-bin:$BIN:$PATH" FAKE_LOG="$LOG" FAKE_FIX="$FIX" REPO=acme/widgets N="$N_ARG" \
    REVIEWER=x "$@" bash "$WORK/merge.sh" 2>&1)" || code=$?
}
N_ARG=999999 real_merge FAKE_GH_MISSING=1
expect_code 2 "bogus PR number (gh fails)"
merged && fail "merged a bogus PR"
N_ARG=999999 real_merge FAKE_GH_NULLPR=1
expect_code 2 "bogus PR number (null pullRequest)"
merged && fail "merged a null PR"
N_ARG=abc real_merge FAKE_GH_NULLPR=1
expect_code 2 "non-numeric PR number"
N_ARG="" real_merge FAKE_GH_NULLPR=1
expect_code 2 "empty PR number"
merged && fail "merged with an empty PR number"
pass "a bogus, non-numeric or empty PR number exits 2 through the real pr-ready, never an empty success"

# ---- reviewer, wait, evidence directory --------------------------------------------------------

reviewer_of() { # reviewer_of AGENTS-CONTENT [CLAUDE-CONTENT]
  local d="$WORK/rv-$CASES"
  mkdir -p "$d"
  rm -f "$d/AGENTS.md" "$d/CLAUDE.md"
  [ -z "${1:-}" ] || printf '%s\n' "$1" > "$d/AGENTS.md"
  [ -z "${2:-}" ] || printf '%s\n' "$2" > "$d/CLAUDE.md"
  run reviewer "$d"
}
reviewer_of '# repo

Gate: tests/run.sh
Reviewer check: `claude-review`' '@AGENTS.md'
expect_code 0 "reviewer in backticks"
[ "$out" = claude-review ] || fail "reviewer: got '$out'"
reviewer_of 'Reviewer check: `ci / claude-review`  '
[ "$out" = "ci / claude-review" ] || fail "reviewer with spaces: got '$out'"
reviewer_of '- Reviewer check: `ci / claude-review`.'
expect_code 0 "bulleted reviewer line"
[ "$out" = "ci / claude-review" ] || fail "bulleted reviewer with period: got '$out'"
reviewer_of '  * Reviewer check: `ci / claude-review`'
[ "$out" = "ci / claude-review" ] || fail "indented star bullet reviewer: got '$out'"
reviewer_of '- Reviewer check: ci / claude-review.'
[ "$out" = "ci / claude-review" ] || fail "reviewer without backticks: got '$out'"
reviewer_of '- Reviewer check: ci / claude-review.  '
[ "$out" = "ci / claude-review" ] || fail "reviewer with period and trailing spaces: got '$out'"
reviewer_of '- Reviewer check:'
expect_code 2 "an empty bulleted Reviewer check line"
reviewer_of 'Reviewer check: none'
[ "$out" = none ] || fail "reviewer none: got '$out'"
reviewer_of 'no such line' 'Reviewer check: `from-claude-md`'
[ "$out" = from-claude-md ] || fail "reviewer from CLAUDE.md: got '$out'"
reviewer_of 'Gate: tests/run.sh' '@AGENTS.md'
expect_code 2 "no Reviewer check line"
has "infra block" "$out" || fail "a missing Reviewer check line is not an infra block: $out"
reviewer_of 'Reviewer check:   '
expect_code 2 "an empty Reviewer check line"
run reviewer "$ROOT"
[ "$out" = "test" ] || fail "this repo's reviewer: got '$out'"
pass "--reviewer is read from the Reviewer check line; none or an empty line is not guessed"

run wait "$REPO_DIR"
logged "agent-wait pr-checks 7" || fail "wait did not call agent-wait pr-checks"
pass "wait calls one blocking agent-wait pr-checks"

# wait-headless on a PATH that has bash, perl, sleep, the mock agent-wait and the real run-limited,
# and no timeout or gtimeout.
BASH_BIN="$(command -v bash)"
NT="$WORK/nt"
PIDS="$WORK/pids"
mkdir -p "$NT" "$PIDS"
for tool in bash perl sleep; do ln -sf "$(command -v "$tool")" "$NT/$tool"; done
ln -sf "$ROOT/scripts/run-limited" "$NT/run-limited"
ln -sf "$BIN/agent-wait" "$NT/agent-wait"
[ -z "$(PATH="$NT" "$BASH_BIN" -c 'command -v timeout; command -v gtimeout' || true)" ] || fail "the test PATH still has timeout or gtimeout"
gone() { local i; for i in $(seq 1 30); do kill -0 "$1" 2>/dev/null || return 0; sleep 0.1; done; return 1; }
run_nt() { # run_nt [VAR=value...]: the wait-headless block as written, with PATH=$NT and nothing else in the environment
  block wait-headless > "$WORK/wh.sh"
  : > "$LOG"
  rm -f "$PIDS"/*
  code=0
  out="$(cd "$REPO_DIR" && env -i PATH="${NT_PATH:-$NT}" FAKE_LOG="$LOG" FAKE_PIDS="$PIDS" N=7 "$@" "$BASH_BIN" "$WORK/wh.sh" 2>&1)" || code=$?
}

started=$SECONDS
run_nt WALL_SECONDS=1 FAKE_WAIT=hang
expect_code 142 "an expiring wait with no timeout or gtimeout"
[ $((SECONDS - started)) -le 10 ] || fail "the expiring wait took $((SECONDS - started))s for a 1s limit"
[ -s "$PIDS/wait.pid" ] && [ -s "$PIDS/child.pid" ] || fail "the hung agent-wait did not start: $(cat "$LOG")"
gone "$(cat "$PIDS/wait.pid")" || fail "the expired agent-wait is still running"
gone "$(cat "$PIDS/child.pid")" || fail "the expired agent-wait left a background child running (the group was not killed)"
pass "wait-headless times out with exit 142 and kills the whole group, with no timeout or gtimeout on PATH"

run_nt WALL_SECONDS=30
expect_code 0 "a wait that finishes inside the limit"
logged "agent-wait pr-checks 7" || fail "the bounded wait did not run agent-wait pr-checks 7: $(cat "$LOG")"
run_nt WALL_SECONDS=30 FAKE_WAIT_CODE=1
expect_code 1 "a finished wait reporting failed checks"
pass "a wait that finishes inside the limit returns agent-wait's own status"

for limit in 0 abc 05; do
  run_nt WALL_SECONDS=$limit
  expect_code 2 "WALL_SECONDS=$limit"
  [ ! -s "$LOG" ] || fail "WALL_SECONDS=$limit still ran agent-wait: $(cat "$LOG")"
done
run_nt
expect_nonzero "WALL_SECONDS unset"
[ ! -s "$LOG" ] || fail "an unset WALL_SECONDS still ran agent-wait"
mkdir -p "$WORK/nt-bare"
ln -sf "$BASH_BIN" "$WORK/nt-bare/bash"
NT_PATH="$WORK/nt-bare" run_nt WALL_SECONDS=30
expect_code 2 "run-limited not installed"
has "infra block" "$out" || fail "a missing run-limited is not named: $out"
pass "a zero, non-numeric or missing wall clock never runs unbounded, and a missing run-limited is an infra block"

EGIT="$WORK/egit"
git init -q "$EGIT"
run evidence-dir "$EGIT" ISO_EVIDENCE="$WORK/iso-ev"
[ "$out" = "$WORK/iso-ev" ] && [ -d "$WORK/iso-ev" ] || fail "evidence-dir ignored ISO_EVIDENCE: $out"
printf '%s\n' "$WORK/saved-ev" > "$EGIT/.git/ai-skills-evidence-path"
run evidence-dir "$EGIT"
[ "$out" = "$WORK/saved-ev" ] || fail "evidence-dir ignored the saved pointer: $out"
rm "$EGIT/.git/ai-skills-evidence-path"
run evidence-dir "$EGIT" TMPDIR="$WORK"
[ -d "$out" ] && case "$out" in "$WORK"/ai-pr-evidence.*) true ;; *) false ;; esac || fail "evidence-dir fallback: $out"
pass "the evidence directory comes from ISO_EVIDENCE, the saved pointer, or a temp dir"

# ---- integrate: a combined tree of several PR heads ------------------------------------------

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.test GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.test
ORIGIN="$WORK/origin.git"
SRC="$WORK/src"
git init -q --bare -b main "$ORIGIN"
git init -q -b main "$SRC"
printf 'base\n' > "$SRC/f.txt"
git -C "$SRC" add f.txt && git -C "$SRC" commit -qm base
git -C "$SRC" remote add origin "$ORIGIN" && git -C "$SRC" push -q origin main
pull_head() { # pull_head N FILE CONTENT: a branch off main, pushed as refs/pull/N/head
  git -C "$SRC" checkout -q -b "b$1" main
  printf '%s\n' "$3" > "$SRC/$2"
  git -C "$SRC" add "$2" && git -C "$SRC" commit -qm "pr $1"
  git -C "$SRC" push -q origin "b$1:refs/pull/$1/head"
  git -C "$SRC" checkout -q main
}
pull_head 1 one.txt one
pull_head 2 two.txt two
pull_head 3 f.txt conflicting
printf 'changed\n' > "$SRC/f.txt"
git -C "$SRC" commit -qam "main moves"
git -C "$SRC" push -q origin main
PRIMARY="$WORK/primary"
git clone -q "$ORIGIN" "$PRIMARY"

run integrate "$PRIMARY" MAIN=main PRS="1 2"
expect_code 0 "integrate"
tree="${out##*integration tree: }"
tree="${tree%% (*}"
[ -f "$tree/one.txt" ] && [ -f "$tree/two.txt" ] || fail "integrate: the combined tree lacks a PR's files: $out"
case "$tree" in "$(cd "$PRIMARY" && pwd -P)"/.worktrees/integration-*) ;; *) fail "integrate: tree is not under the primary's .worktrees: $tree" ;; esac
grep -qx '.worktrees/' "$PRIMARY/.git/info/exclude" || fail "integrate: .worktrees/ is not ignored"
[ -z "$(git -C "$PRIMARY" status --porcelain)" ] || fail "integrate: the primary checkout is dirty"
run integrate "$PRIMARY" MAIN=main PRS="1 2"
[ "$(grep -c '^.worktrees/$' "$PRIMARY/.git/info/exclude")" -eq 1 ] || fail "integrate: .worktrees/ was added twice"
[ "$(git -C "$PRIMARY" worktree list | wc -l)" -eq 3 ] || fail "integrate: a rerun reused the old tree"
run integrate "$PRIMARY" MAIN=main PRS="1 3 2"
expect_nonzero "integrate with a conflicting PR"
has "PR 3 did not merge" "$out" || fail "integrate: the conflict is not named: $out"
pass "integrate builds a fresh combined tree under .worktrees/, and stops on a conflict naming the PR"

echo "PASS: pr skill ($CASES cases)"
