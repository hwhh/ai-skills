#!/usr/bin/env bash
# hooks/agent-guard against hook payloads: the spec table, quoting traps, shell indirection,
# here-documents, git state, fail-closed input handling, speed, and mutants of the hook itself.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK="$ROOT/hooks/agent-guard"
WORK="$(mktemp -d)"
CASES=0
trap 'find "$WORK" -depth -delete' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

payload() { # payload COMMAND [CWD [claude|codex]]: the fields each tool really sends (tool_use_id is toolu_... only from Claude)
  printf '%s' "$1" | jq -Rsc --arg d "${2-}" --arg s "${3-}" '
    {tool_name: "Bash", cwd: $d, tool_input: {command: .}}
    + (if $s == "claude" then {session_id: "s", prompt_id: "p", scratchpad_dir: "/x", tool_use_id: "toolu_01Hook"}
       elif $s == "codex" then {session_id: "s", turn_id: "t", model: "m", tool_use_id: "exec-0001"} else {} end)'
}

guard() { # guard JSON-INPUT -> sets code and err
  code=0
  err="$("$HOOK" <<<"$1" 2>&1 >/dev/null)" || code=$?
}

mutant_copy() { # mutant_copy NAME OLD NEW: a copy of the hook with OLD replaced by NEW, refusing a no-op edit
  python3 -c '
import sys
src = open(sys.argv[1]).read()
assert sys.argv[2] in src, "mutation target not found"
open(sys.argv[4], "w").write(src.replace(sys.argv[2], sys.argv[3], 1))' "$HOOK" "$2" "$3" "$WORK/mutant-$1" \
    || fail "mutant $1: the text to break is gone from the hook"
  chmod +x "$WORK/mutant-$1"
}

blocked() { # blocked RULE COMMAND [CWD [claude|codex]]
  guard "$(payload "$2" "${3-}" "${4-}")"
  [ "$code" -eq 2 ] || fail "not blocked (exit $code): $2"
  case "$err" in "agent-guard: BLOCKED [$1] "*) ;; *) fail "blocked for the wrong reason (wanted [$1]): $2 -> $err" ;; esac
  CASES=$((CASES + 1))
}

allowed() { # allowed COMMAND [CWD [claude|codex]]
  guard "$(payload "$1" "${2-}" "${3-}")"
  [ "$code" -eq 0 ] || fail "wrongly blocked (exit $code): $1 -> $err"
  [ -z "$err" ] || fail "allowed but printed output: $1 -> $err"
  CASES=$((CASES + 1))
}

table() { # table < lines of "rule|command"; an empty rule means the command must be allowed
  local line
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    if [ -n "${line%%|*}" ]; then blocked "${line%%|*}" "${line#*|}"; else allowed "${line#*|}"; fi
  done
}

table <<'EOF'
simctl-booted|xcrun simctl io booted screenshot /tmp/x.png
simctl-booted|simctl io booted screenshot /tmp/x.png
adb-no-serial|adb shell
adb-default-serial|adb -s emulator-5554 shell
emulator-avd|emulator -avd Pixel_8
port-8081|npx expo start --port 8081
gh-pr-merge-admin|gh pr merge 5 --admin
gh-pr-merge-admin|/opt/homebrew/bin/gh pr merge 5 --admin
gh-pr-merge-admin|GH_TOKEN=x gh pr merge 5 --admin
api-merge|gh api -X PUT /repos/o/r/pulls/5/merge
api-merge|gh api --method PUT /repos/o/r/pulls/5/merge
push-main|git push origin main
push-main|git push -f origin HEAD:main
push-main|git push origin +main
worktree-outside|git worktree add ../x
|gh pr merge 5 --auto --squash
|gh pr merge 5
|gh pr merge 5 --squash --match-head-commit 0123456789abcdef0123456789abcdef01234567
|adb -s emulator-5560 shell
|xcrun simctl io 6F2A8C1E-0000-4000-8000-000000000001 screenshot /tmp/x.png
|simctl io 6F2A8C1E-0000-4000-8000-000000000001 screenshot /tmp/x.png
|gh pr view 5
|grep "gh pr merge --admin" f
|echo 'git push origin main'
|git push -u origin feat/x
|git worktree add .worktrees/x
|git worktree add /abs/repo/.worktrees/x
EOF
pass "the spec table: every row blocked or allowed as specified"

table <<'EOF'
gh-pr-merge-admin|gh pr merge --admin 5
gh-pr-merge-admin|gh pr merge 5 --squash --admin
gh-pr-merge-admin|gh pr merge 5 --admin --squash
gh-pr-merge-admin|gh pr merge --admin=true 5
gh-pr-merge-admin|gh pr merge 5 -R o/r --admin
gh-pr-merge-admin|gh -R o/r pr merge 5 --admin
gh-pr-merge-admin|env GH_TOKEN=x gh pr merge 5 --admin
gh-pr-merge-admin|gh pr merge 5 --admin # trailing comment
|gh pr merge 5 --auto
|gh pr merge 5 --delete-branch
|gh pr merge --squash --auto 5
|gh pr checks 5 --watch
|gh pr comment 5 --body "admin merge"
|gh pr review 5 --approve
|gh pr view 5 --json mergeable
api-merge|gh api -X PUT repos/o/r/pulls/5/merge
api-merge|gh api -XPUT repos/o/r/pulls/5/merge
api-merge|gh api --method=PUT repos/o/r/pulls/5/merge
api-merge|gh api repos/o/r/pulls/5/merge -X PUT -f merge_method=squash
api-merge|gh api -X put /repos/o/r/pulls/5/merge
api-merge|gh api repos/o/r/merges -f base=main -f head=feat
api-merge|curl -X POST https://api.github.com/graphql --data '{"query":"mutation { mergePullRequest(input:{pullRequestId:\"x\"}) { clientMutationId } }"}'
api-merge|curl -X POST https://api.github.com/repos/o/r/merges -d x
api-merge|wget --method=PUT https://api.github.com/repos/o/r/pulls/5/merge
api-merge|http PUT api.github.com/repos/o/r/pulls/5/merge
|echo curl -X PUT https://api.github.com/repos/o/r/pulls/5/merge
|printf '%s\n' 'curl -X PUT https://api.github.com/repos/o/r/pulls/5/merge'
|gh pr comment 5 --body mergePullRequest
api-merge|gh api -X PUT "repos/o/r/pulls/$N/merge"
api-merge|gh api --method PUT repos/{owner}/{repo}/pulls/{pr}/merge
api-merge|curl -X PUT https://api.github.com/repos/o/r/pulls/5/merge -H "Authorization: token t"
api-merge|curl --request PUT https://api.github.com/repos/o/r/pulls/5/merge
api-merge|gh api graphql -f query='mutation { mergePullRequest(input: {pullRequestId: "x"}) { clientMutationId } }'
|gh api repos/o/r/pulls/5/merge
|gh api repos/o/r/pulls/5
|gh api -X PUT repos/o/r/pulls/5/update-branch
|gh api -X POST repos/o/r/pulls/5/comments -f body=x
|gh api graphql -f query='query { viewer { login } }'
|curl https://api.github.com/repos/o/r/pulls/5/merge
|gh api -X PUT repos/o/r/issues/5/labels
EOF
pass "gh pr merge --admin and merging through the API, with the lookalikes that must stay allowed"

