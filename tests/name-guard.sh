#!/usr/bin/env bash
# Only synthetic terms appear here: the real denylist lives outside the repo.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GUARD="$ROOT/scripts/name-guard"
WORK="$(mktemp -d)"
CASES=0
trap 'find "$WORK" -depth -delete' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; CASES=$((CASES + 1)); }

# CRLF endings, comments, a blank line, a trailing note and padding must not change the terms.
printf '# synthetic terms\r\n\r\nzebracorp  # a note\r\n  Acme-Widget  \r\n' > "$WORK/denylist"
mkdir -p "$WORK/hm" "$WORK/t"
cd "$WORK/t"

guard() { env -u CI AI_SKILLS_DENYLIST="$WORK/denylist" HOME="$WORK/hm" "$GUARD" "$@"; }

# expect CODE WHAT COMMAND...: sets $out to the command's combined output
expect() {
  local want="$1" what="$2" code=0
  shift 2
  out="$("$@" 2>&1)" || code=$?
  [ "$code" -eq "$want" ] || fail "$what: exit $code, want $want: $out"
  if printf '%s' "$out" | grep -qiE 'zebracorp|acme-widget'; then fail "$what: printed a denylisted term: $out"; fi
}

expect_out() { [ "$out" = "$2" ] || fail "$1: got '$out', want '$2'"; pass "$1"; }

printf 'one\nWe use ZebraCorp here\nacmeville\n(acme-widget)\n' > content.txt
expect 1 "content hit" guard content.txt
expect_out "a CRLF denylist with comments and padding: hits name the file, line and term number" $'content.txt:2: denylisted term #1\ncontent.txt:4: denylisted term #2'

printf 'acmeville\nzebracorporation\nzebracorpville\nzebracorp2\nacme-widgetry\na note\n' > inside-words.txt
expect 0 "terms inside longer words" guard inside-words.txt
pass "a term inside a longer word is not a match"

printf 'ZEBRACORP.\nfoo-zebracorp\nzebracorp'"'"'s\nacme-widget\nZEBRACORP_API_KEY\nget_zebracorp()\n' > edges.txt
expect 1 "word boundaries" guard edges.txt
[ "$(printf '%s\n' "$out" | wc -l)" -eq 6 ] || fail "punctuation, hyphens and underscores are word boundaries: $out"
pass "punctuation, hyphens and underscores are word boundaries"

# A path is masked wherever the term occurs, inside a longer word included.
printf 'We use ZebraCorp here\n' > zebracorp_notes.md
expect 1 "term at the start of a path" guard zebracorp_notes.md
expect_out "a term followed by _ in a path is masked" $'<denylisted>_notes.md:0: denylisted term #1\n<denylisted>_notes.md:1: denylisted term #1'
mkdir zebracorpx
printf 'ZebraCorp\n' > zebracorpx/a.md
expect 1 "term inside a directory name" guard zebracorpx/a.md
expect_out "a term inside a longer directory name is masked" '<denylisted>x/a.md:1: denylisted term #1'
printf 'ZebraCorp\n' > readmezebracorp.md
expect 1 "term at the end of a path" guard readmezebracorp.md
expect_out "a term ending a longer file name is masked" 'readme<denylisted>.md:1: denylisted term #1'
mkdir zebracorp
: > zebracorp/zebracorp_x.md
expect 1 "term twice in a path" guard zebracorp
expect_out "every occurrence of a term in a path is masked" '<denylisted>/<denylisted>_x.md:0: denylisted term #1'

printf 'clean\n' > zebracorp-plan.txt
expect 1 "filename hit" guard zebracorp-plan.txt
expect_out "a denylisted filename is reported with the path masked" '<denylisted>-plan.txt:0: denylisted term #1'

mkdir Acme-Widget
printf 'clean\n' > Acme-Widget/readme.txt
expect 1 "directory name hit" guard Acme-Widget
expect_out "a denylisted directory name is caught while recursing" '<denylisted>/readme.txt:0: denylisted term #2'

