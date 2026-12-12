# hooks

Two scripts stop macOS idle sleep from cutting off a long unattended agent run. **One per
tool**, because the two tools expose different events and can't share a model. `agent-guard`,
`instructions-log`, `memory-check` and `drift-check` are below.

| Script | Tool | Model |
|---|---|---|
| `agent-awake` | Codex | turn-scoped — acquire/refresh during a turn, release on `Stop` |
| `agent-awake-turn` | Claude Code | turn-scoped — acquire on turn start, release on `Stop` |

## Why

macOS idle sleep **ignores CPU load**. Only HID input and power assertions defer it, so a
40-minute run with nobody touching the mouse gets suspended at the idle timer, mid-task.

Both scripts take `caffeinate -i`, which blocks idle *system* sleep only — the display still
sleeps on schedule, which is where most of the idle power saving comes from. Normal idle
sleep resumes once activity stops, so behaviour when genuinely idle is unchanged.

## `agent-awake` — Codex, turn-scoped

Current Codex exposes `Stop`, so each session gets a marker on `UserPromptSubmit` / `PreToolUse`
and removes it at the end of the turn. A supervisor owns one `caffeinate -i -w` assertion while
any marker exists, so concurrent sessions cannot release each other's assertion.

A crashed session cannot emit `Stop`, so markers older than `AGENT_AWAKE_STALE` are swept;
the default is four hours. That fallback is deliberately much longer than a normal tool call.
Tune `AGENT_AWAKE_STALE` only if the crash/power tradeoff is wrong for this machine.

All three events are required. `install.sh --check` verifies the config shape; Codex separately
requires the exact commands to be reviewed and trusted through `/hooks` before they execute.

## `agent-awake-turn` — Claude Code, turn-scoped

Claude Code exposes `Stop`: acquire on turn start,
release at end of turn. No TTL to lapse, so a tool call of **any** length is covered, and
the machine is free to sleep the moment the last turn ends.

Releasing safely with concurrent sessions is the whole design:

- **One marker file per session**, under `$TMPDIR/agent-awake-turn.$(id -u)/markers`. The
  assertion is held while *any* marker exists, so one session ending can't drop it out from
  under a sibling mid-turn.
- **A supervisor owns the assertion** via `caffeinate -i -w $$` — its lifetime is tied to
  the supervisor process, so there's no separate release path to get wrong.
- **The supervisor sweeps markers whose session is gone**, every 15s, so a SIGKILLed agent
  can't strand the machine awake. Liveness is the pid in `~/.claude/sessions/<pid>.json`
  for that session id — *not* the hook's own parent, which is a short-lived shell.

Wired to `UserPromptSubmit` + `PreToolUse` (acquire) and `Stop` (release). **All three are
required**: without `Stop` it acquires and never releases, so `install.sh --check` fails if
any is missing.

## The measurement, and the correction

Worth recording, because it was measured wrong once and the wrong answer is plausible:

- **2026-08-15** — Claude Code appeared to hold its own `caffeinate -i -t 300`, re-arming
  mid-call and releasing when idle. On that basis the hook was pulled from Claude entirely.
- **2026-08-16** — that is **false for remote-control / sdk-cli sessions**, which is exactly
  the unattended case that matters. Re-measured during active tool calls: zero caffeinate
  processes and zero Claude-owned assertions, every sample. The machine then idle-slept at
  23:03 and took the sessions down. The 08-15 reading was presumably an interactive TUI
  session, or was masked by `screensharingd`'s `PreventSystemSleep` while VNC was connected.

So Claude Code gets `agent-awake-turn`. Before changing that, re-measure — and do it on the
session type you actually care about:

```bash
# during a long tool call, and again while idle
watch -n5 "ps -ax -o pid=,ppid=,args= | awk '\$3 ~ /caffeinate\$/'"
```

Both current scripts use `-w <supervisor-pid>`; distinguish them by the supervisor command
and their separate scratch roots (`agent-awake` versus `agent-awake-turn`).

## `agent-guard` — what an agent must not run with the owner's credentials

