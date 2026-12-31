# ai-skills

One home for the agent skills, rules and hooks I use, shared across Claude Code and
Codex. The repo is the **live source of truth**: `install.sh` symlinks it into each tool, so
editing a skill here changes it everywhere at once, with no reinstall.

```bash
./install.sh                      # detect installed tools, link, verify
./install.sh --dry-run            # show what it would do, write nothing
./install.sh --replace            # back up real files in the way, then link
./install.sh --check              # verify the install and that this checkout is clean on main
./install.sh --force              # install although agent turns are running
./install.sh --tools=claude,codex # skip detection, do just these
./install.sh --no-scheduler       # skip the daily agent-gc LaunchAgent
./install.sh --no-githooks        # leave this checkout's core.hooksPath alone
```

- **Detection**: a tool is installed if its config dir exists (`~/.claude`, `~/.codex`).
  A re-run is idempotent and prunes links this repo made that no longer resolve.
- **Nothing is listed in `install.sh`**: it links every `skills/<name>/` with a `SKILL.md`,
  every `agents/*.md` (Claude), `rules/global.md` and every executable in `scripts/` and
  `hooks/` (onto `~/.local/bin`). A real file in the way is skipped unless `--replace`.
- **Generated, not linked**: Claude's `settings.json` hooks are `jq`-merged (Claude writes
  preferences back to it) and the macOS LaunchAgent plist holds per-user paths.
- **Quiescence**: if an agent turn is running (a live marker of `agent-awake` or
  `agent-awake-turn`), install exits 3 and lists the markers; `--force` overrides. A Codex
  marker older than `AGENT_AWAKE_STALE` and a Claude marker whose session pid is gone are ignored.
- **Verify** ends every run: each link must resolve into this repo; Claude's awake, Bash
  guard, MCP order guard, instructions and memory hooks must be present. Codex's loaded
  event, command and matcher identities must match the manifest and be enabled and trusted
  (review with `/hooks`). `--check` also fails when this checkout is off `main` or dirty.
- **Targets**: only `claude` and `codex`; retired or unknown names and empty list elements
  fail before writes. Existing settings and foreign files stay unless `--replace` is explicit.
- **Scheduler**: on macOS a daily `agent-gc` removes managed scratch after 10 days idle and
  worktrees only when clean and their PR is closed. `agent-gc sweep` previews.
- **Tools the skills call** (`git`, `gh`, `jq`, simulators) are not checked at install time:
  run `iso_doctor ios|android|web` from `skills/iso-runtime/scripts/iso-env.sh`.

Put `~/.local/bin` on `PATH` in the shells that run agents: the skills call helpers there.
The installer does not edit shell startup files. Install from the stable primary checkout,
so live links never point at a disposable worktree.

## Find skills and check instructions

| Tool | List and run skills | Check the global rules |
|---|---|---|
| Claude Code | Open `/skills` or type a name such as `/plan-work`. After adding a skill, run `/reload-skills`. | Open `/memory`. To confirm an actual load, look for `~/.claude/CLAUDE.md` in `~/.claude/instructions-loaded.log`. |
| Codex CLI | Open `/skills` or type `$` and select a skill such as `$plan-work`. | Run `codex debug prompt-input` locally and look for a line from `rules/global.md`. A non-empty `~/.codex/AGENTS.override.md` takes precedence. |

All the skills below can be invoked by name. Explicit-only skills stay out of automatic selection.
`./install.sh --check` verifies the links. Start a fresh session to pick up changed instructions.
The root `AGENTS.md` applies to this repository. Claude Code imports it via `CLAUDE.md`.

For example, `$plan-work Design a CSV importer` compares existing tools and saves a reviewed
plan without changing the repo. When ready, use `$build <saved-plan-path>` to implement and
verify it, running independent chunks in parallel.

## Layout

| Path | What |
|---|---|
| `skills/` | Auto-invoked: `plan-work` (research prior art and save a reviewed plan), `build` (implement a request, a saved plan or one chunk), `orchestrate-queue`, `debug-issue`, `pr`, `critique`, `ticket-flow`, `iso-runtime`, `course-check`. Explicit-only (`/name` in Claude Code, `$name` in Codex): `queue`, `verify-harness`, `correct`. Each `SKILL.md` says when it applies. |
| `rules/global.md` | Always-on rules (at most 200 lines, 20 KB), linked to `~/.claude/CLAUDE.md` and `~/.codex/AGENTS.md`. |
| `agents/` | Claude subagents: `implementer` builds one briefed chunk, `reviewer` is a read-only verifier. |
| `hooks/` | Keep unattended turns awake, block commands an agent must not run, log loaded instructions, flag an over-cap `MEMORY.md`. See [`hooks/README.md`](hooks/README.md). |
| `scripts/` | Executables on `PATH`: `agent-gc`, `agent-wait`, `name-guard`, `plan-check`, `pr-ready`, `pr-thread` (reply to or resolve PR review threads), `run-limited`, `xreview`. |
| `githooks/` | Git's `commit-msg` hook: rejects a message naming a denylisted term. |

Every change lands as a PR. An agent merges only when `pr-ready` exits 0 and a verifier signs
off. Nothing project-specific lives here: a project's invariants and CI check names belong in
its own `CLAUDE.md` / `AGENTS.md`.

## Adding a skill

Drop `skills/<name>/SKILL.md` with `name` and `description` frontmatter (the description is the
whole retrieval signal) and re-run `./install.sh`. A script or hook is an executable file in
`scripts/` or `hooks/`; a subagent is `agents/<name>.md`. `tests/repo-checks.sh` checks the shape.

App-owned bundled/plugin skills stay with their runtime; only this repo’s custom skills
are shared. Optional Claude Code plugins are catalogued in [`plugins.md`](plugins.md).

Licensed under Apache-2.0, see [`LICENSE`](LICENSE). To contribute see [`CONTRIBUTING.md`](CONTRIBUTING.md); to report a vulnerability see [`SECURITY.md`](SECURITY.md).
