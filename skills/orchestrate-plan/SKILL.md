---
name: orchestrate-plan
description: Use when asked to plan and build one feature in parallel. Dispatch independent chunks to subagents and ship verified PRs.
---

# Plan and build one feature in parallel

Run **plan-work** on the original request. Preserve its scope and authorisation.
For planning only, return the plan or T0 check and stop. For authorised T0 work,
let **plan-work** hand the one-line check to **build** once.

For T1/T2, take the complete reviewed tree at the Gate. Dispatch nothing until
review passes, `plan-check` exits 0 on the root and every sub-plan, and the
planning checkout passes the status check. Report any unresolved failure.
For a single leaf, hand off to `build <owning-plan.md> <chunk-id>` and stop here.

## Schedule multiple leaves

Use **orchestrate-queue** for dependency and contention checks, bounded dispatch,
supervision, independent acceptance and combined proof. Skip tracker intake and
updates. Use the checked tree as the scope and a local ledger for progress.

- Record each leaf by plan slug and chunk id with its owning plan path. Expand
  each `depends` edge at every level so all leaves under the dependent wait for
  all leaves under the prerequisite. Never build a split parent.
- Start eligible leaves concurrently in separate worktrees using the shared
  subagent pool. Coordinate one `build <owning-plan.md> <chunk-id>` per leaf.
  Hold conflicting work. Start dependents from the freshly fetched default
  branch only after all prerequisites merge. Refill free slots as work clears.
- Route replans through **plan-work**, recheck the tree and update dependencies
  and affected evidence before resuming those leaves.

Reconcile the ledger against the current tree after each wave. Continue until
every leaf has merged with independent evidence and the combined result meets
the original acceptance checks, including bad inputs. Follow **pr** through
deployment and cleanup. Report PRs, heads and proof. If progress is blocked,
identify the remaining leaves and what holds each one.
