#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHECK="$ROOT/scripts/plan-check"
FIX="$ROOT/tests/fixtures/plan-check"
T1="$FIX/valid-t1.md"
T2="$FIX/valid-t2.md"
WORK="$(mktemp -d)"
SEEN="$WORK/seen"
CASES=0
FENCE="\`\`\`"
trap 'find "$WORK" -depth -delete' EXIT
: > "$SEEN"

fail() { echo "FAIL: $*" >&2; exit 1; }

# Mutation cases are the valid fixtures edited with jq, so each names exactly what it breaks.
C1='(.chunks[] | select(.id == "c1"))'
C2='(.chunks[] | select(.id == "c2"))'
C4='(.chunks[] | select(.id == "c4"))'
C3='(.chunks[] | select(.id == "c3"))'
C5='(.chunks[] | select(.id == "c5"))'
C6='(.chunks[] | select(.id == "c6"))'

body() { sed -n "/^${FENCE}json plan/,/^${FENCE}\$/p" "$1" | sed '1d;$d'; }

wrap() { printf '# Plan\n\nProse.\n\n%sjson plan\n%s\n%s\n' "$FENCE" "$2" "$FENCE" > "$WORK/$1.md"; }

mutate() { wrap "$1" "$(body "$2" | jq "$3")"; } # mutate NAME BASE FILTER -> $WORK/NAME.md

run() { # run ARGS... -> sets $code and $out; stderr in $WORK/err
  set +e
  out="$("$CHECK" "$@" 2> "$WORK/err")"
  code=$?
  set -e
  CASES=$((CASES + 1))
}

want() { # want NAME CODE FILE [REASON-PREFIX]
  run "$3"
  [ "$code" -eq "$2" ] || fail "$1: exit $code, want $2: $out $(cat "$WORK/err")"
  [ "$2" -ne 2 ] || [ -s "$WORK/err" ] || fail "$1: exit 2 with no message on stderr"
  [ -n "${4:-}" ] || return 0
  jq -e --arg r "$4" '.reasons | any(.[]; startswith($r))' <<<"$out" > /dev/null \
    || fail "$1: no reason starting with '$4': $out"
  printf '%s\n' "${4%%:*}" >> "$SEEN"
}

bad() { mutate "$1" "$2" "$3"; want "$1" 1 "$WORK/$1.md" "$4"; }

good() { mutate "$1" "$2" "$3"; want "$1" 0 "$WORK/$1.md"; }

warns() { # warns NAME BASE FILTER RULE
  mutate "$1" "$2" "$3"
  want "$1" 0 "$WORK/$1.md"
  jq -e --arg r "$4" '.warnings | any(.[]; startswith($r))' <<<"$out" > /dev/null || fail "$1: no warning '$4': $out"
  printf '%s\n' "$4" >> "$SEEN"
}

# Valid plans, boundaries and the golden edge list. valid-t2 covers 7 chunks, a file source with no
# fetched date, an open P2 finding, a workflow-only chunk, a split XL chunk, a spike, and shared files
# reached through direct and transitive dependency paths.
want "valid T1" 0 "$T1"
want "valid T2" 0 "$T2"
warns "T2 chunk under 100 LOC" "$T2" . small-chunk
warns "XL chunk at T1 only warns" "$T1" '.chunks[0] |= (.est_loc = 1500 | .size = "XL")' xl-outside-t2
good "depth 2 with a parent" "$T2" '.depth = 2 | .parent = "csv-export"'
good "depth 3 with a parent" "$T2" '.depth = 3 | .parent = "csv-export"'
good "depth 5 with a parent, no split chunk" "$T2" '.depth = 5 | .parent = "csv-export" | (.chunks[] | select(.id == "c7")) |= (.est_loc = 900 | .size = "L" | .split = false)'
good "depth 4 with a split chunk" "$T2" '.depth = 4 | .parent = "csv-export"'
bad "depth 5 with a split chunk" "$T2" '.depth = 5 | .parent = "csv-export"' "split-at-cap:"
bad "XL leaf at the depth cap" "$T2" '.depth = 5 | .parent = "csv-export" | .chunks |= map(.split = false)' "xl-at-cap:"
bad "stale XL label at the cap is only a size mismatch" "$T2" "$C3 |= (.est_loc = 900 | .size = \"XL\" | .split = false) | .depth = 5 | .parent = \"csv-export\" | (.chunks[] | select(.id == \"c7\")) |= (.est_loc = 900 | .size = \"L\") | .chunks |= map(.split = false)" "size-mismatch:"
jq -e '.reasons | any(.[]; startswith("xl-")) | not' <<<"$out" > /dev/null || fail "stale XL label: xl-* reported: $out"
for pair in "200 S" "201 M" "500 M" "501 L" "1000 L"; do
  good "size ${pair% *} is ${pair#* }" "$T2" "$C3 |= (.est_loc = ${pair% *} | .size = \"${pair#* }\")"