mkdir -p deep/a/b/c
printf 'ACME-WIDGET\n' > deep/a/b/c/hit.txt
expect 1 "nested directory" guard deep
expect_out "directories are searched at any depth" 'deep/a/b/c/hit.txt:1: denylisted term #2'

printf 'zebracorp\0' > payload.bin
expect 0 "binary content" guard payload.bin
pass "binary files are skipped for content"
cp payload.bin zebracorp.bin
expect 1 "binary filename" guard zebracorp.bin
expect_out "a binary file's name is still checked" '<denylisted>.bin:0: denylisted term #1'

guard_stdin() { printf '%s' "$1" | guard --stdin; }
expect 1 "stdin hit" guard_stdin $'x\nacme-widget\n'
expect_out "stdin hits are labelled <stdin>" '<stdin>:2: denylisted term #2'
expect 0 "stdin clean" guard_stdin $'nothing\n'
pass "clean stdin passes"

expect 2 "missing path" guard no-such-file
expect 2 "no arguments" guard

unlisted() { env -u AI_SKILLS_DENYLIST -u CI HOME="$WORK/hm" "$@" "$GUARD" content.txt; }
expect 0 "unset denylist" unlisted env
case "$out" in *WARN*) pass "an unset denylist warns and exits 0" ;; *) fail "unset denylist printed no WARN: $out" ;; esac
expect 2 "unset denylist under CI" unlisted env CI=true
case "$out" in *CI=true*) pass "an unset denylist exits 2 under CI=true" ;; *) fail "CI=true exit 2 gave no reason: $out" ;; esac
printf '# only comments\n\n' > "$WORK/hm/empty"
expect 0 "empty denylist" env -u CI AI_SKILLS_DENYLIST="$WORK/hm/empty" HOME="$WORK/hm" "$GUARD" content.txt
expect 2 "empty denylist under CI" env CI=true AI_SKILLS_DENYLIST="$WORK/hm/empty" HOME="$WORK/hm" "$GUARD" content.txt
pass "an empty denylist behaves like an unset one"

mkdir -p "$WORK/hm/.config/ai-skills"
printf 'zebracorp\n' > "$WORK/hm/.config/ai-skills/denylist"
expect 1 "default denylist" env -u CI -u AI_SKILLS_DENYLIST HOME="$WORK/hm" "$GUARD" content.txt
pass "the default denylist is used when AI_SKILLS_DENYLIST is unset"
printf '\357\273\277zebracorp\n' > "$WORK/bom"
expect 1 "denylist with a BOM" env -u CI AI_SKILLS_DENYLIST="$WORK/bom" HOME="$WORK/hm" "$GUARD" content.txt
expect_out "a UTF-8 BOM before the first term is ignored" 'content.txt:2: denylisted term #1'
printf 'acme-widget\n' > "$WORK/other"
expect 1 "AI_SKILLS_DENYLIST precedence" env -u CI AI_SKILLS_DENYLIST="$WORK/other" HOME="$WORK/hm" "$GUARD" content.txt
expect_out "AI_SKILLS_DENYLIST wins over the default denylist" 'content.txt:4: denylisted term #1'

# The tree is scanned by path, as a hook would, with a term it does not contain and one it does.
files=()
while IFS= read -r file; do files+=("$file"); done < <(git -C "$ROOT" ls-files)
[ "${#files[@]}" -gt 0 ] || fail "git ls-files listed nothing: run from a git checkout"
tree_guard() { (cd "$ROOT" && env -u CI AI_SKILLS_DENYLIST="$1" HOME="$WORK/hm" "$GUARD" "${files[@]}"); }
printf '%s%s\n' ghost term > "$WORK/absent"
printf 'iso-runtime\n' > "$WORK/present"
expect 0 "current tree with a synthetic denylist" tree_guard "$WORK/absent"
[ -z "$out" ] || fail "the clean tree printed output: $out"
pass "the current tree passes with a synthetic denylist"
expect 1 "current tree with a term it contains" tree_guard "$WORK/present"
pass "the tree scan reports a term the tree does contain"

echo "PASS: name-guard ($CASES cases)"
