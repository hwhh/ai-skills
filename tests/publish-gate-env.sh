#!/usr/bin/env bash
# Proves tests/publish-gate.sh ignores the caller's git environment: with GIT_INDEX_FILE and GIT_DIR pointed at
# real-looking targets, neither may be touched.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

printf 'sentinel index bytes\n' > "$WORK/index"
cp "$WORK/index" "$WORK/index.before"
# Fixture setup and inspection run under a cleared environment; only the gate run gets the hostile variables.
git_clean() { env -i PATH="$PATH" LC_ALL=C HOME="$WORK" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null git "$@"; }
git_clean init -q -b main "$WORK/victim"

GIT_INDEX_FILE="$WORK/index" GIT_DIR="$WORK/victim/.git" GIT_WORK_TREE="$WORK/victim" \
  bash "$ROOT/tests/publish-gate.sh" >"$WORK/out" 2>&1 || { cat "$WORK/out" >&2; fail "publish-gate.sh failed under a hostile git environment"; }

cmp -s "$WORK/index" "$WORK/index.before" || fail "publish-gate.sh wrote to the caller's GIT_INDEX_FILE"
commits="$(git_clean -C "$WORK/victim" rev-list --all)" || fail "could not inspect the victim repository"
[ -z "$commits" ] || fail "publish-gate.sh committed into the caller's GIT_DIR"
[ -z "$(ls -A "$WORK/victim" | grep -v '^\.git$' || true)" ] || fail "publish-gate.sh wrote into the caller's GIT_WORK_TREE"
echo "PASS: publish-gate.sh does not touch the caller's git environment"