A `PreToolUse` hook on the Bash tool, installed for Claude Code and Codex (`matcher: Bash`). It
splits the command (`;` `&&` `||` `|` `&`, newlines, `$( )`, backticks, `( )`), strips env
assignments, keywords and binary paths, and judges each simple command. Exit 2 with a named reason
on stderr blocks; the reason never echoes the command, which may hold a credential.

| Rule id | Blocks | Allows |
|---|---|---|
| `gh-pr-merge-admin` | `gh pr merge … --admin` | `gh pr merge 5`, `--auto`, `--squash`, `--match-head-commit` |
| `api-merge` | in `gh api` or an HTTP client (curl, wget, httpie): `PUT …/pulls/N/merge`, `…/merges`, a GraphQL `mergePullRequest`, whether the body is a flag value or a here-document / here-string read from stdin (`--input -`, `-d @-`, a field `@-`) | a GET of `…/merge`, other PUTs, `echo` of any of these, a non-merge stdin body |
| `push-main` | a push whose destination is `main` or `master` in any refspec spelling (`:main`, `+HEAD:refs/heads/main`, `:heads/main`), the matching refspec `:`, `--all`, `--mirror`; a push carrying injected git config (`-c`, `--config-env`, `--git-dir`, `GIT_CONFIG*`, or an alternate `HOME`/`XDG_CONFIG_HOME`/`GIT_DIR`/`GIT_COMMON_DIR`) unless every command-line refspec is an explicit `src:dst` (a no-colon refspec is remapped through `remote.<r>.push` / the upstream branch, so it could still reach main); from Claude Code only, a push naming no branch or `HEAD` while `main`/`master` (or a detached `HEAD`) is checked out | `git push -u origin feat/x`, `--tags`, branches that merely contain `main`, a bare push from a feature branch or outside a repository, injected config with an explicit `src:dst` feature refspec (`-c x=y push origin HEAD:feat/x`) |
| `worktree-outside` | `git worktree add` to a path with no `.worktrees/<name>` component | `.worktrees/x`, `/abs/repo/.worktrees/x`, `$PRIMARY/.worktrees/$SLUG` |
| `simctl-booted` | `simctl`/`xcrun simctl` with `booted` or `all` (`shutdown all`, `erase all`, `delete all`) | a UDID, `delete unavailable`, any `simctl list …` including `list devices booted`: it only reads, and `| grep Booted` tells the same |
| `idb-no-udid` | `idb` without `--udid` | `idb … --udid <UDID>`, `IDB_UDID=<UDID> idb …`, `idb shutdown <UDID>`, `idb --log DEBUG list-targets` (values of `--log`, `--compression`, `--companion`, `--companion-path` are skipped), `list-targets`, `connect`, `disconnect`, `companion`, `kill`, `--help` |
| `adb-no-serial`, `adb-default-serial` | `adb` without `-s` (except `devices`, `start-server`, `version`, …); serial `emulator-5554` | `adb -s <serial>` |
| `emulator-avd` | `emulator -avd X`, `emulator @X` | `emulator -list-avds` |
| `kill-by-pattern` | `pkill`, `killall`; `kill` with no PID, a non-numeric one (`$PID`, `$(pgrep x)`, `%1`, an empty substitution), `0`, `-1`, or a number outside 32 bits (zsh narrows `4294967295` to `-1`) | `kill 1234`, `kill -9 1234 5678`, `kill -s TERM 1234`, `kill -- -1234` (a process group), `kill -l`, `pgrep x` |
| `port-8081` | a word that is the port 8081 (`8081`, `:8081`, `=8081`), unless the command is an unwrapped grep/sed/echo/git/gh | `80810`, `a8081b`, prose containing 8081 |