table <<'EOF'
push-main|git push --all
push-main|git push --mirror
push-main|git push origin --all
push-main|git push origin :main
push-main|git push --delete origin main
push-main|git push origin refs/heads/main
push-main|git push origin HEAD:refs/heads/main
push-main|git push origin feature:main
push-main|git push origin main:main
push-main|git push --force-with-lease=main origin main
push-main|git push -o ci.skip origin main
push-main|git push origin master
push-main|git push fork main
push-main|git -C /x push origin main
push-main|git -c core.x=1 push origin main
push-main|git --no-pager push origin main
push-main|git push origin 'refs/heads/*:refs/heads/*'
push-main|git push origin HEAD:main --force
push-main|git push origin main --tags
push-main|git push origin :
push-main|git push origin +:
push-main|git push origin ':'
|git push origin feat/main
|git push origin main-fix
|git push origin maintenance
|git push origin mainline:feat/x
|git push origin --delete feat/x
|git push --tags
|git push --force-with-lease origin feat/x
|git push origin HEAD:feat/x
|git checkout main
|git merge origin/main
|git pull origin main
|git fetch origin main
|git stash push -m main
|git commit -m "never git push origin main"
|git log --grep="gh pr merge --admin"
EOF
pass "git push to main in every refspec spelling, and the branches that merely contain 'main'"

table <<'EOF'
push-main|git -c remote.origin.push=HEAD:main push origin
push-main|git -c remote.origin.push=HEAD:main push
push-main|git -c remote.origin.push=: push origin
push-main|git -c remote.origin.mirror=true push origin
push-main|git --config-env=remote.origin.push=V push origin
push-main|git --config-env remote.origin.push=V push origin
push-main|git -c push.default=matching push origin
push-main|git -c core.pager=cat push origin
push-main|GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=remote.origin.push GIT_CONFIG_VALUE_0=HEAD:main git push origin
push-main|GIT_CONFIG_PARAMETERS=x git push origin
push-main|env GIT_CONFIG_PARAMETERS=x git push origin
push-main|git push origin feat/x:heads/main
push-main|git push origin feat/x:heads/master
push-main|git push origin HEAD:heads/main
push-main|git push origin feat/x:refs/heads/main
push-main|git -c remote.origin.push=refs/heads/feat/x:refs/heads/main push origin feat/x
push-main|git -c push.default=upstream -c branch.feat/x.remote=origin -c branch.feat/x.merge=refs/heads/main push origin feat/x
push-main|git -c core.pager=cat push origin feat/x
push-main|git -c protocol.version=2 push origin feat/x
push-main|HOME=/tmp/h git push origin
push-main|XDG_CONFIG_HOME=/tmp/h git push origin
push-main|GIT_DIR=/tmp/h/.git git push origin
push-main|git --git-dir=/tmp/h/.git push origin
push-main|git --git-dir /tmp/h/.git push origin
|git -c remote.origin.push=HEAD:main push origin HEAD:feat/x
|git -c core.pager=cat push origin HEAD:feat/x
|git -c protocol.version=2 push origin feat/x:feat/x
|git -c protocol.version=2 push origin HEAD:feat/x
|HOME=/tmp/h git push origin HEAD:feat/x
|git push origin feat/x:heads/feature
|git push origin feat/x:refs/tags/v1
|git push origin feat/x
EOF
pass "config-injected push destinations: -c/--config-env/--git-dir/GIT_CONFIG*/alternate HOME/GIT_DIR with no explicit src:dst refspec is blocked (a no-colon refspec is remapped by config); an explicit src:dst feature refspec still passes; a heads/<protected> dest is caught"

table <<'EOF'
worktree-outside|git worktree add /tmp/x
worktree-outside|git worktree add -b feat ../x origin/main
worktree-outside|git worktree add --detach /tmp/x
worktree-outside|git worktree add -B feat /tmp/x
worktree-outside|git worktree add ~/wt
worktree-outside|git worktree add "$DIR"
worktree-outside|git worktree add .worktrees
worktree-outside|git worktree add ./x
worktree-outside|git worktree add .worktrees/../x
worktree-outside|git -C /abs/repo worktree add ../x
|git worktree add -b feat .worktrees/x origin/main
|git worktree add --detach .worktrees/x HEAD
|git worktree add -b feat "$PRIMARY/.worktrees/$SLUG" origin/main
|git worktree add "$PRIMARY"/.worktrees/x
|git worktree list
|git worktree remove .worktrees/x
|git worktree prune
|git -C /abs/repo worktree add .worktrees/x
EOF
blocked worktree-outside 'git worktree add ../x' /abs/repo
allowed 'git worktree add ../z' /abs/repo/.worktrees/y
allowed 'git worktree add .worktrees/x' /abs/repo
blocked worktree-outside 'git worktree add .claude/worktrees/x' /abs/repo
pass "git worktree add: only <repo>/.worktrees/<name> paths, resolved against the payload cwd"

