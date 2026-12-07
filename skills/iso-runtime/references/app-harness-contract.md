# Deterministic application harness contract

Read this when creating or materially changing a project's harness. Adapt names to strong
local precedent, but keep one discoverable project-owned entry point and the capabilities
below. A thin wrapper around existing scripts is preferable to replacing working machinery.

## Command surface

The recommended interface is:

```text
./scripts/harness up [--instance <id>] [--json]
./scripts/harness status [--instance <id>] --json
./scripts/harness reset --instance <id> [--json]
./scripts/harness down --instance <id>
./scripts/harness persona <alias> [--json]
```

- `up` is idempotent and additive. It may reuse a documented shared stack or create a named
  isolated instance, but must say which mode is active.
- `status` is read-only and exits nonzero until dependencies, schema, identities, and fixtures
  all satisfy the contract.
- `reset` is destructive and therefore requires an explicit isolated instance. It validates
  every resolved target before changing it and refuses shared/unowned resources.
- `down` stops and removes only resources recorded for that isolated instance. Shared services
  remain running.
- `persona` returns the maintained way to enter a fixture state. Emulator-only login values are
  allowed; real credentials or bearer tokens are not.

Human logs belong on stderr when `--json` is active. Stdout contains one JSON document so tools
can parse it without scraping prose. A project may use package-manager commands instead of the
shell path when that is already its canonical interface.

## Checked-in fixture catalog

Version the fixture definition in source control. It should include:

- a catalog/contract version
- stable persona aliases, valid emulator-only identifiers, display names, and intended states
- deterministic domain records with fixed relationships, values, timestamps, and public IDs
- scenario labels or deep links agents can use to reach important product states
- required capability flags and expected record counts or semantic assertions

Use domain constructors, services, or public/local APIs so validation, derived state, indexes,
events, and caches follow the application's maintained path. Direct database inserts are
appropriate only when the project already treats a fixture loader as an authoritative boundary;
never duplicate business invariants in a one-off shell script.

Seed a small representative graph, not a production-shaped dump. Include the relationships the
product actually needs: for example a shared-expenses app needs multiple members, expenses
and balances, and a booking app needs users, resources and past and upcoming bookings. Do not
call live payment providers, LLMs, notification services or other external feeds while seeding.

## Runtime state and readiness

Record isolated runtime state under a harness-owned ignored directory, keyed by a validated
instance ID. Record exact process/container/device identities, ports, project ID, database or
schema, volumes, and generated local config so teardown never discovers targets by a broad
pattern.

A readiness document should expose non-secret facts such as:

```json
{
  "contractVersion": 1,
  "fixtureVersion": "2026-08-24.1",
  "instance": "worktree-name",
  "mode": "isolated",
  "projectId": "demo-product",
  "capabilities": {"auth": true, "api": true, "notifications": false},
  "personas": [{"alias": "primary", "state": "populated"}],
  "data": {"groups": 1, "expenses": 3},
  "checks": {"schema": "ready", "auth": "ready", "api": "ready"}
}
```

Endpoints may be included when they are loopback-only and necessary for clients. Never include
tokens, cookies, service-account material, production connection strings, or secret values.

Readiness checks must assert semantics, not just liveness: current schema/migration revision,
expected persona count, backend user mapping, representative query results, derived state, and
the explicit local/mock/auth modes in effect. Make a failed seed fatal rather than letting the
stack appear ready without its personas.

Keep each semantic fixture contract in one source of truth. When a client consumes fixtures
from a version-pinned backend or package, that provider validates the records and authors the
fixture version, counts, states, and capabilities in readiness. The client harness validates
the readiness envelope and instance ownership, then returns those provider-owned values; do
not copy them into another repository where an ordinary dependency update can make them drift.

## Firebase and other identity emulators

- Give each product its own demo project ID and canonical export/seed. Do not reuse one auth
  namespace across unrelated apps.
- Keep the CLI, client and backend project IDs identical within an instance. Configure every
  consumer explicitly; do not depend on ambient CLI aliases.
- Prefer a checked-in deterministic seed program when provider-assigned IDs must feed backend
  records. A checked-in emulator export is useful when stable provider IDs matter, but the seed
  source remains authoritative and should be regenerable.
- Connect clients and server verifiers only in debug/development composition. Refuse emulator
  mode with production builds, production profiles, non-loopback hosts, or unsafe multi-tenant
  verification semantics.
- A native app's normal login surface must accept the fixture identity. A debug-only persona
  picker or launch argument may bypass repetitive typing, but it must still use the maintained
  auth/provider seam and be impossible in distribution builds.

## Acceptance matrix

Prove the smallest relevant matrix and make every row failable:

| Area | Required evidence |
|---|---|
| Fresh bootstrap | Empty harness-owned state reaches ready with no manual step |
| Repeatability | A second `up` or owned `reset` gives the same semantic fixture shape |
| Persona path | Each alias reaches its declared post-auth/onboarding state |
| Domain graph | Representative IDs resolve through maintained API/repository paths |
| Auth boundary | Expected token accepted; missing/invalid token rejected where enabled |
| Production guard | A production project/profile/host request exits before mutation |
| Isolation | Two instance IDs do not share ports or writable database/emulator state |
| Teardown | Only recorded owned resources are removed |

Add an isolated simulator/emulator assertion for a mobile surface and a headless harness check
to CI when its runtime cost is proportionate. Keep test-account instructions and the one-command
entry point in the nearest project `AGENTS.md` or README so future agents discover them before
trying manual signup.
