---
name: ticket-flow
description: >-
  Tracker tickets (Linear, GitHub Issues, Jira) from finding to Done so the backlog converges: one deduped ticket per root cause, triage into blocker / follow-up / decision, dispatch gated on a label, merge order across PRs, post-deploy steps, close on evidence. Not for one change with no ticket.
---

# ticket-flow — tickets that converge

A tracker turns findings into work. Without a contract it also turns every agent report
into *more* work, and loses whatever doesn't fit a PR. Each rule below exists because its
absence went wrong:

- One failed production run grew into 23 tickets and 44 PRs in a day: every filed finding
  carried the dispatch label, and every agent's findings became the next wave.
- Manual steps owed after deploy lived only in one agent's memory, and none had been run.
- A stacked PR merged into its parent's dead branch. The tracker auto-closed the ticket as
  Done while the code never reached main.
- Two parallel PRs each added a migration off the same head, and the release preflight
  failed on two heads.
- Decision tickets went to a dispatcher, which parked a worker on a question while it held
  a capacity slot.

This skill is the procedure behind the triage line in `rules/global.md`.

## Project values live in the project

This skill names *roles*. Each project records the concrete values once, in its agent guide
(`AGENTS.md` / `AGENT.md`), under a **Tickets** heading:

- the tracker, team and projects, and what each project holds;
- the label names for each role:
  - **dispatch label**: eligible for an agent or dispatcher;
  - **size labels**: with estimates and model routing;
  - **decision label**;
  - **post-deploy label**;
  - **type labels**;
  - **area group**, if the project has one;
- the dispatcher's real eligibility rule — which states and labels it picks up, and whether
  it reads priority. Read the dispatcher's config; never assume;
- how a merge reaches production (deploy on merge, or a manual release) and who may merge.

If that section is missing, ask for these values once and propose adding it.

When the user assigns a project queue, every selected original ticket is in scope, including
Backlog unless explicitly excluded. The blocker/follow-up triage below controls discoveries
made during that work; it must not turn an original ticket into an optional follow-up.
Dispatch labels control how a ticket starts, not whether it is owed. Resolve its scheduling
through the authorized project workflow, or report the conflicting policy as a blocker.

## States and what each promises

| State | Promise |
|---|---|
| Backlog | Recorded, not scheduled. Follow-ups until the original queue drains, and decisions waiting on the owner. |
| Todo | Scheduled for the current goal. |
| In Progress | Someone owns a branch carrying the ticket ID. |
| In Review | PR open, **or** merged with Done evidence still owed (deploy, post-deploy steps). |
| Done | Closed with the evidence in **Close**. |
| Canceled / Duplicate | Evidenced reason or original link; accepted limitations also record impact, rationale and authorized decision owner. |

## 1 · File — one deduped ticket per root cause

- **Dedupe first.** Search the whole workspace, Done and Canceled included, by symptom,
  root-cause symbol and file path. On a match, add the new evidence there as a comment
  (reopen it if it regressed). Never file a second ticket.
- **One ticket per root cause.** Three symptoms of one mechanism are one ticket that lists
  all three. Batch low-severity nits into a single ticket.
- **Only confirmed defects.** An observation without evidence stays in the report or log.
  An open question about the cause is a diagnosis task, not a fix ticket.
- **Confer before filing discoveries during an orchestrated run.** The worker proposes the
  evidence and disposition; the orchestrator checks whether it is a real issue and whether
  it blocks the original goal. After agreement, either may file in the authorized tracker.
  Filing a follow-up does not add it to the current wave; the follow-up wave (**Dispatch**) picks it up.
- **Body template**, so a cold reader or a dispatched worker can act on it alone:

  ```markdown
  **Source:** <run / audit / PR id and commit>
  ## Observed
  <the evidence — query, log line, value — in a form someone can re-run>
  ## Root cause
  <mechanism with file:line; smallest reproduction>
  ## Acceptance criteria
  - [ ] <checkable outcome, including the regression test>
  ## Out of scope
  <what this ticket deliberately leaves alone>
  ## Post-deploy
  <manual steps after deploy, each with its expected result — or "None">
  ```