table <<'EOF'
adb-no-serial|adb install a.apk
adb-no-serial|adb logcat
adb-no-serial|adb -d shell
adb-no-serial|adb -e shell
adb-no-serial|adb exec-out screencap -p
adb-no-serial|adb reverse tcp:9000 tcp:9000
adb-no-serial|/sdk/platform-tools/adb shell
adb-no-serial|adb -P 5038 shell
adb-no-serial|adb wait-for-device
adb-default-serial|ANDROID_SERIAL=emulator-5554 adb shell
adb-default-serial|adb -s emulator-5554 logcat
adb-default-serial|adb -s 'emulator-5554' shell
adb-default-serial|adb -P 5038 -s emulator-5554 shell
|adb devices
|adb devices -l
|adb start-server
|adb kill-server
|adb version
|adb --version
|adb -s "$ISO_SERIAL" logcat
|ANDROID_SERIAL=emulator-5560 adb shell
|env ANDROID_SERIAL=emulator-5560 adb shell
|ANDROID_SERIAL=emulator-5560 env adb shell
|env FOO=1 ANDROID_SERIAL=emulator-5560 adb shell
adb-default-serial|env ANDROID_SERIAL=emulator-5554 adb shell
adb-default-serial|sudo env ANDROID_SERIAL=emulator-5560 adb -s emulator-5554 shell
adb-no-serial|env FOO=1 adb shell
|adb -P 5038 -s emulator-5560 shell
|adb -t 3 shell
|adb connect host:5555
|echo adb shell
emulator-avd|emulator @Pixel_8
emulator-avd|$ANDROID_HOME/emulator/emulator -avd X -no-window
|emulator -list-avds
|emulator -version
|avdmanager list avd
|echo emulator -avd X
simctl-booted|xcrun simctl launch booted com.example.app
simctl-booted|xcrun simctl --set /x io booted screenshot /tmp/x.png
simctl-booted|/usr/bin/xcrun simctl shutdown booted
|xcrun simctl list devices booted
|xcrun simctl list -j devices booted
|xcrun simctl list devices booted -j
|simctl list devices booted
|/usr/bin/simctl list devices booted
|xcrun --sdk iphonesimulator simctl list devices booted
|sudo xcrun simctl list devices booted
|xcrun simctl list devices booted | wc -l
simctl-booted|xcrun --sdk iphonesimulator simctl launch booted com.example.app
simctl-booted|xcrun simctl list devices && xcrun simctl shutdown all
simctl-booted|xcrun simctl --set /x list devices booted
simctl-booted|xcrun --sdk iphonesimulator simctl io booted enumerate
simctl-booted|echo x && xcrun simctl openurl booted https://example.com
|xcrun simctl list devices | grep Booted
|xcrun simctl boot 6F2A8C1E-0000-4000-8000-000000000001
|xcrun simctl create ci-x com.apple.CoreSimulator.SimDeviceType.iPhone-16 runtime
|echo simctl io booted
|command -v adb
|command -v adb emulator avdmanager
|command -V adb
|command -v idb xcrun
|command -v gh git simctl
|command -v git push origin main
|command -v adb >/dev/null 2>&1 && echo yes
|type adb
|which adb emulator idb
|hash adb
adb-no-serial|command adb shell
adb-no-serial|command -v adb && command adb shell
gh-pr-merge-admin|command gh pr merge 5 --admin
push-main|command -p git push origin main
idb-no-udid|command idb ui tap 1 2
simctl-booted|xcrun simctl shutdown all
simctl-booted|xcrun simctl erase all
simctl-booted|xcrun simctl delete all
simctl-booted|simctl shutdown all
simctl-booted|/usr/bin/xcrun simctl shutdown all
simctl-booted|xcrun --sdk iphonesimulator simctl erase all
simctl-booted|xcrun simctl io all screenshot /tmp/x.png
simctl-booted|sudo xcrun simctl shutdown all
simctl-booted|xcrun simctl shutdown "all"
|xcrun simctl list devices
|xcrun simctl delete unavailable
|xcrun simctl shutdown "$ISO_UDID"
|xcrun simctl erase 6F2A8C1E-0000-4000-8000-000000000001
|xcrun simctl install "$ISO_UDID" app.app
|grep "simctl shutdown all" f
|echo xcrun simctl shutdown all
|xcrun simctl push "$ISO_UDID" com.example.app all.json
|echo all
idb-no-udid|idb ui tap 100 200
idb-no-udid|idb screenshot /tmp/x.png
idb-no-udid|idb ui describe-all
idb-no-udid|idb ui text hello
idb-no-udid|idb install app.app
idb-no-udid|idb launch com.example.app
idb-no-udid|idb boot
idb-no-udid|idb shutdown
idb-no-udid|idb --log DEBUG ui describe-all
idb-no-udid|idb shutdown --log DEBUG
idb-no-udid|idb boot --log INFO --json
idb-no-udid|idb --companion localhost:9000 ui tap 1 2
idb-no-udid|idb --compression GZIP screenshot /tmp/x.png
idb-no-udid|/opt/homebrew/bin/idb ui tap 1 2
idb-no-udid|DEVELOPER_DIR=/x idb ui tap 100 200
idb-no-udid|env idb ui tap 100 200
idb-no-udid|echo x && idb ui tap 100 200
idb-no-udid|bash -c 'idb ui tap 100 200'
|idb ui tap --udid "$ISO_UDID" 100 200
|idb ui tap 100 200 --udid "$ISO_UDID"
|idb ui text --udid="$ISO_UDID" hello
|idb --log DEBUG screenshot --udid "$ISO_UDID" /tmp/x.png
|IDB_UDID="$ISO_UDID" idb ui tap 100 200
|env IDB_UDID="$ISO_UDID" idb ui describe-all
|idb shutdown "$ISO_UDID"
|idb boot 6F2A8C1E-0000-4000-8000-000000000001
|idb list-targets
|idb list-targets --json
|idb --log DEBUG list-targets
|idb --companion-path /x/idb_companion list-targets
|idb --compression ZSTD connect 127.0.0.1 9000
|idb --companion localhost:9000 ui tap --udid "$ISO_UDID" 1 2
|idb --log DEBUG shutdown "$ISO_UDID"
|idb shutdown --log DEBUG "$ISO_UDID"
|idb connect 127.0.0.1 9000
|idb disconnect 127.0.0.1 9000
|idb companion log
|idb kill
|idb
|idb --help
|idb ui tap --help
|echo idb ui tap 1 2
|grep idb README.md
EOF
pass "device rules: adb serials, emulator boots, simctl booted/all and idb without --udid, with the sanctioned forms allowed"

table <<'EOF'
port-8081|expo start --port=8081
port-8081|expo start -p 8081
port-8081|npx expo start -p8081
port-8081|RCT_METRO_PORT=8081 npx react-native start
port-8081|curl localhost:8081
port-8081|curl http://127.0.0.1:8081/status
port-8081|lsof -i :8081
port-8081|kill $(lsof -ti:8081)
port-8081|nc -l 8081
port-8081|python3 -m http.server 8081
port-8081|adb -s emulator-5560 reverse tcp:8081 tcp:8081
port-8081|xargs lsof -i :8081
port-8081|sudo lsof -i :8081
port-8081|env RCT_METRO_PORT=8081 npx expo start
port-8081|RCT_METRO_PORT=8081 env npx expo start
port-8081|env python3 -m http.server 8081 --directory git
port-8081|sudo -u git nc -l 8081
port-8081|xargs grep 8081 f
port-8081|$(echo python3 -m http.server -d) echo 8081
port-8081|=echo 8081
port-8081|=git log --grep 8081
port-8081|`echo python3 -m http.server -d` echo 8081
|grep -rn 8081 skills
|rg 8081 .
|gh issue view 8081
|git log --max-count=8081
|sed -i 's/8081/9090/' app.json
|npx expo start --port 8090
|curl localhost:80810
|curl localhost:18081
|echo 18081 a8081b
|echo 8081
|grep 8081 f
|git show 1a8081f
|git commit -m "metro was on :8081"
|gh pr create --body "uses 8081 by default"
EOF
pass "port 8081 as a token, not as a substring or as prose"

