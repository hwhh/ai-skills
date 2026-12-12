---
name: orchestrate-queue
description: >-
  Drain the requested software issue queue across successive waves, from project
  analysis through dependency planning, model/effort selection, isolated workers, and independently
  verified PRs with clean review loops. Use when asked to orchestrate subagents across
  a backlog, remediation sweep, or several queued changes. For one change use
  build or debug-issue; for tracker administration use ticket-flow.
---

# Orchestrate a queue — drain the assigned work, then stop

The orchestrator owns the whole requested queue, scheduling, and acceptance. Workers own
bounded changes through their PR review loops. A completed worker or wave is an intermediate
result; the orchestrator continues until the execution queue is drained. A worker saying
"done" or a green bot check is a claim to inspect.

## Route to the existing owners

Load skills when their phase begins rather than loading every worker's playbook upfront:

| Responsibility | Skill |
|---|---|
| Project map and supported implementation path | **plan-work** scouts |
| Tracker triage, dispatch labels, merge order, and ticket closure | **ticket-flow**, when using a tracker |
| Delegation budget, model tier, effort, and minimal briefs | `rules/global.md` Delegation, before spawning |
| One worker's implementation and isolation lifecycle | **build**; **debug-issue** first for defects |
| PR creation and feedback convergence | **pr** |
| Orchestrator's checks of load-bearing claims | **critique**; `/code-review` for a needed diff audit |
| Direction check at each wave end and before a deploy; proof before done | **course-check** |

Use **plan-work** if the programme needs a staged plan beyond the queue ledger.
Do not duplicate its plan with a second tracking system.

## 1. Fix the scope and inspect the queue

State the required software outcome, quality bar, non-goals and delivery endpoint, then
enumerate the initial queue, reading every page of tracker results. A project queue link without an explicit item filter means every unresolved item in
that project at intake, including Backlog. Record the IDs before dispatching. Honor user
exclusions; do not invent a narrower goal around the easiest or highest-priority items.

Every selected implementation item must reach an independently accepted PR, merged at the gate
(`pr-ready` exit 0 plus a verifier) by the session that owns it, unless a red flag or named blocker
stops it. Deployed and tracker Done remain separate outcomes owned by **ticket-flow**. Track duplicate/non-issue and authorized accepted-limitation
dispositions with evidence.
PR readiness, integrated development behavior, release and tracker Done are distinct: prove
the endpoint the user actually requested, not merely the count of PRs.
Blocked, deferred, unscheduled, or unassigned original items still count as remaining work;
listing them in a handoff does not satisfy the finish line.

Read applicable project instructions and the actual queue items, linked reproductions,
existing PRs, and ownership. Map the project broadly (**plan-work** scouts), then inspect
each candidate's relevant code, callers, tests, and shared abstractions. Do not turn issue
titles or an audit's proposed remedies directly into worker assignments.

- Dedupe symptoms and check whether an existing PR already owns the change.
- Separate confirmed fixes, diagnosis work with an unknown cause, and owner decisions.
- Translate each selected item into observable acceptance criteria and a bounded scope.
- Classify new discoveries against the original goal using the discovery gate below.
  A real follow-up waits for the follow-up wave; it does not join the original queue.

Keep original queue membership separate from newly discovered follow-ups. The discovery gate
controls additions; it cannot demote an original ticket to optional work. Priority, size, and
dispatch labels affect scheduling, not membership. Apply the project's authorized dispatch
procedure to selected tickets; a conflicting permission or policy is a visible blocker, not
permission to omit the ticket. A disposition must record evidence, impact, rationale and the
authorized decision owner. Reducing the user's required outcome or quality bar needs their
approval unless that specific choice was already delegated. A worker cannot waive an item.

For tracker work, use **ticket-flow**'s triage and eligibility contract. Without a tracker,
keep a compact local ledger; creating or editing external tickets is not implied by planning.
If queue access is unavailable, report that gap and continue project analysis without
inventing queue contents.

### Discovery gate — validate the issue and decide whether to act

