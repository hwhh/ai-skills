#!/usr/bin/env bash
# hooks/memory-check against fixture config dirs: a MEMORY.md index over 30 lines or 3072 bytes is
# named on one line with its size, anything else is silent, and it exits 0 whatever it finds.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK="$ROOT/hooks/memory-check"
WORK="$(mktemp -d)"
trap 'chmod -R u+rwx "$WORK" 2>/dev/null || true; find "$WORK" -depth -delete' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

NEW_CFG=0
fresh_cfg() { NEW_CFG=$((NEW_CFG + 1)); CFG="$WORK/cfg$NEW_CFG"; mkdir -p "$CFG"; }
fill() { # fill PATH LINES WIDTH: LINES lines of WIDTH bytes each, newline included
  mkdir -p "${1%/*}"
  awk -v n="$2" -v w="$3" 'BEGIN { s = sprintf("%" (w - 1) "s", ""); gsub(/ /, "x", s); for (i = 0; i < n; i++) print s }' > "$1"
}
index() { fill "$CFG/projects/$1/memory/MEMORY.md" "$2" "$3"; }
run() { # the hook must exit 0; sets out
  out="$(CLAUDE_CONFIG_DIR="$CFG" "$HOOK" </dev/null 2>&1)" || fail "exit $?"
}
strict() { # strict WHAT: exits 0 with errexit inherited, by bash -e and by BASH_ENV
  printf 'set -eu\n' > "$WORK/errexit.sh"
  CLAUDE_CONFIG_DIR="$CFG" bash -e "$HOOK" </dev/null >/dev/null 2>&1 || fail "$1: exit $? under bash -e"
  CLAUDE_CONFIG_DIR="$CFG" BASH_ENV="$WORK/errexit.sh" "$HOOK" </dev/null >/dev/null 2>&1 || fail "$1: exit $? under BASH_ENV set -eu"
}
hook_ms() { # one run of the hook, wall milliseconds on stdout
  CLAUDE_CONFIG_DIR="$CFG" perl -MTime::HiRes=time -e \
    'open(my $out, ">&", \*STDOUT); open(STDOUT, ">", "/dev/null"); my $t = time; system(@ARGV); printf $out "%d\n", (time - $t) * 1000' \
    "$HOOK" </dev/null
}
silent() { run; [ -z "$out" ] || fail "$1: expected silence, got: $out"; }
named() { # named WHAT NEEDLE...: exactly one line, containing every NEEDLE
  local what="$1" needle
  shift
  run
  [ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" -eq 1 ] || fail "$what: not exactly one line: $out"
  for needle in "$@"; do
    case "$out" in *"$needle"*) ;; *) fail "$what: missing '$needle': $out" ;; esac
  done
}

fresh_cfg
index alpha 31 10
named "31 lines" "alpha (31 lines, 310 B)"
echo 'SECRET-BODY' >> "$CFG/projects/alpha/memory/MEMORY.md"
run
case "$out" in *SECRET-BODY*) fail "the hook printed index contents: $out" ;; esac
fresh_cfg
index tail 30 2
silent "30 lines"
printf 'x' >> "$CFG/projects/tail/memory/MEMORY.md"
named "a 31st line without a newline" "tail (31 lines, 61 B)"
pass "an index over 30 lines is named with its size, counting an unterminated last line, and never printed"

fresh_cfg
index beta 20 155
named "3.1 KB" "beta (20 lines, 3100 B)"
pass "3.1 KB in under 30 lines is named"

fresh_cfg
index gamma 30 100
silent "30 lines, 3000 B"
fresh_cfg
index edge 3 1024
silent "exactly 3072 bytes"
printf 'x' >> "$CFG/projects/edge/memory/MEMORY.md"
named "3073 bytes" "edge (4 lines, 3073 B)"
pass "exactly 30 lines under 3 KB and exactly 3072 bytes are silent; 3073 bytes is named"

fresh_cfg
index p 5 10
for f in projects/p/memory/notes.md projects/p/memory/MEMORY.md.bak projects/p/memory/OLD-MEMORY.md \
    projects/p/memory/sub/MEMORY.md projects/p/MEMORY.md projects/p/other/MEMORY.md projects/MEMORY.md MEMORY.md; do
  fill "$CFG/$f" 100 100
done
silent "files other than <project>/memory/MEMORY.md"
pass "only <project>/memory/MEMORY.md is read; any other file is ignored"