done
good "XL split chunk" "$T2" "$C3 |= (.est_loc = 1001 | .size = \"XL\" | .split = true)"
good "shared file, earlier id depends on the later" "$T2" "$C5.files += [\"src/api.ts\"] | (.chunks[] | select(.id == \"c4\")).depends += [\"c5\"]"
good "same path in different repos" "$T2" "$C5.files += [\"src/writer.ts\"]"
good "hyphenated chunk id" "$T2" '.chunks[6].id = "c-7"'
good "workflow directory alone" "$T2" "$C6.files = [\".github\"]"
good "dots, dotfiles and dot-prefixed names are literal paths" "$T2" "$C5.files = [\"a..b.ts\", \".foo/x\", \"src/.env\"]"
good "bracketed dynamic-route paths are literal" "$T2" "$C5.files = [\"app/[slug]/page.tsx\", \"src/app/api/[id]/route.ts\"]"
good "a path prefix must end at a segment" "$T2" "$C5.files += [\"src/leg\"]"
good "every list at its cap" "$T2" "$C5.files = [range(200) as \$i | \"f\(\$i)\"]
  | .criteria += [range(46) as \$i | .criteria[0] | .id = \"x\(\$i)\"]
  | $C2.criteria += [range(46) as \$i | \"x\(\$i)\"]
  | .sources += [range(98) as \$i | .sources[0] | .id = \"y\(\$i)\"]
  | .challenges += [range(48) as \$i | .challenges[0] | .id = \"z\(\$i)\"]
  | .challenges[0].evidence = [range(100) | \"s1\"]"
good "diamond dependencies" "$T2" '(.chunks[] | select(.id == "c7")).depends = ["c4", "c5"]'
run --edges "$T2"
[ "$code" -eq 0 ] && [ "$out" = "$(cat "$FIX/valid-t2.edges")" ] || fail "--edges differs from the golden: $out"
run --version
[ "$code" -eq 0 ] || fail "--version exited $code"
run - < "$T2"
[ "$code" -eq 0 ] || fail "reading the plan from stdin exited $code"

# Required fields and types.
bad "no version" "$T2" 'del(.version)' "required: version"
bad "wrong version" "$T2" '.version = 2' "version:"
bad "no goal" "$T2" 'del(.goal)' "required: goal"
bad "no done_when" "$T2" '.done_when = []' "required: done_when"
bad "T0 has no plan" "$T2" '.tier = "T0"' "required: tier"
bad "empty chunks" "$T2" '.chunks = []' "required: chunks"
bad "chunk without demo" "$T2" 'del(.chunks[0].demo)' "required: chunks[0].demo"
bad "est_loc not a number" "$T2" '.chunks[0].est_loc = "big"' "required: chunks[0].est_loc"
bad "unknown risk value" "$T2" '.chunks[0].risk = ["hype"]' "required: chunks[0].risk"
bad "criterion without bad_input" "$T2" 'del(.criteria[0].bad_input)' "required: criteria[0].bad_input"
bad "criterion with empty bad_input" "$T2" '.criteria[0].bad_input = ""' "required: criteria[0].bad_input"
bad "criterion without fails_at_base" "$T2" 'del(.criteria[0].fails_at_base)' "required: criteria[0].fails_at_base"
bad "runtime not a bool" "$T2" '.criteria[0].runtime = "yes"' "required: criteria[0].runtime"
bad "chunk without files" "$T2" '.chunks[0].files = []' "required: chunks[0].files"
bad "chunk without criteria" "$T2" '.chunks[0].criteria = []' "required: chunks[0].criteria"
bad "unknown without spike" "$T2" 'del(.unknowns[0].spike)' "required: unknowns[0].spike"
bad "bad challenge disposition" "$T2" '.challenges[0].disposition = "maybe"' "required: challenges[0].disposition"

# Sizes, chunk count and depth.
bad "size does not match est_loc" "$T2" "$C3 |= (.est_loc = 600)" "size-mismatch"
bad "201 LOC is not S" "$T2" "$C3 |= (.est_loc = 201 | .size = \"S\")" "size-mismatch"
bad "501 LOC is not M" "$T2" "$C3 |= (.est_loc = 501 | .size = \"M\")" "size-mismatch"
bad "1001 LOC is not L" "$T2" "$C3 |= (.est_loc = 1001 | .size = \"L\")" "size-mismatch"
jq -e '.reasons | any(.[]; startswith("xl-leaf: c3"))' <<<"$out" > /dev/null || fail "1001 LOC labelled L: no xl-leaf: $out"
bad "1001 LOC labelled L at the cap" "$T2" "$C3 |= (.est_loc = 1001 | .size = \"L\") | .depth = 5 | .parent = \"csv-export\" | (.chunks[] | select(.id == \"c7\")) |= (.est_loc = 900 | .size = \"L\") | .chunks |= map(.split = false)" "xl-at-cap: c3"
bad "T2 XL leaf" "$T2" "$C3 |= (.est_loc = 1200 | .size = \"XL\")" "xl-leaf"
bad "8 chunks" "$T2" '.chunks += [.chunks[0] | .id = "x1" | .files = ["x1.txt"]]' "too-many-chunks"
mutate chunks-200 "$T2" ".chunks = [range(200) as \$i | .chunks[0] | .id = \"x\(\$i)\" | .files = [\"f\(\$i)\"] | .depends = [select(\$i > 0) | \"x\(\$i - 1)\"]]"
SECONDS=0
want "200 chunks" 1 "$WORK/chunks-200.md" "too-many-chunks"
[ "$SECONDS" -lt 2 ] || fail "200 chunks took ${SECONDS}s, want under 2s"
bad "201 files in one chunk" "$T2" "$C5.files = [range(201) as \$i | \"f\(\$i)\"]" "too-large: chunk c5 files has 201"
bad "8 dependencies" "$T2" "$C3.depends = [range(8) | \"c2\"]" "too-large: chunk c3 depends has 8"
bad "a dependency listed twice" "$T2" "$C3.depends = [\"c2\", \"c2\"]" "too-large: chunk c3 depends on a chunk more than once"
bad "51 criteria cited by a chunk" "$T2" "$C2.criteria = [range(51) | \"k2\"]" "too-large: chunk c2 criteria has 51"
bad "51 criteria" "$T2" ".criteria += [range(47) as \$i | .criteria[0] | .id = \"x\(\$i)\"]" "too-large: criteria has 51"
bad "51 challenges" "$T2" ".challenges += [range(49) as \$i | .challenges[0] | .id = \"z\(\$i)\"]" "too-large: challenges has 51"
bad "101 sources" "$T2" ".sources += [range(99) as \$i | .sources[0] | .id = \"y\(\$i)\"]" "too-large: sources has 101"
bad "101 evidence entries" "$T2" '.challenges[0].evidence = [range(101) | "s1"]' "too-large: challenge ch1 evidence has 101"
mutate files-10000 "$T2" "$C5.files = [range(10000) as \$i | \"f\(\$i)\"]"
SECONDS=0
want "10000 files in one chunk" 1 "$WORK/files-10000.md" "too-large: chunk c5 files has 10000"
[ "$SECONDS" -lt 2 ] || fail "10000 files took ${SECONDS}s, want under 2s"
bad "depth 6" "$T2" '.depth = 6 | .parent = "csv-export"' "depth: 6 is outside 1-5"
bad "depth 0" "$T2" '.depth = 0' "depth:"
bad "depth 2 without a parent" "$T2" '.depth = 2' "depth: parent"

# Criteria, ids and references.
bad "undefined criterion" "$T2" '.chunks[1].criteria += ["zz"]' "dangling-criterion"
bad "unused criterion" "$T2" '.criteria += [.criteria[0] | .id = "k9"]' "unused-criterion"
bad "duplicate chunk id" "$T2" '.chunks[2].id = "c1"' "duplicate-id: chunks c1"
bad "duplicate criterion id" "$T2" '.criteria[1].id = "k1"' "duplicate-id: criteria k1"
for id in 'c 7' C7 c_7 -c7 'c7\n'; do
  bad "chunk id '$id'" "$T2" ".chunks[6].id = \"$id\"" "bad-id: chunk id"
done
bad "repo not listed" "$T2" '.chunks[0].repo = "other"' "unknown-repo"

# Dependencies.
bad "dangling dependency" "$T2" '.chunks[2].depends += ["c9"]' "dangling-dep: c3 depends on unknown chunk c9"
bad "self-dependency" "$T2" '(.chunks[] | select(.id == "c4")).depends += ["c4"]' "cycle: dependency loop through c4"
bad "3-node cycle" "$T2" ".unknowns = [] | $C1.depends = [\"c3\"]" "cycle: dependency loop through c1, c2, c3"
bad "2-node cycle" "$T2" '.unknowns = [] | (.chunks[] | select(.id == "c2")).depends = ["c3"]' "cycle: dependency loop through c2, c3"
bad "shared file, no dependency path" "$T2" "$C5.files += [\"src/api.ts\"]" "shared-file: c4 and c5"
bad "a directory shares files with the paths under it" "$T2" "$C5.files += [\"src/legacy\"]" "shared-file: c5 and c7"
bad "a directory in the later chunk" "$T2" "$C4.files += [\"src/legacy/x.ts\"] | $C5.files += [\"src/legacy\"]" "shared-file: c4 and c5"
bad "bracketed paths shared without a dependency" "$T2" "$C4.files += [\"app/[slug]/page.tsx\"] | $C5.files += [\"app/[slug]/page.tsx\"]" "shared-file: c4 and c5"
bad "line ranges of one file in two chunks" "$T2" "$C4.files = [\"src/parser.ts\", \"src/api.ts:1-40\"] | $C5.files += [\"src/api.ts:80-120\"]" "bad-path: c4"
bad "line range against the plain file" "$T2" "$C5.files += [\"src/api.ts:80-120\"]" "bad-path: c5"
bad "shared file spelled in another case" "$T2" "$C5.files += [\"SRC/Api.ts\"]" "shared-file: c4 and c5"
bad "workflow files mixed with other paths" "$T2" "$C6.files += [\"src/x.ts\"]" "workflow-mix: c6"
bad "workflow directory mixed with other paths" "$T2" "$C6.files = [\".github/workflows\", \"src/x.ts\"]" "workflow-mix: c6"
bad ".github mixed with other paths" "$T2" "$C6.files = [\".github\", \"src/x.ts\"]" "workflow-mix: c6"
bad "workflow path in another case mixed with other paths" "$T2" "$C6.files = [\".GitHub/Workflows/ci.yml\", \"src/x.ts\"]" "workflow-mix: c6"
# Mixed workflow leaves admit their own assertions, with a canonical path boundary.
good "workflow with its security assertion" "$T2" "$C6.files = [\".github/workflows/pr-review.yml\", \"tests/pr-review-shape.sh\"]"
good "yaml workflow with nested fixture and cased filename" "$T2" "$C6.files = [\".github/workflows/Review.yaml\", \"tests/fixtures/review/data.json\"]"
for path in tests Tests/x.sh tests-extra/x.sh src/tests/x.sh docs/review.md templates/review.yml src/x.ts; do
  lit=$(jq -n --arg p "$path" '$p')
  bad "workflow assertion plus ${path//[^A-Za-z0-9._-]/_}" "$T2" "$C6.files = [\".github/workflows/pr-review.yml\", \"tests/pr-review-shape.sh\", $lit]" "workflow-mix: c6"
done
for path in .github .github/workflows .github/workflows/README.md .github/workflows/sub/x.yml \
  .GitHub/Workflows/ci.yml .github/workflows/ci.YML .github/workflows/ci.YAML; do
  lit=$(jq -n --arg p "$path" '$p')
  bad "${path//[^A-Za-z0-9._-]/_} with assertion" "$T2" "$C6.files = [$lit, \"tests/pr-review-shape.sh\"]" "workflow-mix: c6"
done
for path in tests/../src/x.ts tests/./x.sh tests//x.sh 'tests/*.sh' tests/; do
  lit=$(jq -n --arg p "$path" '$p')
  bad "malformed assertion ${path//[^A-Za-z0-9._-]/_}" "$T2" "$C6.files = [\".github/workflows/pr-review.yml\", $lit]" "bad-path: c6"
done
# files[] holds literal paths: each spelling that could alias another path or match several is rejected.
for path in ./.github/workflows/ci.yml .github/./workflows/ci.yml .github//workflows/ci.yml .github/workflows/../../src/x.ts ../x.ts . .. \
  /.github/workflows/ci.yml /src/api.ts src/legacy/ .github/ '**' '**/*.yml' '{.github,src}/**' '.git*/workflows/ci.yml' '.github/**' \
  'src/x?.ts' 'src/a}.ts' 'src/api.ts:10-40' 'src\x.ts' ' src/x.ts' 'src/x.ts ' $'src/x.ts\n'; do
  lit=$(jq -n --arg p "$path" '$p')
  bad "path ${path//[^A-Za-z0-9._-]/_}" "$T2" "$C6.files = [$lit, \"src/x.ts\"]" "bad-path: c6"
done
bad "spike names no chunk" "$T2" '.unknowns[0].spike = "c9"' "spike: unknown u1: chunk c9 names no chunk"
bad "spike has dependencies" "$T2" '.unknowns[0].spike = "c2"' "spike: unknown u1: chunk c2 has dependencies"

# T1 shape.
bad "T1 with 2 chunks" "$T1" '.chunks += [.chunks[0] | .id = "c2" | .files = ["other.ts"]]' "t1: a T1 plan has exactly one chunk"
bad "T1 with a red flag" "$T1" '.red_flags = ["money"]' "t1: a plan with red flags"
bad "T1 with 2 repos" "$T1" '.repos += ["lib"]' "t1: a T1 plan has exactly one repo"
bad "T1 with depth 2" "$T1" '.depth = 2 | .parent = "csv-export"' "t1: a T1 plan never recurses"

# Challenges, decisions, sources and critic findings.
bad "challenge with no evidence" "$T2" '.challenges[0].evidence = []' "challenge-evidence: ch1 cites no source"
bad "challenge cites an unknown source" "$T2" '.challenges[0].evidence = ["s9"]' "challenge-evidence: ch1 cites unknown source s9"
bad "no challenges and no challenges_checked" "$T1" 'del(.challenges_checked)' "challenges-checked"
bad "rejected challenge without a reason" "$T2" 'del(.challenges[1].reason)' "rejection-reason"
bad "rejected critic finding without a reason" "$T2" 'del(.critic[1].reason)' "rejection-reason"
bad "unanswered decision" "$T2" '.decisions[0].answer = ""' "unanswered-decision: d1"
bad "decision with no answer key" "$T2" 'del(.decisions[0].answer)' "unanswered-decision: d1"
bad "open must-fix" "$T2" '.critic[0].disposition = "open"' "open-must-fix: P1"
bad "URL source without a fetched date" "$T2" 'del(.sources[1].fetched)' "source-fetched: s2"

# Fence, parse and usage errors: all fail closed with exit 2.
want "no json plan block" 2 "$FIX/no-block.md"
want "two json plan blocks" 2 "$FIX/two-blocks.md"
want "malformed JSON" 2 "$FIX/malformed.md"
printf '# Plan\n\n%sjson plan\n{"version": 1}\n' "$FENCE" > "$WORK/unterminated.md"
want "unterminated fence" 2 "$WORK/unterminated.md"
printf '# Plan\n\n%sjson plan\n[1, 2]\n%s\n' "$FENCE" "$FENCE" > "$WORK/array.md"
want "plan block is not an object" 2 "$WORK/array.md"
printf '# Plan\n\n%sjson plan\n%s\n' "$FENCE" "$FENCE" > "$WORK/blank-block.md"
want "empty plan block" 2 "$WORK/blank-block.md"
: > "$WORK/empty.md"
want "empty file" 2 "$WORK/empty.md"
grep -q '^plan-check: 0 json plan fences' "$WORK/err" || fail "empty file message has no block count: $(cat "$WORK/err")"
wrap invalid-then-valid $'{"x": 1}\n'"$(body "$T2")"
want "invalid value before a valid plan" 2 "$WORK/invalid-then-valid.md"
wrap valid-then-invalid "$(body "$T2")"$'\n{"x": 1}'
want "valid plan before an invalid value" 2 "$WORK/valid-then-invalid.md"
wrap two-plans "$(body "$T1")"$'\n'"$(body "$T1")"
want "two valid plan objects in one block" 2 "$WORK/two-plans.md"
# Every plan-like fence counts, whatever its indentation, fence char or enclosing fence state.
{ printf '   %sjson plan\n{"bogus": true}\n   %s\n\n' "$FENCE" "$FENCE"; cat "$T2"; } > "$WORK/indented-second.md"
want "indented second plan fence" 2 "$WORK/indented-second.md"
grep -q '^plan-check: 2 json plan fences' "$WORK/err" || fail "indented second fence message: $(cat "$WORK/err")"
{ cat "$T2"; printf '\n~~~json plan\n{"bogus": true}\n~~~\n'; } > "$WORK/tilde-second.md"
want "tilde second plan fence" 2 "$WORK/tilde-second.md"
{ cat "$T2"; printf '\n%smd\n' "$FENCE$FENCE"; cat "$T2"; printf '%s\n' "$FENCE$FENCE"; } > "$WORK/nested-example.md"
want "plan example nested in a longer fence" 2 "$WORK/nested-example.md"
{ printf '%sx%s is inline code.\n%sjson plan\n{"bogus": true}\n%s\n\n' "$FENCE" "$FENCE" "$FENCE" "$FENCE"
  printf '%stext\n' "$FENCE$FENCE"; cat "$T2"; printf '%s\n' "$FENCE$FENCE"; } > "$WORK/desync.md"
want "inline code before a plan fence, a valid plan in a text fence" 2 "$WORK/desync.md"
sed "s/^$FENCE/~~~/" "$T2" > "$WORK/tilde.md"
want "tilde fence" 0 "$WORK/tilde.md"
sed "s/^$FENCE/  $FENCE/" "$T2" > "$WORK/indented.md"
want "indented fence" 0 "$WORK/indented.md"
sed "s/^${FENCE}json plan/\`${FENCE}json plan/; s/^$FENCE\$/\`$FENCE/" "$T2" > "$WORK/long-fence.md"
want "four-backtick fence" 0 "$WORK/long-fence.md"
sed "s/^$FENCE\$/\`$FENCE/" "$T2" > "$WORK/long-closer.md"
want "closing fence longer than the opening one" 0 "$WORK/long-closer.md"
sed "s/^${FENCE}json plan/\`${FENCE}json plan/" "$T2" > "$WORK/short-closer.md"
want "closing fence shorter than the opening one" 2 "$WORK/short-closer.md"
sed "s/^${FENCE}json plan/~~~json plan/" "$T2" > "$WORK/mixed-closer.md"
want "closing fence of the other fence char" 2 "$WORK/mixed-closer.md"
cp "$T2" "$WORK/locked.md"
chmod 000 "$WORK/locked.md"
[ -r "$WORK/locked.md" ] || want "unreadable file" 2 "$WORK/locked.md"
printf '\000\377\376binary\000\001' > "$WORK/binary.md"
want "binary file" 2 "$WORK/binary.md"
want "missing file" 2 "$WORK/does-not-exist.md"
want "directory" 2 "$WORK"
run
[ "$code" -eq 2 ] || fail "no arguments exited $code, want 2"
run --edges
[ "$code" -eq 2 ] || fail "--edges without a file exited $code, want 2"
run one two
[ "$code" -eq 2 ] || fail "two files exited $code, want 2"
mutate nonplan "$T2" '.chunks = []'
run --edges "$WORK/nonplan.md"
[ "$code" -eq 1 ] || fail "--edges on an invalid plan exited $code, want 1"

# Every rule the script can emit has a failing fixture above: deleting one turns a test red.
for rule in $(grep -oE '"[a-z][a-z0-9-]*: ' "$CHECK" | tr -d '": ' | sort -u); do
  [ "$rule" = plan-check ] || grep -qx "$rule" "$SEEN" || fail "rule '$rule' has no failing fixture"
done

echo "PASS: plan-check ($CASES cases)"
