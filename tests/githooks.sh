#!/usr/bin/env bash
# install.sh's git hook wiring and the commit-msg name guard, run in a scratch repo with a
# scratch HOME. Only synthetic terms appear here: the real denylist lives outside the repo.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
REPO="$WORK/repo"
CASES=0
trap 'find "$WORK" -depth -delete' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; CASES=$((CASES + 1)); }

export GIT_CONFIG_GLOBAL="$WORK/gitconfig" GIT_CONFIG_NOSYSTEM=1
mkdir -p "$REPO/skills" "$WORK/home/.claude"
cp -R "$ROOT/install.sh" "$ROOT/rules" "$ROOT/scripts" "$ROOT/hooks" "$ROOT/githooks" "$REPO"
git -C "$REPO" init -q -b main
git -C "$REPO" config user.name test
git -C "$REPO" config user.email test@example.com
git -C "$REPO" add -A && git -C "$REPO" commit -q -m init # --check wants a clean checkout on main
printf 'zebracorp\n' > "$WORK/denylist"

mkdir -p "$WORK/tmp" # scratch TMPDIR: no real agent markers reach the installer
install() { HOME="$WORK/home" TMPDIR="$WORK/tmp" "$REPO/install.sh" --tools=claude --no-scheduler "$@" >/dev/null; }
hooks_path() { git -C "$REPO" config --local --get core.hooksPath || true; }
commit() { env -u CI AI_SKILLS_DENYLIST="$WORK/denylist" GIT_EDITOR=true git -C "$REPO" commit -q --allow-empty "$@"; }
commits() { git -C "$REPO" rev-list --count --all; }

install
[ "$(hooks_path)" = githooks ] || fail "install did not set core.hooksPath to githooks"
[ ! -e "$GIT_CONFIG_GLOBAL" ] || fail "install wrote to the global git config"
install --check
pass "install sets core.hooksPath for this repo only, and --check accepts it"

git -C "$REPO" config --local --unset core.hooksPath
if install --check; then fail "--check passed with core.hooksPath unset"; fi
install --no-githooks
[ -z "$(hooks_path)" ] || fail "--no-githooks set core.hooksPath"
install
[ "$(hooks_path)" = githooks ] || fail "re-running install did not restore core.hooksPath"
pass "--check fails without core.hooksPath, --no-githooks leaves it alone, install restores it"

reject() { # reject WHAT COMMIT-ARGS...: the commit fails, creates nothing and does not print the term
  local what="$1" before out; shift
  before="$(commits)"
  out="$(commit "$@" 2>&1)" && fail "$what: a denylisted term was accepted"
  if printf '%s' "$out" | grep -qi zebracorp; then fail "$what: the hook printed the denylisted term: $out"; fi
  [ "$(commits)" -eq "$before" ] || fail "$what: the rejected commit was created"
}

reject "subject" -m "name the ZebraCorp repo"
pass "a commit message naming a denylisted term is rejected without printing it"

# With -m or -F git keeps "#" lines, so the hook must scan them.
reject "issue-number subject" -m "#12 fix ZebraCorp"
reject "second -m starting with #" -m x -m "# ZebraCorp"
reject "scissors-looking line then a term" -m tidy -m "# ------------------------ >8 ------------------------" -m "zebracorp"
pass "a term on a # line or below a scissors-looking line is rejected when git will store it"

reject "term in an edited message" -e -m "name the ZebraCorp repo"
pass "a term outside the template's comments is still rejected in an editor flow"

commit -m "tidy the installer" || fail "a clean commit message was rejected"
[ "$(commits)" -eq 2 ] || fail "the clean commit was not created (the init commit plus this one)"
pass "a clean commit message passes"

printf 'a line about zebracorp\n' > "$REPO/notes"
git -C "$REPO" add notes
commit -m "add notes"
printf 'a clean line\n' > "$REPO/notes"
git -C "$REPO" add notes
commit -e -v -m "drop the note" || fail "commit -v was rejected for the removed line in its diff"
printf 'tidy\n# zebracorp in a comment\n' > "$WORK/msg"
commit -e -F "$WORK/msg" || fail "a comment line in the message template was rejected"
pass "the template's comments and the diff below the scissors line are not checked"

echo "PASS: githooks ($CASES cases)"