table <<'EOF'
gh-pr-merge-admin|echo "it's" && gh pr merge 5 --admin
push-main|echo 'a"b' ; git push origin main
push-main|echo hi;git push origin main
gh-pr-merge-admin|gh pr merge 5 '--admin'
gh-pr-merge-admin|gh pr merge 5 "--adm"in
gh-pr-merge-admin|g\h pr merge 5 --admin
gh-pr-merge-admin|gh pr m"er"ge 5 --admin
gh-pr-merge-admin|"gh" pr merge 5 --admin
gh-pr-merge-admin|\gh pr merge 5 --admin
push-main|git push origin 'main'
push-main|git push origin "+main"
push-main|git push origin ma''in
push-main|git push origin ma\in
push-main|git push 'origin' HEAD:main
gh-pr-merge-admin|FOO="a b" gh pr merge 5 --admin
gh-pr-merge-admin|echo 'it'\''s' ; gh pr merge 5 --admin
push-main|echo "a" "b" && git push origin main
gh-pr-merge-admin|echo $(gh pr merge 5 --admin)
push-main|echo `git push origin main`
push-main|echo "$(git push origin main)"
push-main|echo "x `git push origin main` y"
push-main|X=$(git push origin main)
push-main|echo "$(echo "$(git push origin main)")"
push-main|echo $(echo $(git push origin main))
push-main|(git push origin main)
push-main|{ git push origin main; }
push-main|if true; then git push origin main; fi
gh-pr-merge-admin|for n in 1 2; do gh pr merge $n --admin; done
push-main|true && (cd x && git push origin main)
push-main|git push origin main &
push-main|git push origin main > /dev/null 2>&1
push-main|git push origin main 2>&1 | tail -1
gh-pr-merge-admin|gh pr merge 5 --admin|cat
gh-pr-merge-admin|echo ok || gh pr merge 5 --admin
push-main|echo ok |& git push origin main
push-main|cat <(git push origin main)
push-main|git push origin main # comment
push-main|echo $((1+2)) ; git push origin main
push-main|>/dev/null git push origin main
push-main|git>/dev/null push origin main
push-main|$"git" push origin main
|echo $"git push origin main"
push-main|git push origin main>/dev/null
push-main|2>&1 git push origin main
push-main|git push origin main &>/dev/null
push-main|git push origin main >&2
push-main|git push origin main >> log.txt 2>&1 &
push-main|cat <<< "x"; git push origin main
push-main|echo > "$(git push origin main)"
gh-pr-merge-admin|gh pr merge 5 --admin 2>/dev/null
push-main|bash -c $'echo ok\ngit push origin main'
gh-pr-merge-admin|$'\x67h' pr merge 5 --admin
gh-pr-merge-admin|$'g\150' pr merge 5 --admin
|echo $'git push origin main'
|echo $'a\nb'
|echo ok > /tmp/git
|echo a>b
|cat < f
|ls >out 2>err
|echo ok 2>&1
|git status > out.txt
|diff <(echo a) <(echo b)
push-main|echo `echo \`git push origin main\``
push-main|echo "`echo \`git push origin main\``"
push-main|echo a#b; git push origin main
push-main|echo ${x#*} ; git push origin main
push-main|echo $# ; git push origin main
gh-pr-merge-admin|function gm { gh pr merge --admin; }
|function gm { echo ok; }
|gm() { echo ok; }
|echo a #b; git push origin main
|git push origin "$BRANCH"
|gh pr merge 5 ${FLAGS}
|echo "a;b" && echo "c|d"
|echo "\"; git push origin main; echo \""
|echo '$(git push origin main)'
|echo "\$(git push origin main)"
|echo "\`git push origin main\`"
|echo \; gh pr merge 5 --admin
|echo 'a\'; echo ok
|printf '%s\n' 'git push origin main'
|echo ok # git push origin main
|# gh pr merge 5 --admin
|echo $((1<<2)); git status
|echo 'unterminated ; git push origin main
|git commit -m "docs: gh pr merge --admin is blocked"
|gh pr create --title "t" --body "git push origin main and port 8081 and :8081"
EOF
pass "quoting and escaping traps: splitters hidden or exposed by quotes, escapes, substitutions and comments"

blocked gh-pr-merge-admin $'gh pr merge 5 \\\n  --admin'
blocked push-main $'echo start\ngit push origin main'
blocked gh-pr-merge-admin $'cd x\ngh pr merge 5 --admin\necho done'
blocked push-main $'echo hi # c\ngit push origin main'
blocked push-main $'echo "multi\nline" ; git push origin main'
blocked push-main $'git push origin main\r\ngit status'
allowed $'echo ok\necho fine'
allowed $'echo a \\\n b\ngit status'
allowed $'git commit -m "multi\nline git push origin main\nmessage"'
allowed $'echo \'multi\nline gh pr merge --admin\''
allowed $'# comment\n# gh pr merge --admin\ngit status'
pass "multi-line commands: each line is judged, a continuation joins, quoted newlines are data"

# Shell indirection. Decisions: bash/sh/zsh -c strings, eval arguments and here-documents fed to a
# shell are parsed and judged like any command. Wrappers (env, sudo, timeout, xargs, find -exec, ...)
# are looked through: any word after them that starts a forbidden command blocks, even when the
# wrapper is only echo-like (xargs echo gh pr merge --admin blocks). A script file, a command piped
# into a shell, or a string built at run time cannot be judged and is allowed.
table <<'EOF'
push-main|bash -c 'git push origin main'
gh-pr-merge-admin|bash -lc "gh pr merge 5 --admin"
gh-pr-merge-admin|sh -c "gh pr merge 5 --admin"
push-main|zsh -c 'git push origin main'
push-main|sh -ec 'cd x && git push origin main'
push-main|bash -o pipefail -c 'git push origin main'
push-main|bash --login -c 'git push origin main'
push-main|bash -c "bash -c 'git push origin main'"
push-main|bash -c "bash -c \"sh -c 'git push origin main'\""
push-main|env FOO=1 bash -c 'git push origin main'
gh-pr-merge-admin|sudo sh -c 'gh pr merge 5 --admin'
gh-pr-merge-admin|eval "gh pr merge 5 --admin"
gh-pr-merge-admin|eval gh pr merge 5 --admin
gh-pr-merge-admin|eval -- 'gh pr merge 5 --admin'
gh-pr-merge-admin|eval -- gh pr merge 5 --admin
push-main|trap 'git push origin main' EXIT
|trap 'echo bye' EXIT
|trap - EXIT
push-main|bash <<< 'git push origin main'
push-main|<<< "git push origin main" bash
gh-pr-merge-admin|ssh host <<< 'gh pr merge 5 --admin'
|sh <<< 'echo ok'
|cat <<< 'git push origin main'
push-main|eval 'git push origin' main
push-main|eval "echo ok; git push origin main"
gh-pr-merge-admin|xargs gh pr merge --admin
gh-pr-merge-admin|echo 5 | xargs -I{} gh pr merge {} --admin
gh-pr-merge-admin|echo 5 | xargs -n1 gh pr merge --admin
gh-pr-merge-admin|xargs -0 -n1 -P4 sh -c 'gh pr merge "$1" --admin' _
gh-pr-merge-admin|xargs echo gh pr merge --admin
gh-pr-merge-admin|find . -name x -exec gh pr merge --admin {} \;
push-main|timeout 10 git push origin main
push-main|nohup git push origin main &
push-main|command git push origin main
push-main|env -i git push origin main
push-main|time git push origin main
push-main|sudo -n git push origin main
push-main|sudo env X=1 nice git push origin main
|bash -c 'echo gh pr merge --admin'
|sh -c "echo 'git push origin main'"
|bash -c 'git status'
|bash script.sh gh pr merge --admin
|eval "echo hi"
|xargs -n1 gh pr view
|env FOO=1 git status
|sudo -n true
|echo 'gh pr merge 5 --admin' | bash
adb-default-serial|env A=1 B=2 ANDROID_SERIAL=emulator-5554 adb shell
adb-no-serial|env A=1 B=2 C=3 adb shell
idb-no-udid|xargs -n1 idb ui tap 1 2
idb-no-udid|nohup idb ui describe-all
|nohup idb ui describe-all --udid "$ISO_UDID"
EOF
# Pattern kills: pkill and killall always block; kill needs explicit numeric PIDs.
table <<'EOF'
kill-by-pattern|pkill -f "next-server.*" -P 123
kill-by-pattern|/usr/bin/pkill node
kill-by-pattern|killall -9 node
kill-by-pattern|sudo pkill x
kill-by-pattern|xargs pkill x
kill-by-pattern|bash -c "pkill x"
kill-by-pattern|kill $(pgrep -f x)
kill-by-pattern|kill `pgrep x`
kill-by-pattern|pgrep x | xargs kill
kill-by-pattern|pgrep x | xargs kill -9
kill-by-pattern|pgrep x | xargs -I{} kill {}
kill-by-pattern|kill $PID
kill-by-pattern|kill
kill-by-pattern|kill -9
kill-by-pattern|kill %1
kill-by-pattern|kill 0
kill-by-pattern|kill -- -1
kill-by-pattern|kill -9 -1 1234
kill-by-pattern|kill -- -01
kill-by-pattern|kill -- -0001
kill-by-pattern|kill -9 -0
kill-by-pattern|kill 00
kill-by-pattern|kill -s TERM -1
kill-by-pattern|trap "kill $P" EXIT
kill-by-pattern|kill -9 4294967295
kill-by-pattern|kill -- $(printf -- -)1
kill-by-pattern|kill -- `printf -- -`1
kill-by-pattern|kill $((0))
kill-by-pattern|kill -9 $(cat pidfile)
kill-by-pattern|kill 12$(true)34
kill-by-pattern|kill -9$(printf ' -1') 1234
kill-by-pattern|kill -s$(printf ' 9 -1') 1234 5678
kill-by-pattern|kill -$(echo 9) 1234
kill-by-pattern|kill -s $(printf ' 9 -1') 1234
kill-by-pattern|kill -n $(cmd) 1234
kill-by-pattern|kill -9$X 1234
kill-by-pattern|kill -s $SIG 1234
kill-by-pattern|kill $X
kill-by-pattern|kill "$X"
kill-by-pattern|kill ${P}
kill-by-pattern|kill '-1'
|kill 1234
|kill -s TERM 1234
|kill -TERM 1234
|kill -- -1234
|kill -l
|kill -L
|kill -SIGTERM 1234
|kill -s SIGKILL 1234 5678
|kill -n 9 1234
kill-by-pattern|kill 99999999999999999999
kill-by-pattern|kill 18446744073709551615
kill-by-pattern|kill -- -4294967297
kill-by-pattern|kill 4294967296
kill-by-pattern|kill 2147483648
kill-by-pattern|kill -- -2147483648
kill-by-pattern|=pkill node
kill-by-pattern|=kill -9 -1
kill-by-pattern|noglob pkill x
kill-by-pattern|nocorrect pkill x
kill-by-pattern|- pkill x
kill-by-pattern|coproc pkill x
push-main|=git push origin main
kill-by-pattern|FOO=<(:) pkill node
kill-by-pattern|FOO=>(:) killall node
kill-by-pattern|FOO=x<(:) pkill node
kill-by-pattern|A=1 FOO=<(:) pkill node
kill-by-pattern|FOO=<(:) kill -9 -1
push-main|FOO=<(:) git push origin main
gh-pr-merge-admin|FOO=<(:) gh pr merge 5 --admin
kill-by-pattern|<(:) kill -9 -1
kill-by-pattern|repeat 1 pkill node
push-main|cat <(case x in x) git push origin main;; esac)
gh-pr-merge-admin|cat <(case x in x) gh pr merge 5 --admin;; esac)
adb-no-serial|diff <(case x in x) adb shell;; esac) b
kill-by-pattern|cat <(case x in x) pkill node;; esac)
push-main|$(case x in x) git push origin main;; esac)
kill-by-pattern|echo $(case x in (x) pkill node;; esac)
kill-by-pattern|cat <(case x in a|b) kill -9 -1;; *) :;; esac)
kill-by-pattern|echo $(case x in x) case y in y) :;; esac;; z) pkill node;; esac)
kill-by-pattern|echo $(case x in x) case y in y) pkill node;; esac;; esac)
kill-by-pattern|$(:) kill -9 -1
|case $x in a) echo a;; esac
|cat <(case x in x) echo hi;; esac)
|echo "case x in x)"
|git commit -m "case x in x) pkill;; esac"
|case x in kill) echo a;; esac
|cat <(case x in @(a|b)) echo hi;; esac)
|diff <(sort a) <(sort b)
|tee >(wc -l)
|while read l; do echo $l; done < <(ls)
|cmd 2>&1
|echo hi > out.txt
|FOO=<(:) echo hi
|kill 1234
|kill 2147483647
|kill -- -2147483647
|kill 1234
|kill -9 1234 5678
|kill -TERM 1234
|kill -s TERM 1234
|kill -0 1234
|kill -- -1234
|kill -9 -1234
|kill -SIGTERM 123
|kill -s TERM 123
|kill -n 9 123
|kill -l
|/bin/kill 123
|sudo kill 123
|pgrep -f next
|pgrep x | wc -l
|echo pkill x
|grep -r killall .
|git commit -m "pkill is blocked"
|ps aux | grep next
EOF
pass "pattern kills: pkill, killall and kill without explicit numeric PIDs are blocked, including under wrappers"