- **Labels at filing:** one type, one size with its matching estimate, and one area label if
  the project uses an area group. **The dispatch label is not a filing default.** Triage
  decides it.
- **Relations:** `blocks` for real ordering — that's the one dispatchers honour, and most
  ignore priority and "related". Use "related" for context only.

## 2 · Triage — the class sets state and labels

Classify every new ticket against the current goal, the finish line stated up front:

| Class | Test | State | Dispatch label | Also |
|---|---|---|---|---|
| **Blocker** | Stops the goal, or makes its output wrong | Todo | Yes, once root cause and acceptance criteria are written | `blocks` the goal ticket; High or Urgent |
| **Follow-up** | Real and worth its cost, but the goal is met without it | Backlog | Only in the follow-up wave | Acceptance criteria, and a priority to order that wave |
| **Decision** | Needs the owner, even if also worth doing: policy, money, live data or its deletion, authority the run lacks, product trade-offs, anything with no right answer in the code | Backlog | **Never** | Decision label; the question, the options and a recommendation open the body |
| **Noise** | Never occurs in real inputs, or not worth its cost | — | — | Not filed |

- **The dispatch label is the gate.** Many dispatchers treat Backlog as eligible, so state
  alone holds nothing back. To park a ticket, remove the label.
- **Promotion needs evidence or the owner's scope decision.** A worker never promotes its
  own finding. The orchestrator may classify it as a blocker only after verifying that it
  prevents the original goal; other promotions, the follow-up wave aside, require the owner's say-so.
- **Accepted limitations are decisions, not fictional fixes.** Record the verified behavior,
  affected acceptance item, impact, rationale, decision owner and evidence. The orchestrator
  may accept an off-goal nonblocker within the agreed quality bar; waiving an assigned criterion
  needs the user's authorization unless explicitly delegated. Use the project's canceled/
  accepted-risk state, not Done-with-a-fix. Its disposition remains visible in reconciliation.
- **Replanning changes the route, not the owed outcome.** When a discovery invalidates a
  foundation/dependency, update the DAG, acceptance criteria, ownership and proof; reverify
  affected foundations before their dependents proceed. Do not label difficult original work
  a follow-up to avoid it.
- **Decisions are asked, not dispatched.** Put one question, its options and your
  recommendation to the owner. Record the answer on the ticket, then rewrite the ticket as
  implementable work (or cancel it) and drop the decision label.

## 3 · Dispatch — one bounded wave at a time

- **A wave is the next eligible batch of assigned work.** Cap active agents at the
  budget and dispatcher capacity, then reuse them for subsequent tickets. An original queue
  item is not excluded merely because it is not a newly discovered blocker.
- **Plan overlap before starting.** List the files, modules and migrations each ticket will
  touch. Two tickets on the same file, or two that each add a migration, are serialised with
  `blocks` or given to one worker. PR branches are never stacked.
- **Brief each worker as in `rules/global.md`**, and add:
  - the ticket ID and URL;
  - the goal;
  - "the branch and PR title carry the ticket ID";
  - "propose new findings to the orchestrator before filing or fixing them; after agreement,
    you may file authorized follow-ups, but do not implement them or open PRs for them";
  - "use build's full acceptance/independent-review/dev-E2E/evidence lifecycle;
    finish only at a green current-head review loop with every thread resolved; merge at
    the gate (`pr-ready` exits 0 plus a verifier); respect existing release authorization".
- **Mark ownership.** Move the ticket to In Progress when work starts, and make sure the
  branch and PR are linked on it.
- **One generation.** The orchestrator triages what the wave returns, not the worker. New
  blockers to the *original* goal join the next wave; everything else worth doing is filed as a
  follow-up. Once the original queue is drained, that list is fixed: drain it as the follow-up
  wave, moving each ready batch to Todo with the dispatch label, in as many batches as overlap
  requires, within the run's original authority and budget.
  What it turns up needs the owner. Further waves of the already
  assigned queue are not new generations; keep executing them.

## 4 · Ticket ↔ branch ↔ PR

- Branch names and the ticket ID in the PR follow the `pr` skill; the ID makes the tracker
  auto-link it and shows a dispatcher the ticket is taken.