Decisions, so a change to them is deliberate. `bash`/`sh -c '…'`, `eval`, `trap`, and a
here-document or here-string fed to a shell are judged like any command, five levels deep, then
blocked (`nesting-too-deep`). Wrappers (`env`, `sudo`, `xargs`, `find`, …) are looked through, so
`xargs echo gh pr merge --admin` and `xargs grep 8081` block (so does any word named `kill`, `pkill` or `killall` under a wrapper): when in doubt it blocks, except
`command -v`/`-V`, which only look names up (`type`, `which` and `hash` never were wrappers), so
`command -v adb emulator` is allowed. Only a word the
hook judges (`gh`, `git`, `adb`, `idb`, a shell, …) starts a look-through, and more than 16 of them after
one wrapper block (`too-many-commands`), so judging stays linear: a hook timeout is not exit 2. A quoted
here-document body is data; an unquoted one runs its substitutions. Single quotes are data; `$'…'`
is decoded first; redirections (`>f`, `2>&1`, `<<<x`) are not words, so `>/dev/null git push
origin main` is still a push. A leading `=` on a command name is stripped (zsh `=cmd`); `noglob`,
`nocorrect`, `-`, `coproc` and `repeat` are treated as wrappers; empty words in front of the command
(an unquoted substitution that may expand to nothing) are skipped, but they cancel the port
exemption, so `$(echo python3 -m http.server -d) echo 8081` blocks; so does a `=`-prefixed command
(`=echo 8081`).

It fails closed: Claude Code and Codex let a call through on any hook exit but 0 or 2, so
malformed JSON, no `tool_name`, a Bash call with no command, a parser crash, a launcher that cannot
load the parser (bash needs a temp file for the here-document) and a missing `python3` all exit 2
with a named message. A non-Bash payload exits 0 at once. It is bash launching Python 3
(`codecs`, `json`, `os`, `sys`; `subprocess` only for a push that names no branch), because the
parser is much simpler there than in bash 3.2; the launcher stays shell so a missing interpreter
still fails closed. About 25 to 35 ms a call, 20 ms more for such a push.

Known gaps, none of which the hook can see:

- Codex `write_stdin`: a command typed into a running session fires no `PreToolUse` (observed, and
  in the Codex docs); only the command that started the session is judged.
- Strings built at run time (`$VAR`, `${IFS}`, `eval "$(…)"`, `sh -c "$(cat <<'EOF' …)"`, brace
  expansion), script files, `echo … | sh`, a command passed as one string to `ssh`/`watch`,
  other interpreters (`python -c`), aliases and functions defined elsewhere. This includes a kill
  target built at run time: in `kill -9 1234$(printf ' -1')` the substitution adds a `-1` broadcast
  target after the literal `1234`, and only the literal is seen.
- A `case` pattern without its opening `(` inside a `$(…)` substitution ends the substitution early,
  so the command in that arm is not judged: `echo "$(case x in x) pkill node;; esac)"`.