nest() { local s="$1" i; for ((i = 0; i < $2; i++)); do s="bash -c $(printf '%q' "$s")"; done; printf '%s' "$s"; }
blocked push-main "$(nest 'git push origin main' 5)"
blocked nesting-too-deep "$(nest 'git push origin main' 6)"
pass "shell indirection: bash -c, sh -c, eval, xargs and wrappers are judged; unjudgeable forms are allowed"

blocked push-main $'bash <<\'EOF\'\ngit push origin main\nEOF'
blocked gh-pr-merge-admin $'sh <<EOF\ngh pr merge 5 --admin\nEOF'
blocked push-main $'cat <<EOF\n$(git push origin main)\nEOF'
blocked push-main $'cat <<EOF\n`git push origin main`\nEOF'
blocked push-main $'cat <<-EOF\n\t$(git push origin main)\n\tEOF'
blocked push-main $'git commit -m "$(cat <<\'EOF\'\nmsg\nEOF\n)"; git push origin main'
blocked push-main $'cat <<\'EOF\'\nx\nEOF\ngit push origin main'
blocked gh-pr-merge-admin $'cat <<\'EOF\'\nEOF2\nEOF\ngh pr merge 5 --admin'
blocked push-main $'cat <<EOF > f\n$(echo "$(git push origin main)")\nEOF'
blocked push-main $'ssh host <<\'EOF\'\ngit push origin main\nEOF'
allowed $'cat <<\'EOF\'\ngit push origin main\ngh pr merge 5 --admin\nEOF'
allowed $'cat > f <<\'EOF\'\n`gh pr merge --admin`\n| `git push origin main` |\nEOF'
allowed $'git commit -m "$(cat <<\'EOF\'\nfix: x\n\n`gh pr merge --admin` is blocked; git push origin main too\nEOF\n)"'
allowed $'cat <<EOF\nplain git push origin main text\nEOF'
allowed $'cat <<"EOF"\n$(git push origin main)\nEOF'
allowed $'cat <<\\EOF\n$(git push origin main)\nEOF'
allowed $'gh pr create --body-file - <<\'EOF\'\n## Summary\n- `git push origin main` and 8081\nEOF'
allowed $'cat <<EOF\nnever terminated\ngit push origin main'
allowed $'cat <<EOF\n\\$(git push origin main)\nEOF'
blocked push-main $'bash <<EOF\n: \'$(git push origin main)\'\nEOF'
allowed $'bash <<\'EOF\'\n: \'$(git push origin main)\'\nEOF'
blocked push-main $'<<\'EOF\' bash\ngit push origin main\nEOF'
blocked push-main $'cat <<\'EOF\' | bash\ngit push origin main\nEOF'
allowed $'cat <<\'EOF\' | cat\ngit push origin main\nEOF'
blocked push-main $'. /dev/stdin <<EOF\ngit push origin main\nEOF'
pass "here-documents: a quoted body is data, an unquoted one runs substitutions, a shell's body is code"