Workers confer with the orchestrator before filing a newly discovered issue or starting
work on it. Send a compact proposal: observed behavior and evidence, reproduction or relevant
code path, impact on the original goal, possible duplicate, and recommended disposition.
The orchestrator applies **critique** to the claim before agreeing it is an issue;
worker confidence, reviewer repetition, and an attractive improvement are not defect evidence.
Use a bounded check proportional to impact, not a fresh audit of adjacent systems.

Decide separately **is this a real issue?** and **must it be fixed in this run?**:

| Disposition | Decision | Action |
|---|---|---|
| Fix now | Confirmed defect that prevents the original goal or makes its result wrong | Add a bounded blocker with acceptance criteria; dispatch only within the existing budget and generation limits |
| Replan | Evidence invalidates a foundation, design assumption or dependency | Update the affected DAG, acceptance criteria and briefs; reverify the foundation and invalidated proof before dependents continue |
| Follow-up | Confirmed issue worth its cost; the original goal can be met without fixing it | Record it with a priority and no dispatch label for the follow-up wave; continue the current assignment |
| Accept limitation | Real limitation can remain within the agreed outcome/quality bar, or the authorized owner approves the trade-off | Record impact, evidence, rationale and decision owner; do not imply the defect was fixed or silently weaken a requirement |
| Owner decision | A product/policy trade-off, scope expansion, live data or authority the run lacks needs the user, even if also worth doing | Record the question and recommendation; do not assign a fix |
| Unverified / noise | Evidence does not establish an issue, it never occurs in real inputs, or it is not worth its cost | Keep an uncertainty in the report if relevant, or drop it; do not manufacture a defect ticket |

When tracker writes are authorized, either the orchestrator or an agreed worker may create
or update the issue in the existing Linear project after this decision. Use **ticket-flow**
to dedupe, record the evidence and disposition, and apply the project's state/label rules.
The orchestrator checks its own discoveries too. Filing an issue does not authorize fixing
it now, promoting it to a blocker, or spawning another agent. If the orchestrator is unavailable,
the worker returns the proposal, continues unblocked assigned work, and reports any blocked
acceptance criteria. It does not expand its assignment or claim those criteria are met.

## 2. Model dependencies and contention

Maintain one ledger in the existing task log or scratch plan:

```text
Item | Acceptance/proof | Dependencies/overlap | Owner/worktree | Tier/effort | State | PR/head/evidence
```

Use states such as planned, ready, running, in review, accepted, disposed, and blocked.
Disposition evidence distinguishes a fixed/accepted implementation from a duplicate, non-issue
or accepted limitation; a Backlog move alone is never a disposition.
Keep the ledger small enough to resume from it; update it when evidence changes the plan.
"Accepted" means the orchestrator verified the PR contract, not that the ticket is Done.
An original ticket deferred to a later wave remains pending in this ledger. Complexity calls
for decomposition or diagnosis, not deferral out of the run. A later batch of the original
queue is not a new generation of discovered work.
On resume, confirm ownership, current heads, and linked evidence before carrying acceptance
forward. A previous worker or orchestrator's verdict alone is not proof; missing artifacts
leave the item in review until its acceptance criteria can be checked.

Build a DAG only when ordering needs it. An edge means a real prerequisite: shared API,
schema, migration head, generated contract, or a change that needs another change's behavior.
Keep scheduling conflicts separate: two otherwise independent edits to the same module may
need serial ownership without a semantic dependency. Priority alone creates neither edge.
Resolve cycles by correcting the decomposition or combining one inseparable concern; do not
dispatch mutually waiting workers.

Mark foundations that multiple items depend on: shared contracts, domain invariants,
authorization/data boundaries, migration lineage and development harness readiness. Attach a
failable check and verify each before building its dependents; do not refactor unrelated
foundations. Have an allocated challenger examine the plan and strongest failure cases.
When evidence invalidates a design, revise affected dependencies, criteria and briefs, pause
only affected work, and recheck invalidated proof before continuing.