- Claude's `Monitor` tool and any other non-`Bash` tool that runs a shell command.
- A bare `git push` (or `HEAD`) while `main` is checked out, from Codex: its payload `cwd` is the
  session's, not the command's `workdir`, so the hook cannot tell which branch it pushes. For Claude
  Code (`tool_use_id` starts `toolu_`, which Codex's `exec-…` does not) the hook runs `git -C <cwd>
  symbolic-ref --short -q HEAD`, only for pushes: exit 128 is "not a repository" and allows, any other
  failure blocks. `cd x && git push` is judged in the directory the call started in.
- Other ways to kill by pattern or by name: `fuser -k`, `launchctl kill`, `npx kill-port`, an
  interpreter's `os.kill`, and a script file that kills by pattern (run-time strings are above).
- Commands hidden behind a wrapper the hook does not know: `arch -arm64 <cmd>`, `env -S '<cmd>'`,
  `git -c alias.x='!<cmd>' x`.
- Linux-only kill-all commands: `killall5`, `skill`.
- zsh-only syntax that hides a command: a glob qualifier at the start of a word, e.g.
  `kill 1234 (*)(e:'reply=(-1)':)`, a glob in the middle of a word, e.g. `kill 1234 (-1)`, and
  `{ … } always { <cmd> }`.
- A process substitution such as `<(:)` in the middle of a command splits it, so `kill 1234 <(:) -1` is not
  caught.
- `<<(…)` is read as a here-document with an empty delimiter; zsh reads it as `< <(…)`. A one-line
  `cat <<(pkill node)` is still blocked, but a multi-line body (`cat <<(`, newline, `pkill node`,
  newline, `)`) and the lines after it (`cat <<(:)`, newline, `pkill node`) are not judged.
- The zsh short forms `if [[ … ]] cmd`, `if [[ … ]] { cmd }` and `while [[ … ]] { cmd }`: the command
  after the condition is not seen as a command.
- `expo start` / `react-native start` without `--port` bind 8081 by default and are not seen.
- `git worktree add` is judged lexically (no symlinks, no check of the primary checkout); `move`
  is not judged. Other API writes to `main` (`PUT …/contents/…`, `PATCH …/git/refs/heads/main`)
  are left to branch protection.
- A request body the hook cannot read: `gh api … --input <file>` or `curl -d @<file>` (a file on
  disk) and `echo … | gh api … --input -` (a piped stdin) fall under the unreadable-file and
  run-time-string gaps above; only a literal here-document or here-string body is judged (the client
  is still found behind env assignments and wrappers, e.g. `GH_TOKEN=x gh …`, `sudo -E gh …`).
- A `remote.<r>.push` or `push.default` set in the repository's own config, rather than injected on
  the command, is invisible; the command-line and environment injections the hook does see
  (`-c`, `--config-env`, `--git-dir`, `GIT_CONFIG*`, an alternate `HOME`/`XDG_CONFIG_HOME`/`GIT_DIR`/
  `GIT_COMMON_DIR`) block a push unless every refspec is an explicit `src:dst`.
- If the script is missing or not executable, Claude Code and Codex run the call unguarded.

Accepted limits. The `simctl`, `expo`, `curl`, `http`, `ssh-agent` and `telnet` spellings below did not occur
in about 130,000 recorded Claude Code commands (December 2026); fix one when it does:

- The bare-push branch is looked up per push, up to 5 s each; several pushes in
  one call could add up past the hook timeout.
- Exit 128 from `git symbolic-ref` means every fatal error, not only "not a repository"; no case is
  known where it fails yet the push reaches `main`.
- `git worktree add` accepts any path with a `.worktrees` component, even in another repository.
- `simctl` addressed by device name (`shutdown "iPhone 16"`) is not judged.
- `expo run:ios` and `react-native run-ios` without a device pick a simulator.
- `curl -sXPUT …` (combined short flags), lowercase `http put`, `ssh-agent git push …` and
  `telnet localhost 5554` slip past the rules; `git push origin HEAD:main` into a scratch bare
  repository in a test fixture is blocked like any other push to `main`.

## `instructions-log`

An `InstructionsLoaded` hook for Claude Code: appends `<utc time> <session id> <path>` to
`~/.claude/instructions-loaded.log` per CLAUDE.md or rules file loaded, or an `<utc time> error: …`
line for unreadable input. It always exits 0. The file only grows.

## `memory-check`

A `SessionStart` hook for Claude Code: scans `projects/*/memory/MEMORY.md` under
`$CLAUDE_CONFIG_DIR` (default `~/.claude`) and, if any index is over 30 lines or 3072 bytes, prints one
line naming each with its size, e.g. `memory-check: MEMORY.md over cap (30 lines or 3072 B), prune: <project> (31 lines, 310 B)`.
Claude Code adds that line to the session's context. Under the cap it prints nothing. It never prints
contents, makes no network call, and always exits 0, even under an inherited `set -e`. Counting is
pure bash with no forks, so 50 indexes take about 25 ms (the test budget is 200 ms).

## `drift-check`

A `PostToolUse` and `PostToolUseFailure` hook for Claude Code, on every tool, so failed calls count
too. It counts tool calls per session in `$CLAUDE_CONFIG_DIR/drift-check/<session id>` (default
`~/.claude`) and on every 25th call adds a checkpoint to the agent's context
(`hookSpecificOutput.additionalContext`): restate Goal and Done, say what the last stretch moved and
which Done item the next action moves, and stop that line of work if the answer is none. It is the
mechanism behind `rules/global.md`'s "Stay on course": rules alone did not stop drift. Python, like
`agent-guard`: parallel tool calls and subagents share a session, so the count is updated under an
exclusive `flock`, and every file operation is relative to the state dir opened with `O_NOFOLLOW`, so a
symlinked dir or counter is refused. Advisory only: bad input or unusable state prints nothing and
exits 0. Counters older than a day are swept when a checkpoint fires. Claude Code only for now.

## `agent-wait` — blocking waits

Long waits use the installed `agent-wait` helper:

```bash
agent-wait command -- <command> [args...]
agent-wait ci <run-id>
agent-wait pr-checks <pr-number-or-url>
```

Each is one foreground operation that stays quiet while pending and prints one summary at a
terminal result. There is no inferred target, retry loop, or model-driven status polling.

## Layout

| File | Installed as | How |
|---|---|---|
| `agent-awake` | `~/.local/bin/agent-awake` | symlink |
| `agent-awake-turn` | `~/.local/bin/agent-awake-turn` | symlink |
| `agent-guard` | `~/.local/bin/agent-guard` | symlink |
| `order-guard` | `~/.local/bin/order-guard` | symlink — runs on every MCP call; blocks a tool whose name (split on camelCase, `_`, `-`) has a place, cancel, order, trade, position or money-movement word, unless it starts with `get`/`list`/`search`/`preview`/`fetch`/`read` (Claude Code and Codex) |
| `instructions-log` | `~/.local/bin/instructions-log` | symlink |
| `memory-check` | `~/.local/bin/memory-check` | symlink |
| `drift-check` | `~/.local/bin/drift-check` | symlink |
| `../scripts/agent-wait` | `~/.local/bin/agent-wait` | symlink |
| `codex-hooks.json` | `~/.codex/hooks.json` | symlink — file holds nothing but hooks |
| `claude-hooks.json` | merged into `~/.claude/settings.json` | `jq` merge |
| `../scripts/agent-gc` | `~/.local/bin/agent-gc` | symlink; its LaunchAgent plist is generated |

Claude's file is the odd one out: it also holds `theme` and anything else you set, and
Claude Code **writes to it**. Symlinking would hand this repo your settings and churn on
every UI toggle, so `install.sh` merges the hooks block in and leaves the rest alone. The
merge strips every repo-owned `agent-awake*`, `agent-guard`, `order-guard`, `instructions-log`, `memory-check` and `drift-check` command (and the
retired `agent-lifecycle` and `agent-posterity` ones) before adding, so re-running is idempotent and an old entry gets
cleaned out rather than left to double up.

## Codex gotchas

**Event keys must be PascalCase.** The file uses `UserPromptSubmit`, `PreToolUse`, and `Stop`,
matching the current Codex hooks schema.

**Hooks are gated by trust.** They never execute until the exact definition is reviewed.
Trust is pinned to the current hash, so editing a command re-arms the gate. Run `/hooks` in
Codex after installation, inspect the five entries, and trust them once. Until `agent-guard` is
trusted it does not run in Codex, and `install.sh --check` stays red.

For a read-only diagnostic, the app-server exposes the loaded status:

```bash
{ printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"p","version":"1"}}}' \
  '{"jsonrpc":"2.0","method":"initialized","params":{}}' \
  '{"jsonrpc":"2.0","id":2,"method":"hooks/list","params":{}}'; sleep 2; } \
  | codex app-server 2>/dev/null \
  | jq -c 'select(.id == 2) | .result.data[].hooks[] | select(.sourcePath | endswith("/.codex/hooks.json"))'
```

Returns every hook with `eventName`, `handlerType`, `command`, `matcher`, `trustStatus`,
`enabled`, `sourcePath` and `currentHash`. The installer compares expected identities with
these loaded rows, rejecting missing, duplicate, substituted, disabled or untrusted hooks.
New MCP order-guard is appended after the existing PreToolUse groups so their indices stay
stable. Treat `/hooks` as the supported review/trust surface.

Claude Code has a `/hooks` UI to inspect configured hooks. Repo hooks are merged into
`settings.json`; inspect them there or with `jq .hooks ~/.claude/settings.json`.