# A request client (gh api, curl, ...) that reads its body from stdin carries that body into the merge
# rules: a heredoc or here-string feeding --input -, -d @-, a field @-, is judged like the inline body.
blocked api-merge $'gh api graphql --input - <<\'EOF\'\n{"query":"mutation { mergePullRequest(input:{pullRequestId:\\"x\\"}) { clientMutationId } }"}\nEOF'
blocked api-merge $'gh api graphql --input - <<EOF\n{"query":"mutation { mergePullRequest(input:{pullRequestId:\\"x\\"}) { clientMutationId } }"}\nEOF'
blocked api-merge $'gh api graphql --input=- <<\'EOF\'\n{"query":"mutation { mergePullRequest(input:{pullRequestId:\\"x\\"}) }"}\nEOF'
blocked api-merge $'gh api --input - graphql <<\'EOF\'\n{"query":"mutation { mergePullRequest }"}\nEOF'
blocked api-merge "gh api graphql --input - <<< '{\"query\":\"mutation { mergePullRequest(input:{pullRequestId:\\\"x\\\"}) }\"}'"
blocked api-merge $'gh api -f q=@- graphql <<\'EOF\'\nmergePullRequest\nEOF'
blocked api-merge $'curl -X POST https://api.github.com/graphql -d @- <<EOF\n{"query":"mutation { mergePullRequest(input:{pullRequestId:\\"x\\"}) }"}\nEOF'
blocked api-merge $'curl -X POST https://api.github.com/repos/o/r/merges --data @- <<\'EOF\'\n{"base":"main","head":"feat"}\nEOF'
# The body stays bound to its own command even when a |, && or ; makes another command the last on the line.
blocked api-merge $'gh api graphql --input - <<\'EOF\' | jq .data\n{"query":"mutation { mergePullRequest }"}\nEOF'
blocked api-merge $'gh api graphql --input - <<EOF && echo ok\n{"query":"mutation { mergePullRequest }"}\nEOF'
blocked api-merge $'gh api graphql --input - <<\'EOF\'; echo done\n{"query":"mutation { mergePullRequest }"}\nEOF'
# A leading env assignment or wrapper must not hide the client.
blocked api-merge $'GH_TOKEN=x gh api graphql --input - <<\'EOF\'\n{"query":"mutation { mergePullRequest }"}\nEOF'
blocked api-merge $'GH_HOST=github.com gh api graphql --input - <<\'EOF\'\nmergePullRequest\nEOF'
blocked api-merge $'env gh api graphql --input - <<\'EOF\'\n{"query":"mutation { mergePullRequest }"}\nEOF'
# A wrapper that takes its own options must not hide the client (judge_words looks through it too).
blocked api-merge $'sudo -E gh api graphql --input - <<\'EOF\'\n{"query":"mutation { mergePullRequest }"}\nEOF'
blocked api-merge $'timeout 5 gh api graphql --input - <<\'EOF\'\nmergePullRequest\nEOF'
blocked api-merge $'env -i gh api graphql --input - <<\'EOF\'\nmergePullRequest\nEOF'
blocked api-merge $'nice -n 10 curl -X POST https://api.github.com/repos/o/r/merges -d @- <<\'EOF\'\n{"base":"main"}\nEOF'
allowed $'cat <<\'EOF\' | gh pr view 5\nmergePullRequest\nEOF'
allowed $'sudo -E gh pr create --body-file - <<\'EOF\'\nmergePullRequest in prose\nEOF'
allowed $'gh api graphql --input - <<\'EOF\'\n{"query":"query { viewer { login } }"}\nEOF'
allowed $'gh api repos/o/r/pulls/5 --input - <<\'EOF\'\n{"title":"x"}\nEOF'
allowed $'gh pr create --body-file - <<\'EOF\'\nmergePullRequest only in prose, no api call\nEOF'
allowed $'cat <<\'EOF\'\n{"query":"mutation { mergePullRequest }"}\nEOF'
allowed 'gh api graphql --input payload.json'
allowed "echo '{\"query\":\"mutation { mergePullRequest }\"}' | gh api graphql --input -"
pass "request bodies: a heredoc or here-string feeding gh api/curl stdin is judged for merges; a file or piped body, a non-api gh, a plain cat, and a non-merge body stay as they were"

# A push naming no branch, or HEAD, pushes the checked-out branch. Claude Code sends the directory the
# command runs in (and a toolu_ tool_use_id), so there the hook asks git which branch that is. Codex sends
# the session's directory, not the command's workdir, so for Codex, and for a payload that does not say
# who sent it, the gap stays and such a push is allowed.
for repo in on-main on-master on-feature detached; do git init -q "$WORK/$repo"; done
mkdir "$WORK/plain"
git -C "$WORK/on-main" symbolic-ref HEAD refs/heads/main
git -C "$WORK/on-master" symbolic-ref HEAD refs/heads/master
git -C "$WORK/on-feature" symbolic-ref HEAD refs/heads/feat/x
git -C "$WORK/detached" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q --allow-empty -m x
git -C "$WORK/detached" checkout -q --detach
for cmd in 'git push' 'git push origin' 'git push -u origin HEAD' 'git push origin HEAD' 'git push origin @' \
    'git push origin +HEAD' 'git push --force-with-lease' 'git push --follow-tags origin' 'git push && echo ok' \
    'env git push' "bash -c 'git push'" 'git push origin HEAD --tags'; do
  blocked push-main "$cmd" "$WORK/on-main" claude
  blocked push-main "$cmd" "$WORK/on-master" claude
  blocked push-main "$cmd" "$WORK/detached" claude
  allowed "$cmd" "$WORK/on-feature" claude
  allowed "$cmd" "$WORK/plain" claude
  allowed "$cmd" "$WORK/on-main" codex
  allowed "$cmd" "$WORK/on-main"
done
blocked push-main "git -C $WORK/on-main push" "$WORK/on-feature" claude
blocked push-main 'git -C on-main push' "$WORK" claude
allowed "git -C $WORK/on-feature push" "$WORK/on-main" claude
allowed 'git push' '' claude
blocked push-main 'git push origin main' "$WORK/on-feature" claude
for cmd in 'git push --tags' 'git push origin --tags' 'git push origin feat/x' 'git push origin HEAD:feat/x' \
    'git push origin --delete feat/x' 'git status' 'ls'; do
  allowed "$cmd" "$WORK/on-main" claude
done
mkdir "$WORK/fakebin"
printf '#!/bin/sh\necho "$@" >>"%s/git-calls"\nexit "$FAKE_GIT_EXIT"\n' "$WORK" >"$WORK/fakebin/git"
chmod +x "$WORK/fakebin/git"
fake_git() { # fake_git EXIT COMMAND: the verdict on a Claude payload when every git call exits EXIT; the calls are logged
  : >"$WORK/git-calls"
  FAKE_GIT_EXIT="$1" PATH="$WORK/fakebin:$PATH" guard "$(payload "$2" /abs/repo claude)"
}
for cmd in 'ls -la' 'git status' 'git push origin feat/x' 'git push --tags' 'gh pr view 5' 'xcrun simctl list devices'; do
  fake_git 1 "$cmd"
  { [ "$code" -eq 0 ] && [ ! -s "$WORK/git-calls" ]; } || fail "git was run for a command that needs no branch: $cmd"
done
fake_git 1 'git push'
[ "$code" -eq 2 ] || fail "a git failure inside a repository did not block a bare push (exit $code)"
case "$err" in "agent-guard: BLOCKED [push-main] "*) ;; *) fail "git failure blocked without a name: $err" ;; esac
[ "$(cat "$WORK/git-calls")" = "-C /abs/repo symbolic-ref --short -q HEAD" ] || fail "git was asked the wrong question: $(cat "$WORK/git-calls")"
fake_git 128 'git push'
[ "$code" -eq 0 ] || fail "a directory git says is not a repository blocked a bare push (exit $code)"
CASES=$((CASES + 4))
pass "a push naming no branch or HEAD: blocked from Claude on main, master or a detached HEAD, allowed on a feature branch, outside a repository, from Codex and from an unidentified sender; git runs only for pushes"

