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

Apply **plan-work**'s tier and programme limits to the original request before
splitting it. Preserve its scope and authorisation. For T0, return the check
for planning only or let **plan-work** hand it to **build** once when authorised.
For T1/T2 planning only, skip to Plan T1/T2 work with the whole request.

## Choose the next result for an authorised T1/T2 build

Freeze the full ask once. Keep the goal, checks, exclusions, safety boundaries,
tier, shared decisions, dependencies and progress in one local
**orchestrate-queue** ledger. Leave later requirements pending there until needed.

- If the user requires a full plan first, give **plan-work** the whole request.
  Otherwise, give it only the smallest useful result you can demonstrate
  through the real entry point with a good and a bad input. Prefer one PR.
  Include only leaves needed for that proof, keeping independent ones parallel.
  Keep changes together when safety or the request requires it.
- If an unknown decides the approach, verify a spike before dependent work.
  Unless a full plan is required, plan that spike alone and use its evidence next.
- Give each result its own complete ask, `done_when`, slug and scratch directory.
  Carry forward at least the original tier and all relevant `red_flags`. Keep
  pending work out of the tree. Track prerequisites across plans in the ledger,
  never as cross-plan `depends`. Wait for them to land before starting dependents.

## Plan T1/T2 work

Run **plan-work** with these instructions for each plan, sub-plan and replan.
Reuse research, clarification, decisions and proof that still apply.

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

Batch confirmed blockers and focus repeat review on changes and unresolved risks.
At each checkpoint, if a confirmed must-fix recurs without new evidence, narrow
an incremental build to the smallest safe proof or deciding spike. Put separable
requirements back in the ledger as pending. If already minimal or a full plan is
required, tackle the blocker directly. For a disproved repeat, record the rebuttal
and count the round without changing scope or design. Preserve open findings,
dependencies and rounds across revisions, even if renamed. Recheck affected
work. Never invoke the limit remedy early.

At the Gate, check the cited comparison and complete plan above, confirm review
passed, require `plan-check` exit 0 on the root and every sub-plan, and verify the
planning checkout passes the status check. Hold dispatch and report any failure.
For planning only, return the reviewed tree and stop.

## Execute the authorised plan

For one leaf, run `build <owning-plan.md> <chunk-id>`, then return to the ledger.
For multiple leaves, use **orchestrate-queue** for dependency and contention checks,
bounded dispatch, supervision, independent acceptance and combined proof. Skip
tracker intake and updates. Dispatch only from the checked tree.

- Record each leaf by plan slug and chunk id with its owning plan path. Expand
  each `depends` edge at every level so all leaves under the dependent wait for
  all leaves under the prerequisite. Never build a split parent.
- Start eligible leaves concurrently in separate worktrees using the shared
  subagent pool. Coordinate one `build <owning-plan.md> <chunk-id>` per leaf.
  Hold conflicting work. Start dependents from the freshly fetched default
  branch only after all prerequisites merge. Refill free slots as work clears.
- Route replans through the planning section above. Recheck the tree and update
  dependencies and affected evidence before resuming those leaves.

After each wave, even one leaf, reconcile the ledger with the tree and evidence.
Follow **pr** through deployment and cleanup. Use the proof to choose and plan
the next pending result. Repeat until every leaf has merged with independent
evidence and the combined result passes all original checks, including bad inputs.
Report PRs, heads and proof. If blocked, identify all remaining work and what holds it.