Follow **ticket-flow**'s default-branch policy: a dependent implementation waits for its
prerequisite to merge, then starts from the freshly fetched default branch. Do not stack
branches or assume an accepted but unmerged PR is already in the base. Independent work can
continue while a prerequisite awaits its merge gate. Report the held dependency at handoff.

## 3. Dispatch bounded work

Apply the delegation limits in `rules/global.md`. A large queue does not authorize one fresh
agent per item: reuse idle workers within the total agent budget, or handle work sequentially.
The agent-count limit is not a ticket or wave limit. Reuse the same workers for further
assignments, or do remaining work yourself; do not stop after the first group returns.
Use one shared collaborating pool across orientation, planning, implementation, runtime
proof and acceptance: context/implementation and independent challenge roles. Assign peers
from that pool to each item's **build** lifecycle instead of spawning a new nested
team per ticket. The orchestrator coordinates exchanges and verifies stage artifacts.
Count workers, reviewers, and nested spawns against that budget. If subagent tooling is
unavailable, execute eligible items sequentially and retain the same acceptance contract.

Select both model tier and reasoning effort for the next assignment. Default to mid tier
and moderate effort. Mechanical, fully specified work can use the small tier and low effort;
ambiguous or consequential reasoning may justify higher effort. Planning, plan critique and
diff critique: frontier tier at high effort, critics from the other model family (`rules/global.md`).
Record the reason
for an escalation. Use the runtime's actual options; do not claim to select an unavailable
model or effort setting.

Dispatch only eligible, unowned work whose prerequisites are satisfied and whose edits and
mutable runtime state do not collide with active workers or unmerged PRs. Serialize shared
migration lineage even when the earlier worker has finished. Each mutating assignment gets
a fresh worktree per **build**. Reusing a worker does not mean reusing its old branch.

In addition to a minimal self-contained brief, include:

```text
Item/goal: ID or local reference, requested outcome, out-of-scope boundary
Context: relevant paths, observed evidence, prerequisite commits, project instructions
Ownership: fresh worktree/branch, allowed changes, no nested delegation unless budgeted
Proof: acceptance checks, project gate, runtime/data isolation requirements
Lifecycle: full build acceptance plan, independent review, isolated dev/E2E and
           negative-case evidence, then **pr** to a current-head green `pr-ready`;
           merge at the gate (`pr-ready` exits 0 plus a verifier); release per existing authorization
Discoveries: confer with the orchestrator before filing or fixing new issues;
             agreed follow-ups may be filed in Linear, but remain outside this assignment
Return: PR URL + head SHA; criteria → evidence; gate/reviewer result; residual blockers;
        off-task discoveries in one line; owned runtime cleanup status
```

A diagnosis assignment returns the reproduction and cause or an explicit unknown. It does
not pretend to be a completed fix; approve its bounded implementation scope in the ledger
before it proceeds to the PR lifecycle.

## 4. Supervise through review, without conversational polling

Use event-driven agent completion and one blocking check watch, such as **agent-wait**, per
active wait. Keep working on independent items while a worker owns its implementation and
review loop. Do not repeatedly query unchanged agent or CI status.

When blocked, record the actual mechanism and the smallest needed decision or prerequisite.
Reuse the worker with a narrow follow-up for a verified correction; do not spawn renamed
replacement agents to seek agreement. Honor **pr**'s convergence limits and escalate
deadlocks with evidence. A missing reviewer, failed gate, or unavailable environment is a
visible gap, never a clean return manufactured by skipping the check.

## 5. Accept the PR independently

The worker stays in review until all of these hold:

1. The PR targets the intended default branch, and its current head SHA matches the returned
   diff and evidence. Required CI and the configured reviewer completed for that head; every substantive comment was assessed and answered per **pr**. Confirmed
   defects are fixed and all review threads are resolved with evidence or reviewer/owner
   acceptance. Pending checks, unresolved correctness questions, and red reviews
   prevent clean acceptance even when the worker disagrees with them.
2. Inspect the actual diff against the issue and acceptance criteria. Follow
   **critique** on load-bearing claims; use `/code-review` when a dedicated audit
   adds coverage. Confirm that the PR does what it claims, stays in scope, and reuses the
   project's established abstractions. Do not commission a second general reviewer merely
   to repeat the worker's review loop.