for json in '' 'not json' '{' '{"tool_name":"Bash"' '[]' 'null' '"str"' '123' '{}' '{"tool_name":5}' \
    '{"tool_name":"Bash"}' '{"tool_name":"Bash","tool_input":null}' '{"tool_name":"Bash","tool_input":{}}' \
    '{"tool_name":"Bash","tool_input":{"command":5}}' '{"tool_name":"Bash","tool_input":{"command":null}}' \
    '{"tool_name":"Bash","tool_input":"gh pr merge 5 --admin"}'; do
  guard "$json"
  [ "$code" -eq 2 ] || fail "malformed input was not blocked (exit $code): $json"
  case "$err" in "agent-guard: BLOCKED [bad-input] "*) ;; *) fail "malformed input blocked without a name: $json -> $err" ;; esac
  CASES=$((CASES + 1))
done
code=0; err="$(python3 -c 'import sys; sys.stdout.write("[" * 200000)' | "$HOOK" 2>&1 >/dev/null)" || code=$?
[ "$code" -eq 2 ] || fail "a payload that crashes the parser was not blocked (exit $code)"
case "$err" in "agent-guard: BLOCKED [internal-error] "*) CASES=$((CASES + 1)) ;; *) fail "internal error blocked without a name: $err" ;; esac
code=0; err="$(printf '{"tool_name":"Bash","tool_input":{"command":"gh pr merge 5 --admin \xff"}}' | "$HOOK" 2>&1 >/dev/null)" || code=$?
[ "$code" -eq 2 ] || fail "a command with invalid UTF-8 escaped the rules (exit $code)"
mkdir "$WORK/no-python"
ls_payload="$(payload ls)"
code=0; err="$(PATH="$WORK/no-python" /bin/bash "$HOOK" <<<"$ls_payload" 2>&1 >/dev/null)" || code=$?
[ "$code" -eq 2 ] || fail "a missing python3 did not block (exit $code)"
case "$err" in "agent-guard: BLOCKED [no-python3] "*) CASES=$((CASES + 1)) ;; *) fail "missing python3 blocked without a name: $err" ;; esac
mutant_copy launcher "IFS= read -r -d '' PROGRAM <<'PY'" "IFS= read -r -d '' PROGRAM </nonexistent/launcher <<'PY'"
code=0; err="$("$WORK/mutant-launcher" <<<"$(payload 'git push origin main')" 2>&1 >/dev/null)" || code=$?
[ "$code" -eq 2 ] || fail "a launcher that could not load its parser let the call through (exit $code)"
case "$err" in *"agent-guard: BLOCKED [launcher-failed] "*) CASES=$((CASES + 1)) ;; *) fail "launcher failure blocked without a name: $err" ;; esac
guard "$(payload 'GH_TOKEN=sekrit123 gh pr merge 5 --admin')"
case "$err" in *sekrit123*) fail "the block message echoed a credential from the command" ;; esac
pass "malformed input, a parser crash, an unloadable parser and a missing interpreter fail closed with a named message and no echo of the command"

for json in \
    '{"tool_name":"Read","tool_input":{"file_path":"/x"}}' \
    '{"tool_name":"Write","tool_input":{"file_path":"/x","content":"gh pr merge 5 --admin\ngit push origin main"}}' \
    '{"tool_name":"Edit","tool_input":{"new_string":"git push origin main"}}' \
    '{"tool_name":"apply_patch","tool_input":{"command":"gh pr merge 5 --admin"}}' \
    '{"tool_name":"mcp__server__tool","tool_input":{"command":"git push origin main"}}' \
    '{"tool_name":"Read","tool_input":5}' '{"tool_name":"Read"}'; do
  guard "$json"
  [ "$code" -eq 0 ] && [ -z "$err" ] || fail "a non-Bash tool was blocked (exit $code): $json -> $err"
  CASES=$((CASES + 1))
done
pass "a non-Bash tool payload is allowed whatever its input says"

# Mutants: the checks below must pass on the hook and fail on each deliberately broken copy.
ansi_cmd=$'bash -c $\'echo ok\\ngit push origin main\''
heredoc_first=$'<<\'EOF\' bash\ngit push origin main\nEOF'
core_cases=(
  "2|$(payload 'gh pr merge 5 --admin')"
  "2|$(payload 'echo ok && gh pr merge 5 --admin')"
  "2|$(payload 'git push origin main')"
  "2|$(payload 'bash -c "git push origin main"')"
  "2|$(payload 'curl localhost:8081')"
  "2|$(payload '>/dev/null git push origin main')"
  "2|$(payload "$ansi_cmd")"
  "2|$(payload "bash <<< 'git push origin main'")"
  "2|$(payload "$heredoc_first")"
  "2|not json"
  "2|$(payload 'pkill -f next-server')"
  "2|$(payload 'kill $(pgrep -f x)')"
  "2|$(payload 'kill -9 -1 1234')"
  "2|$(payload 'kill -- -01')"
  "2|$(payload 'kill -9')"
  "2|$(payload 'kill -9 4294967295')"
  "2|$(payload '=pkill x')"
  "2|$(payload 'noglob pkill x')"
  "2|$(payload 'FOO=<(:) pkill node')"
  "2|$(payload 'repeat 1 pkill node')"
  "2|$(payload '$(echo python3 -m http.server -d) echo 8081')"
  "2|$(payload '=echo 8081')"
  "2|$(payload 'cat <(case x in x) pkill node;; esac)')"
  "0|$(payload 'cat <(case x in x) echo hi;; esac)')"
  "2|$(payload 'xcrun simctl shutdown all')"
  "2|$(payload 'idb ui tap 1 2')"
  "2|$(payload 'git push' "$WORK/on-main" claude)"
  "0|$(payload 'gh pr merge 5 --auto --squash')"
  "0|$(payload 'echo "a && b"')"
  "0|$(payload 'kill -9 123')"
  "0|$(payload 'idb ui tap --udid U 1 2')"
  "0|$(payload 'idb --log DEBUG list-targets')"
  "0|$(payload 'xcrun simctl list devices booted')"
  "0|$(payload 'command -v adb emulator avdmanager')"
  "0|$(payload 'git push' "$WORK/on-feature" claude)"
  "2|$(payload 'git -c remote.origin.push=HEAD:main push origin')"
  "2|$(payload 'git push origin feat/x:heads/main')"
  "2|$(payload $'gh api graphql --input - <<\'EOF\'\nmergePullRequest\nEOF')"
  "2|$(payload "gh api graphql --input - <<< 'mergePullRequest'")"
  "2|$(payload $'gh api graphql --input - <<\'EOF\' | jq .\nmergePullRequest\nEOF')"
  "2|$(payload $'GH_TOKEN=x gh api graphql --input - <<\'EOF\'\nmergePullRequest\nEOF')"
  "2|$(payload $'sudo -E gh api graphql --input - <<\'EOF\'\nmergePullRequest\nEOF')"
  "2|$(payload 'git -c core.pager=cat push origin feat/x')"
  "0|$(payload 'git -c core.pager=cat push origin HEAD:feat/x')"
  "0|$(payload $'gh api repos/o/r/pulls/5 --input - <<\'EOF\'\n{}\nEOF')"
)
core_checks() { # core_checks HOOK -> exit 0 only if all of the hook's core behaviour holds
  local entry got
  for entry in "${core_cases[@]}"; do
    got=0
    "$1" <<<"${entry#*|}" >/dev/null 2>&1 || got=$?
    [ "$got" -eq "${entry%%|*}" ] || return 1
  done
}

