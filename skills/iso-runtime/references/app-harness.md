# App harness — start from a useful product state

Part of [iso-runtime](../SKILL.md): load this before manually signing up, onboarding or
hand-populating data in a development app, and whenever an app task needs a repeatable
authenticated state. Never use production accounts or live data as fixtures.

An agent should not spend the first part of an app task creating accounts, completing
onboarding, or inventing enough records to reach the screen under test. The project should
provide a deterministic path from a fresh checkout to named, representative personas.

## Find and use the harness first

Before launching an authenticated or data-backed app:

1. Read the nearest project instructions first. Inspect run scripts, package scripts, compose
   files, emulator config, fixtures, and CI runtime checks only as needed to identify or repair
   the canonical harness.
2. Prefer the project's documented harness command and persona catalog. Confirm it targets
   loopback/local resources before running it.
3. Wait for the harness's failable readiness check; a reachable process is not proof that
   auth identities, schema, and fixtures exist.
4. Select the named persona and state that fits the task. Prefer a catalogued scenario or deep
   link for the target screen, then a dev-only persona fast path. Exercise ordinary login and
   manual navigation only when those flows are themselves under test.

Do not manually register a replacement account, step through onboarding, edit the database,
or switch to a real account because a documented persona fails. That is evidence that the
harness is incomplete or broken. Diagnose the failed layer and repair it when the user's
request includes implementation; otherwise report the exact missing capability.

## Preserve the shared baseline; isolate writable state

"Shared data" means a checked-in, versioned fixture definition that every agent receives—not
one mutable database that concurrent tasks overwrite.

- Reuse a running, named shared development stack when project instructions identify it as
  durable. Its canonical personas and records are additive invariants; never reset, truncate,
  recreate, or reseed it destructively.
- Use that shared stack only for read-only navigation and verification. Any task that might
  create, edit, or delete product data gets a worktree/agent-owned isolated instance unless the
  project explicitly provides safe per-task write isolation on the shared services.
- For a task that needs resettable state, create a harness instance owned by that worktree or
  agent: distinct runtime identity, leased ports, database/schema or volume, emulator state,
  cache/index namespace, and device. Reset or tear down only those recorded resources.
- Seed both modes from the same fixture catalog so IDs, relationships, and scenarios have the
  same meaning. Runtime endpoints and process IDs are instance state and never belong in the
  checked-in catalog.
- An auth emulator boots empty. Prefer a project-owned, sanitized emulator export as the
  immutable seed: copy or import it into this agent's scratch runtime, then run the idempotent
  seed script against this agent's `$ISO_FBAUTH_PORT`, never the default port. Never export a
  real or shared emulator, or mutate the canonical fixture to clean up one run.

## Keep personas usable end to end

A seeded identity is not a usable persona unless every downstream gate agrees. Verify the
complete path: identity provider or emulator, backend user/tenant record, onboarding state,
representative domain data, derived indexes/caches/views, and the client entry path.

Use stable persona aliases such as `primary`, `friend`, and `empty`; the alias is the contract,
not a provider-assigned UID. Include an intentionally empty persona only when empty/onboarding
states are useful product scenarios. Use syntactically valid reserved/example addresses that
the app's own validation accepts.

Firebase-backed projects get a product-specific demo project ID and fixture baseline. The app,
backend, Firebase CLI, and seed code must use the same project ID for a run; ports may vary per
isolated instance. Prefer `demo-<product>` IDs where the app's native configuration permits it,
and hard-fail rather than falling back to live Firebase.

## Building or repairing a harness

Read [app-harness-contract.md](app-harness-contract.md) before changing a harness. Reuse the
project's existing auth seams, migrations, domain services/APIs, fixture factories, runtime
scripts, and health conventions. Extend one project-owned entry point instead of adding a
second competing bootstrap path.

The harness must be visibly development-only and fail closed when a production profile,
non-loopback endpoint, unexpected project ID, or live credential path is selected. Fixed
emulator-only credentials may be documented as fixtures; genuine secrets, tokens, service
accounts, and production-derived records may not be printed, committed, or copied into seed
data.

## Four lessons from running changes in development

1. **Look for a running test environment before building one.** `docker ps --format
   '{{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}'`. A long-running, named stack (database,
   search index, auth emulator) is durable, pre-seeded infrastructure holding the dummy data
   every dev flow assumes. Reuse it read-only and treat that data as an invariant. Never
   `docker compose down -v`, `docker volume rm` or `prune`, `TRUNCATE`, `dropDatabase()`, or a
   re-seed that deletes first; additive re-seeds only. Never restart or recreate a shared
   service to fix your own problem: if it is broken, say so and ask, since someone else is
   probably mid-run against it. The project's compose files say what should be up and its seed
   scripts say what should be in it. Stand up your own only when nothing is running or your
   change alters that service's schema or behaviour, and then alongside the shared one, never
   in place of it.
2. **Logins belong in the project's own docs** (`README.md` / `CLAUDE.md` / `AGENTS.md`): read
   them before hunting through code, and record a missing-persona repair as a prerequisite in
   the plan. **The fix for an undocumented test account is a PR against that project**, never a
   note here. Two pieces, both living in the project: an idempotent, additive bootstrap/seed
   script (re-running after a restart is a no-op; it never deletes to reach a known state), and
   a line in the docs naming the account and how to run the script. A copy kept here goes
   stale. A credential only the user can supply is a genuine blocker; never print `.env` values
   or use a production login to get past a screen.
3. **A server or backend change gets a new disposable, named container**, pointed at a scratch
   database, never the shared one. Name it `<repo>-<slug>-<date>`: an unnamed container cannot
   be attributed or swept and looks like a leak. It gets a different port, so repoint the
   clients' API base URL, and revert that local-only edit before the PR or a pointer to a dead
   container ships.
4. **A mobile change is verified on a per-agent device**: the rest of [iso-runtime](../SKILL.md).
   Create it on first use, reuse it while safe, never `booted`, never a default or shared port.
   It is where the `after-*` screenshot comes from. Tear down everything you created.

## Proof before relying on it

Test from a clean harness-owned instance, then test a second bootstrap/reset for determinism.
At minimum, assert:

- all required processes and schemas are ready, and the fixture/catalog version matches
- every declared persona can reach its intended app state without manual signup/onboarding
- representative records and relationships are queryable through maintained product paths
- an invalid or missing token is rejected wherever authentication is meant to be enforced
- reset is scoped to the recorded instance and does not alter a shared or production resource
- teardown removes only resources created by this run

For mobile proof, use an isolated simulator/emulator and inspect the rendered post-login state.
Keep the readiness artifact and fixture assertions as PR evidence; do not include tokens or
genuine secrets.