fresh_cfg
silent "empty config dir"
mkdir -p "$CFG/projects/p"
silent "project without a memory dir"
mkdir -p "$CFG/projects/p/memory"
silent "memory dir without an index"
CFG="$WORK/does-not-exist"
silent "missing config dir"
out="$(env -u CLAUDE_CONFIG_DIR -u HOME "$HOOK" </dev/null 2>&1)" || fail "exit $? with no HOME"
[ -z "$out" ] || fail "no HOME: expected silence, got: $out"
pass "no projects or memory dir is silent and exits 0"

fresh_cfg
home="$WORK/home"
CFG="$home/.claude"
index fromhome 31 10
out="$(env -u CLAUDE_CONFIG_DIR HOME="$home" "$HOOK" </dev/null 2>&1)" || fail "exit $? on the HOME fallback"
case "$out" in *"fromhome (31 lines"*) ;; *) fail "without CLAUDE_CONFIG_DIR the hook did not read \$HOME/.claude: $out" ;; esac
fresh_cfg
index fromcfg 31 10
out="$(CLAUDE_CONFIG_DIR="$CFG" HOME="$home" "$HOOK" </dev/null 2>&1)" || fail "exit $?"
case "$out" in *fromcfg*) ;; *) fail "CLAUDE_CONFIG_DIR did not win over HOME: $out" ;; esac
case "$out" in *fromhome*) fail "CLAUDE_CONFIG_DIR still read HOME: $out" ;; esac
pass "the root is CLAUDE_CONFIG_DIR, else \$HOME/.claude"

fresh_cfg
CFG="$WORK/config dir with spaces"
index "my project" 31 10
index "two
lines" 31 10
index quiet 3 10
named "spaces and a newline in the path" "my project (31 lines, 310 B)" "two lines (31 lines, 310 B)"
case "$out" in *quiet*) fail "an index under the cap was named: $out" ;; esac
pass "several over-cap indexes share one line; spaces and newlines in a path are safe"

fresh_cfg
index locked 31 10
chmod 000 "$CFG/projects/locked/memory/MEMORY.md"
mkdir -p "$CFG/projects/dangling/memory" "$CFG/projects/dir/memory/MEMORY.md"
ln -s "$WORK/missing-target" "$CFG/projects/dangling/memory/MEMORY.md"
if [ "$(id -u)" -eq 0 ]; then named "readable as root" "locked (31 lines"; else silent "an unreadable index"; fi
case "$out" in *dangling*|*"dir ("*|*denied*|*"No such"*) fail "the hook reported or leaked an error for an unusable file: $out" ;; esac
pass "an unreadable file, a dangling link and a directory named MEMORY.md exit 0 without noise"
strict "unusable files"
pass "the same fixtures exit 0 under inherited errexit"

fresh_cfg
mkdir -p "$CFG/projects/empty/memory"
: > "$CFG/projects/empty/memory/MEMORY.md"
index tiny 3 10
silent "an empty index and a small one"
strict "an empty index"
pass "an empty MEMORY.md exits 0 under bash -e and BASH_ENV set -eu"

fresh_cfg
mkdir -p "$CFG/projects/utf8/memory"
awk -v e="$(printf '\303\251')" 'BEGIN { for (i = 0; i < 600; i++) s = s e; for (j = 0; j < 3; j++) print s }' > "$CFG/projects/utf8/memory/MEMORY.md"
out="$(CLAUDE_CONFIG_DIR="$CFG" LC_ALL=en_US.UTF-8 LANG=en_US.UTF-8 "$HOOK" </dev/null 2>&1)" || fail "exit $? in a UTF-8 locale"
case "$out" in *"utf8 (3 lines, 3603 B)"*) ;; *) fail "multibyte text was not counted in bytes: $out" ;; esac
pass "the byte cap counts bytes, not characters, in a UTF-8 locale"

fresh_cfg
for i in $(seq 1 45); do index "proj$i" 20 50; done
for i in $(seq 1 5); do index "big$i" 40 80; done
run
case "$out" in *"big5 (40 lines, 3200 B)"*) ;; *) fail "the timing fixture does not exercise the over-cap path: $out" ;; esac
median="$(for _ in 1 2 3 4 5; do hook_ms; done | sort -n | sed -n 3p)"
[ "$median" -lt 200 ] || fail "50 indexes took ${median} ms (median of 5), budget 200 ms"
pass "50 indexes in ${median} ms (median of 5), under the 200 ms budget"