core_checks "$HOOK" || fail "the core checks fail on the real hook"
mutate() { # mutate NAME OLD NEW: a copy of the hook missing a rule must fail the core checks
  mutant_copy "$1" "$2" "$3"
  ! core_checks "$WORK/mutant-$1" || fail "mutant $1 survived: the tests cannot tell this rule was broken"
}
mutate admin-rule 'any(a.startswith("--admin") for a in args)' 'False'
mutate splitter-ignores-and 'elif c == "&" and nxt != ">":' 'elif False:'
mutate malformed-json-allows 'block("bad-input", "hook input is not valid JSON")' 'sys.exit(0)'
mutate push-main-rule 'if ref == ":" or dest in PROTECTED_BRANCHES or dest.endswith("*"):' 'if False:'
mutate shell-c-not-followed 'judge_text(words[j + 1], directory, depth + 1)' 'pass'
mutate port-rule 'if not exempt and any(is_default_metro_port(w) for w in words):' 'if False:'
mutate redirect-target-kept 'f.skip_word = "here" if text[i:j] == "<<<" else "skip"' 'f.skip_word = ""'
mutate ansi-c-not-decoded 'f.cur.append(decode_ansi_c(text[i + 2:j]))' 'f.cur.append(text[i + 2:j])'
mutate herestring-ignored 'for text in f.herestrings:' 'for text in []:'
mutate heredoc-before-shell 'line_reads_shell = reads_shell_input(f.words)' 'line_reads_shell = False'
mutate simctl-all-allowed '("booted" in words or "all" in words)' '("booted" in words)'
mutate idb-udid-ignored 'raise Block("idb-no-udid", ' 'return ('
mutate branch-not-asked 'if current_branch(directory) in PROTECTED_BRANCHES:' 'if False:'
mutate simctl-list-blocked '[:1] != ["list"]' '[:1] != ["no-such-subcommand"]'
mutate command-v-wrapped 'rest[1:2] in (["-v"], ["-V"])' 'rest[1:2] in ([],)'
mutate idb-option-value-positional 'and words[k - 1] not in IDB_OPTIONS_WITH_VALUE' 'and True'
mutate kill-by-pattern-rule 'raise Block("kill-by-pattern", "pkill/killall' 'return; raise Block("kill-by-pattern", "pkill/killall'
mutate kill-no-targets 'if not targets or' 'if False or'
mutate kill-broadcast-value 'or any(int(t) in (0, -1) for t in targets)' 'or False'
mutate kill-target-as-option 'args = args[2:] if args[0] in KILL_OPTIONS_WITH_VALUE else args[1:]' 'args = [a for a in args if not a.startswith("-")]'
mutate kill-32-bit-wrap '-KILL_PID_LIMIT < int(t) < KILL_PID_LIMIT' 'True'
mutate equals-prefix-kept 'word = word[1:] if word.startswith("=") else word' 'word = word'
mutate zsh-precommand-wrapper '"noglob", "nocorrect", "-", "coproc"' '"coproc"'
mutate repeat-not-a-wrapper '"coproc", "repeat")' '"coproc")'
mutate empty-word-cancels-port-exemption ' and "" not in words[:len(words) - len(rest)]' ''
mutate equals-command-cancels-port-exemption ' and not rest[0].startswith("=")' ''
mutate config-injected-push 'if config_injected and (not refspecs or any(":" not in spec.lstrip("+") for spec in refspecs)):' 'if False:'
mutate config-injected-nocolon 'not refspecs or any(":" not in spec.lstrip("+") for spec in refspecs)' 'not refspecs'
mutate heads-prefix-stripped 'for prefix in ("refs/", "heads/"):' 'for prefix in ("refs/",):'
mutate request-heredoc-ignored 'request_words = list(f.words) if reads_request_body(f.words) else None' 'request_words = None'
mutate request-herestring-ignored 'if reads_request_body(f.words):' 'if False:'
mutate request-client-first-word-only 'for k, w in enumerate(words):' 'for k, w in enumerate(words[:1]):'
pass "32 mutants of the hook (--admin rule, && splitter, malformed JSON, push rule, bash -c, port rule, redirections, ANSI-C quoting, here-strings, here-documents, simctl all, idb --udid, bare push, simctl list, command -v, idb option values, pkill, kill, kill PID range, zsh = prefix and precommand modifiers, repeat, an empty word or = before the command, config-injected push, config no-colon refspec, heads/ prefix, request heredoc and here-string bodies, request body behind a prefix or wrapper) are all caught"

now_ms() { python3 -c 'import time; print(int(time.monotonic() * 1000))'; }
PERF_LIMIT_MS=1000
many_words="$(printf 'x %.0s' {1..100000})"
many_commands="$(printf 'git %.0s' {1..100000})"
for prefix in env sudo xargs 'env FOO=1'; do
  json="$(payload "$prefix $many_words")"
  start="$(now_ms)"; guard "$json"; elapsed=$(($(now_ms) - start))
  [ "$code" -eq 0 ] || fail "$prefix followed by 100k words was not allowed (exit $code): $err"
  [ "$elapsed" -lt "$PERF_LIMIT_MS" ] || fail "$prefix followed by 100k words took ${elapsed}ms (limit ${PERF_LIMIT_MS}ms)"
done
json="$(payload "env $many_commands")"
start="$(now_ms)"; guard "$json"; elapsed=$(($(now_ms) - start))
[ "$code" -eq 2 ] && [ "$elapsed" -lt "$PERF_LIMIT_MS" ] || fail "env followed by 100k git words: exit $code in ${elapsed}ms"
case "$err" in "agent-guard: BLOCKED [too-many-commands] "*) ;; *) fail "too many commands after a wrapper blocked without a name: $err" ;; esac
blocked too-many-commands "env $(printf 'git %.0s' {1..17})"
allowed "env $(printf 'git %.0s' {1..16})"
pass "100k words after env, sudo, xargs or an assignment are judged in under ${PERF_LIMIT_MS}ms; more than 16 commands after a wrapper fail closed"

SPEED_WORKERS=4
SPEED_ROUNDS=25
SPEED_LIMIT_SECONDS=60
inputs=("$(payload 'ls -la')" "$(payload 'git status')" "$(payload 'gh pr view 5 --json state')"
  "$(payload 'git push -u origin feat/x')" "$(payload 'gh pr merge 5 --admin')"
  "$(payload $'cat > f <<\'EOF\'\nsome text\nEOF\ngit add f && git commit -m "x"')"
  "$(payload 'xcrun simctl io 6F2A8C1E-0000-4000-8000-000000000001 screenshot /tmp/x.png')"
  '{"tool_name":"Read","tool_input":{"file_path":"/x"}}' "$(payload 'bash -c "echo hi"')" "$(payload 'adb -s emulator-5560 shell')")
speed_worker() {
  local n json
  for ((n = 0; n < SPEED_ROUNDS; n++)); do
    for json in "${inputs[@]}"; do "$HOOK" <<<"$json" >/dev/null 2>&1 || true; done
  done
}
invocations=$((SPEED_WORKERS * SPEED_ROUNDS * ${#inputs[@]}))
start=$SECONDS
for ((n = 0; n < SPEED_WORKERS; n++)); do speed_worker & done
wait
elapsed=$((SECONDS - start))
[ "$elapsed" -lt "$SPEED_LIMIT_SECONDS" ] || fail "$invocations invocations took ${elapsed}s (limit ${SPEED_LIMIT_SECONDS}s)"
pass "$invocations invocations on $SPEED_WORKERS workers in ${elapsed}s (limit ${SPEED_LIMIT_SECONDS}s)"

echo "PASS: agent-guard ($CASES cases)"
