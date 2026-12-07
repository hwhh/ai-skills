---
name: verify-harness
description: >-
  Bootstrap or audit a project-local verification skill and user-POV feature map that drives the
  real app end to end and proves behaviour with surviving evidence. Modes: create, maintain.
disable-model-invocation: true
---

# verify-harness — bootstrap or audit a repo's real-entry-point verification skill

Generates (`create`) or audits (`maintain`) a project-local verification skill (`verify-<app>`) and
user-POV feature map so every later builder and verifier can launch, health-check, drive, prove and
clean up the real app without rediscovering how. Write for a cold agent mid-task.

## `create` — bootstrap a project verification skill

### 1. Interview the repo, not the user
Derive from the codebase; ask the user only what cannot be observed:
- **Surface:** web UI, CLI/TUI, API, desktop or mobile app (pick primary, note secondary).
- **Run:** exact local start command from an empty data dir, including migrations, seed data, ports,
  env vars and auth. Define a true readiness signal (usable, not just port listening).
- **Drive:** existing harnesses first (Playwright, PTY/tmux, HTTP/curl, `iso-runtime` for mobile).
  Prefer stable handles (ARIA labels, data attributes, CLI prompts, routes) over coordinates.
- **Observe:** real user path, action + resulting state, and side effects (DB rows, files, logs) —
  never internal setters or test-only endpoints. Verify what any dry-run or test mode actually skips.
- **Isolate:** ports, data dirs and profiles for parallel runs. If two instances cannot run side by
  side, state that explicitly and refuse to double-drive a shared instance.

Fix or report a broken base before generating; a skill written against a broken checkout teaches
wrong steps.

### 2. Generate the skill and feature map
Write the skill where the current runtime discovers it, regardless of which directory already exists:
`.agents/skills/verify-<app>/SKILL.md` for Codex, `.claude/skills/verify-<app>/SKILL.md` for Claude, with valid `name` and `description` frontmatter and grounded sections (no
placeholders):
- **Launch:** start command from empty state, readiness signal, teardown. For short-lived CLIs/TUIs,
  build once and run each drive in an isolated PTY/tmux session.
- **Doctor:** one read-only health check answering "is this instance worth driving?" (process up,
  right build/version, owned port, auth valid).
- **Drive:** concrete harness commands and selectors from this repo.
- **Evidence:** what to capture and where it lands.
- **Cleanup:** tear down only instances and PIDs this run started — never `pkill`/`killall`.
  **Proof artifacts must survive cleanup** in a named location.
- **Helpers:** every shipped helper is executable (`+x`) and its exact invocation is shown in the body.

Seed `features/README.md` plus one file per top 3–5 user-facing features with four H2s:
`Sub-features`, `How to get to it (user POV)`, `Driving it`, and `Gotchas`. If seed data lacks a
precondition a journey needs, fail the journey and record it in `Gotchas`; never weaken the journey.

### 3. Prove it before handing over
Confirm the runtime discovers the generated skill (it appears in that runtime's skill list or
loads by name), not just that you can follow the file by hand. Then run it end to end once: Launch → Doctor → drive one mapped feature → capture
evidence → Cleanup. After cleanup, verify the evidence still exists at its named path and no owned
process or port leaked. If proved only in a stand-in, list every setup step the real target differs
on as unverified.

## `maintain` — keep the skill and feature map honest

Only edit the verification skill's own directory (`SKILL.md`, `features/`, owned helpers). Never
edit product code: a broken app behaviour is a product defect to report, not doc drift to paper over.

1. **Locate & check index:** find the repo's `verify-*` skill (if none, run `create`). Reconcile
   `features/README.md` against files on disk (missing, extra or dead entries).
2. **Source wave:** spawn read-only scouts in parallel (one per feature file) to check source entry
   points, flag likely drift with `file:line` citations, and return one concise live recipe each.
3. **Reconcile:** merge overlapping recipes into minimal app states, spot-check cited drift, and
   scan recent churn for unmapped user-facing surfaces (require a concrete source path).
4. **Live pass (required even when source looks clean):** drive every mapped feature serially,
   holding three invariants:
   - Run **Doctor** before the first drive, on each fresh session, and after any failed drive; reset
     or relaunch on wedged state.
   - Confirm captured evidence survives every cleanup.
   - Clean failed-iteration residue so nothing started outlives its drive.
   Mark an unreachable feature `verified-unreachable` with the exact missing prerequisite and route
   attempted; if omitted from the map, fix the map. Re-drive any harness fix live before shipping.
5. **Triage & report:** pick one outcome — **clean** (no PR), **changed** (one PR of proven doc,
   map or harness fixes), or **blocked** (exact blocker) — and list any product defects separately.