- Normally one ticket gets one PR:
  - tickets fixed by one root-cause change share a PR that lists every ID;
  - a ticket that needs several PRs gets sub-tickets.
- A ticket whose PR closes unmerged goes back to Todo, with a one-line reason.

## 5 · Merge — an order, not a race

- Every PR targets the default branch. Dependent work waits for its blocker to merge, then
  branches from the updated default branch.
- When a wave is ready, write its **merge order**: blockers first, then by overlap, so
  that each later PR merges cleanly. Each PR's owning session merges it at the gate, in that order.
- After each merge, every open sibling in the wave merges the default branch (a merge
  commit; never force-push), re-parents any migration onto the new head, and re-runs its
  gate. **pr**'s stale-base section has the mechanics.
- An agent may merge, or arm `--auto`, only once `pr-ready` exits 0 and a verifier signs off;
  never `--admin`, `gh api …/merge` or a push to main.

## 6 · Deploy and post-deploy

- A merged PR is not a delivered fix. Know how the project deploys.
- A ticket whose `## Post-deploy` section isn't "None" gets the post-deploy label when it is
  filed, and stays In Review after merge.
- After deploy, run or hand over the steps exactly as written, using a dry run or check mode
  before applying wherever the step offers one. Record actual against expected on the ticket,
  then remove the label.
- The tracker, not an agent's memory, holds what's owed: filtering on the post-deploy label
  lists every outstanding step. Clear it before any run that depends on those fixes.

## 7 · Close — Done needs evidence

Move a ticket to Done only when all of these hold, recorded in one closing comment:

- the PR's merge commit is on the default branch. "PR merged" isn't enough: a PR merged
  into a dead stacked branch reports merged too;
- each acceptance criterion is ticked with its evidence (test name, query result, log line),
  and a **course-check** `proof` record shows the real entry point run with a bad input;
- it is deployed, if the project deploys, and the post-deploy steps are verified;
- each discovery has a recorded disposition: follow-ups are filed and linked; ones found during the
  follow-up wave go to the owner as decisions.

Prefer setting the tracker's merge automation to move tickets to In Review, not Done. Where it
must auto-close on merge, check these afterwards and reopen if any fails.

## 8 · Converge — end every wave with a verdict

Report progress between waves, then continue eligible assigned work. A wave verdict is not
permission to end a queue-draining task while original items remain. Before declaring the
queue drained, **orchestrate-queue** requires complete tracker/ledger reconciliation.

Before starting another wave, report:

1. **The goal:** met or not, with the evidence.
2. **Blockers closed and opened this wave.** If discoveries outpace resolutions, pause new
   admissions and take the growth to the owner; continue independent original tickets.
   A genuine blocking decision leaves the queue incomplete, not drained.
3. **PRs ready to merge, in merge order.**
4. **Post-deploy steps owed.**
5. **Decisions waiting on the owner:** one line each, with a recommendation.
6. **Follow-ups filed this wave:** one line each, with a recommended priority.

Then run **course-check** `direction` and answer every finding before the next wave starts.

## Quick checklist

- [ ] The goal and its finish line are stated; every ticket is triaged against them
- [ ] Deduped across the whole workspace; one ticket per root cause; template filled
- [ ] The dispatch label is on authorized assigned work or confirmed newly admitted blockers;
      follow-ups wait for the follow-up wave; unresolved owner decisions are never dispatched
- [ ] Decisions carry the decision label and a recommendation, and are never dispatched
- [ ] Overlapping files and migrations are serialised; no stacked branches
- [ ] Branch and PR carry the ticket ID
- [ ] The merge order is written and handed over; siblings are refreshed after each merge
- [ ] Post-deploy steps are labelled, run, and recorded on the ticket
- [ ] Done only with the merge commit on the default branch plus evidence for each criterion
      and a **course-check** `proof` record
- [ ] Each wave ends with the six-part verdict and an answered **course-check** `direction`

---

**See also:**
- `rules/global.md`, "Triage discoveries": the rule this skill applies;
- **orchestrate-queue**: project/code analysis, dependency scheduling, and independent PR acceptance;
- **pr**: each PR's path to merge-ready.
