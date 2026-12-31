# Deliver an authorised request or saved plan

Interactive only. Keep the original goal, observable checks, exclusions, safety boundaries
and tier in every brief and replan. Use one local ledger for decisions, dependencies, proof and
pending requirements. Admit only requested work, prerequisites and confirmed blockers.

## Choose the next result

- For `build <plan.md>`, start with the saved tree below. For a new request, apply **plan-work**'s
  tier and programme limits before splitting. Run a mechanical T0 once through the single-chunk
  instructions with its Done-when check.
- For T1/T2, call **plan-work** for the full ask if requested. Otherwise start with the smallest
  useful end-to-end result, preferably one PR. Keep inseparable changes together. Prove a deciding
  spike before dependent work. Give each result a distinct slug and scratch directory and carry
  forward the original risk and tier. Track dependencies across plans in the ledger.

## Check the handoff before dispatch

1. Run `plan-check` on the depth-1 root and recursively on every sub-plan. For each split require
   its sibling file `<parent-slug>-<chunk-id>.md` with that slug, T2, depth one greater,
   `parent` equal to `<parent-slug>/<chunk-id>` and coverage of the parent's files and criteria.
   Refuse missing, malformed or mismatched plans. Quote the failure and never fall back to T0.
2. Compare each file, including prose and criteria, with its independently reviewed copy.
   Check the verdict and resolution under **plan-work**'s Gate. A valid structure alone cannot
   prove review. Return missing or stale evidence to **plan-work** for review of the current
   revision. Recheck the tree and hold dispatch until review and any blockers are resolved.
3. Identify leaves by owning file and local chunk id. Expand every dependency at each level
   so all leaves under the dependent wait for all leaves under the prerequisite. Include prose
   dependencies. Resolve conflicts and cycles before dispatch. Never build a split parent.

## Execute and verify

Run `build <owning-plan.md> <chunk-id>` for each leaf, including all refusal and evidence rules.
For multiple leaves use **orchestrate-queue**'s contention checks, shared pool, supervision and
acceptance rules. Skip queue intake. Give each worker a unique branch and worktree id across
active plans, even when two leaves share a local id. Start independent leaves concurrently
within the shared limit of ten agents. Refill slots as they clear. Start dependents from the
freshly fetched default branch only after all prerequisites merge.

Route replans to **plan-work**. Carry forward valid research, decisions and review rounds.
Recheck the tree, dependencies and affected proof before resuming. After each wave reconcile
the ledger with the merged heads and independent evidence. Follow **pr** through deployment
and cleanup. Exercise the real entry point with good and bad inputs and use the results to
choose the next pending requirement. Repeat until the combined result passes every original
check. Report PRs, heads and proof or identify remaining work and its blockers.
