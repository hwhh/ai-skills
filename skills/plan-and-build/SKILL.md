---
name: plan-and-build
description: Use when asked to plan and build one feature in parallel. Dispatch independent chunks to subagents and ship verified PRs.
---

# Plan and build one feature in parallel

Define the MVP up front as the smallest end-to-end result that meets every
requested requirement and mandatory safety and quality gate. Carry the goal,
observable checks, exclusions and rules below into every plan, replan and brief,
including T0 and single-leaf builds. Record exclusions in each plan's `out_of_scope`.

- Admit only requirements, necessary prerequisites and verified blockers.
  Under global triage, work beyond the MVP expands scope. Report only material
  risks outside it. Never keep or dispatch extras as follow-ups, tickets or waves.
- Get the smallest useful path working first. Exercise it with real and bad
  inputs, then fix observed gaps against the checks and retest.
- Preserve required reviews and gates. After a pass, nits or advisory suggestions
  alone warrant no edits or further review. Stop after proven delivery and cleanup.

Run **plan-work** on the original request. Preserve its scope and authorisation.
For T0, return the check for planning only or let **plan-work** hand it to
**build** once when implementation is authorised.

## Plan T1/T2 work

Apply these instructions within **plan-work** to each plan, sub-plan and replan.
Reuse research and clarification that still apply.

1. **Explore prior art.** Have scouts trace existing solutions in the repo first,
   then research maintained alternatives, relevant implementations and primary
   documentation. Stop when the evidence supports a choice and further research
   would not change it. Keep the usual critique of the ask.
2. **Choose an approach.** In the plan prose, cite the research and compare viable
   options against the goal, fit with the repo, risks and maintenance cost.
   Explain why the simplest sufficient option wins and what it gives up.
3. **Complete the plan.** Use the existing template to cover scope, design, risks,
   chunk dependencies, file ownership and which chunks can run in parallel.
   Specify acceptance checks with bad inputs, integration proof and delivery steps.
4. **Critique the plan.** Require a critic from a different model family than the
   plan writer for the existing plan review and any final delta check. Follow
   **plan-work** for resolving findings, re-review and round limits. If no such
   critic is available, report the block. Same-family approval cannot clear it.

At the Gate, check the cited comparison and complete plan above, confirm review
passed, require `plan-check` exit 0 on the root and every sub-plan, and verify the
planning checkout passes the status check. Hold dispatch and report any failure.
For planning only, return the reviewed tree and stop.

## Execute the authorised plan

For a single leaf, hand off to `build <owning-plan.md> <chunk-id>` and stop here.

For multiple leaves, use **orchestrate-queue** for dependency and contention checks, bounded dispatch,
supervision, independent acceptance and combined proof. Skip tracker intake and
updates. Use the checked tree as the scope and a local ledger for progress.

- Record each leaf by plan slug and chunk id with its owning plan path. Expand
  each `depends` edge at every level so all leaves under the dependent wait for
  all leaves under the prerequisite. Never build a split parent.
- Start eligible leaves concurrently in separate worktrees using the shared
  subagent pool. Coordinate one `build <owning-plan.md> <chunk-id>` per leaf.
  Hold conflicting work. Start dependents from the freshly fetched default
  branch only after all prerequisites merge. Refill free slots as work clears.
- Route replans through the planning section above. Recheck the tree and update
  dependencies and affected evidence before resuming those leaves.

Reconcile the ledger against the current tree after each wave. Continue until
every leaf has merged with independent evidence and the combined result meets
the original acceptance checks, including bad inputs. Follow **pr** through
deployment and cleanup. Report PRs, heads and proof. If progress is blocked,
identify the remaining leaves and what holds each one.