3. Inspect the test/runtime artifacts. Prefer targeted integration tests for changed
   boundaries and end-to-end checks for changed user journeys; exercise meaningful failures
   and the original reproduction for defects. Verify the real changed entry point in its
   owned development runtime; static tests or a screenshot alone do not prove a whole journey.
   Scale evidence to risk. Repeat a check when its artifact is missing, stale, or cannot establish the criterion, not every check by rote.
4. Owned runtimes are torn down when evidence is captured; the open PR's worktree and branch
   remain available for review fixes.

If no automated reviewer is configured, `pr-ready` exits 3 (terminal, see **pr**): report it and
stop, rather than claiming a clean automated review loop. Distinguish verified implementation from
clean PR acceptance.
A later push invalidates affected acceptance evidence and requires the
current head's checks and review again.

## 6. Check the combined result and hand off

For interacting PRs, use **pr**'s `integrate` recipe: combine the intended heads
in dependency order in a disposable worktree and run the relevant integration/end-to-end
checks plus the project gate. Per-PR green does not prove the combined result. Keep this
measurement branch local, record exact heads, and return repairs to the owning PR. A changed
head invalidates affected combined evidence. Skip this extra runtime for independent edits
whose behavior cannot interact.

End each wave with the ledger verdict: accepted PRs with evidence and merge order, remaining
blockers/dependencies, owner decisions, and one batched follow-up list. This is a progress
update, not the final response. Run **course-check** `direction` and answer every finding, then
refresh the queue and dispatch the next eligible original item or approved blocker, or, once those are drained, follow-up. A larger
accounting/architecture item gets its own bounded plan; "later wave" means continue this run with that wave, not leave it for another session.

### Completion gate — prove the execution queue is empty

Before the final success response, reconcile the ledger with a fresh, fully paginated tracker
read and inspect current PR heads/evidence. Account for every original ID and every newly
admitted blocker. Report total, accepted/disposed, and remaining counts plus the follow-ups
recorded for the last wave. Declare drained only when remaining is **zero**: each selected
item has reached the agreed endpoint or has an authorized, evidenced duplicate/non-issue/
accepted-limitation disposition. Also prove the required software outcome and quality bar,
including combined development behavior for interacting items. An empty execution count
alone cannot establish that the software works.
Moving a ticket to Backlog, removing its dispatch label, or omitting it from the next wave
does not reduce that count. A worker's deferral is not a scope change.

If workers or checks are active, wait using the host's event-driven facilities and continue.
If all remaining work needs a decision, a blocked merge gate, or an unavailable external dependency,
request the exact action and keep the queue marked **incomplete / blocked**; resume it when
unblocked. Continue independent work first. A user-set hard time/token limit or interruption
requires an honest resumable checkpoint with all remaining IDs, not a claim of completion.
Do not interpret an agent allocation limit or a completed wave as an overall execution limit.

**Terminal state is the drained queue plus one follow-up wave.** Once the gate passes, the
recorded follow-ups are a fixed list: drain it in as many batches as overlap requires, within the
original authority and budget and through the same lifecycle; their acceptance criteria join the goal
that checkpoints measure against. Rerun the completion gate over that list, every ID accounted for,
then stop: each has reached the same endpoint as an original item (deploy and post-deploy included), was dropped with its reason, or waits
on a named owner decision or outside blocker. What that wave turns up goes to the owner. Original
Backlog entries must already be accounted for. Do not hunt for more issues to keep the programme
alive. New findings neither silently expand the queue nor excuse leaving it half done.

Agents merge, or arm `--auto`, only once `pr-ready` exits 0 and a verifier signs off
(**pr**); release follows the repo's own deploy path (**pr** §6). Local isolated development
deployment is part of worker testing. Preserve existing standing authorization. Do not close
tickets solely because a worker returned or a PR was accepted; **ticket-flow** owns closure. Preserve open-PR worktrees
for review and clean up owned measurement artifacts.
