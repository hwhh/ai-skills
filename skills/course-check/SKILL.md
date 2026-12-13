---
name: course-check
description: >-
  Guard rails for long agent work. direction: a fresh critic with no shared context tries to break the orchestrator's path against the goal and its gates; every finding is answered. proof: run the real end-to-end with a bad input before calling anything done, tied to the gate it serves.
---

# course-check — stay on course, prove progress

Long autonomous work drifts in two ways. The orchestrator optimises what is in front of it and
loses the goal: it hardens, adds rules, polishes the pipeline, and reports activity as progress.
And "done" becomes an assertion: unit tests pass, a reviewer approved, nobody ran the thing.
This skill is two forced pauses against those failures. Both are adversarial by default and
both produce a record someone else can check.

- **`course-check direction`**: a critic that did not do the work reads the goal, the gates, the
  evidence and the plan, and tries to show the path is wrong. The orchestrator answers every
  finding.
- **`course-check proof`**: before a chunk is called done, the real end-to-end runs through the
  real entry point, with a bad input, and the result is tied to the gate it serves.

Read-only on the code. Write verdicts and proof records only to the evidence destination in the
project values, or the existing PR evidence comment or record for unticketed work. Do not create
a second tracker.

## Project values live in the project

The project's agent guide (`AGENTS.md`) records, under a **Course** heading:

- **the goal**, in the owner's words, and where the full statement lives;
- **the gates**: the checkable Done-when list the goal is measured by, each with its bad input,
  and the ticket or document that holds them;
- **the priorities**, in order, so a conflict between two goals has an answer;
- **live evidence**: where the real numbers come from (a metrics endpoint, the database, the
  event log, CI history), so a critic can read them without asking;
- **where verdicts and proof records are posted** (an epic, a status page).

If the section is missing, use the run's stated scope instead (orchestrate-queue §1's outcome
and quality bar, or ticket-flow's goal and finish line), list the missing values under "Not
checked", propose adding the section, and keep going. Ask the owner only when no goal is stated
anywhere: never run `direction` against a goal the critic has to guess.

## When to run

| Trigger | Mode |
|---|---|
| End of every wave (ticket-flow §8), before the next starts | direction |
| Before every deploy or release of the system being built | direction, then proof of what ships |
| On a cadence (daily or weekly) from a fresh session, scheduled by the owner's tooling | direction |
| The owner asks "are we on track?", "is this the right direction?", "what have we actually built?" | direction |
| Before a chunk, ticket or PR is called done, deployed or "works" | proof |
| Before a status update claims a gate passed | proof, cited |

A cadence run is a fresh session with no history: it reads the project values and the tracker,
then runs `direction` exactly as below.

## direction

### 1. The orchestrator writes the path statement

At most 20 lines, facts only, no narrative. Write it from the tracker, git and the live numbers
at the moment of writing, not from memory of the day: a stale head or a "not yet" that already
happened is itself a finding. The critic reads the same sources.

```
Goal: <one sentence, owner's words>
Since last check: <date> → <date>
Done (merged, deployed): <item → gate it serves → proof record link>, one per line
In flight: <item → gate → why now>, one per line
Next: <item → gate → why before the others>
Added: <rules, checks, states, flags, reason codes, prompt lines, tests that pin wording; counts>
Deleted: <same categories; counts>
Lines: <production +a/−b (net), tests +c/−d (net), from the last check's commit to the current default-branch head; name both commits>
Numbers: <each gate's live measure now vs last check>
Owner blockers: <one per line>
```

### 2. A fresh critic tries to break the path

Use the read-only `reviewer` agent (on Codex, a fresh read-only subagent). Never the orchestrator itself, never an agent that holds the
conversation. Brief it with: the project values (goal, gates, priorities, evidence sources), the
path statement, read access to the repo, tracker and live evidence, and the questions below. Say
that Bash can still write and it must not.

The critic answers each question with evidence (file:line, a query and its result, a ticket, a
commit), or "no finding". A finding without evidence is dropped. Its stance is a sceptical
owner who is paying for this and would cancel anything that does not move a gate.

1. **Goal fit.** For each item done, in flight or next: which gate moves if it lands? If none,
   why is it being done at all?
2. **Evidence, not assertion.** For each "done": open the proof record and the artifact. Was the
   real entry point run? Was there a bad input? Does the thing exist on the default branch and in
   the running system, or only in a PR?
3. **Direction of the numbers.** Compare each gate's live measure with the last check. Which got
   worse? Which has not moved in two checks? Rework, parks, lead time and idle time count.
4. **The ratchet.** List what was added since the last check: rules, checks, states, flags,
   reason codes, prompt lines, tests that pin wording. For each: what concretely breaks without
   it? If nothing, it is drift.
5. **Simplest path.** Is there a smaller change that passes the same gate? Is anything being
   built that an existing tool, package or the project's own code already does?
6. **Priority inversion.** Is anything lower on the priority list being done while something
   higher is red? Is a feature being added while a correctness or self-healing gate fails?
7. **Reach.** Is the work making the system more specific to this repo, this host or this owner
   when the goal says the opposite?
8. **The orchestrator.** Is it reporting rework as completion, process work as progress, or
   narrating confidence? Has a hard original item quietly become a follow-up? Does the path
   statement match the tracker and git?
9. **The blind spot.** What has nobody measured? What would the owner be most unhappy to
   discover in a month?

### 3. Verdict

```
Verdict: on course | drifting | off course   (one line why)
Findings, ranked:
  F1 <claim> — evidence — what to do (stop, replan, delete, measure)
  …
Gates moved since last check: <list>; not moved: <list>; worse: <list>
Not checked: <what the critic could not read or run>
```

"On course" with no findings is a valid verdict and takes three lines. Manufactured findings are
a defect in the critic, the same as missed ones.

### 4. The orchestrator answers every finding

Each finding gets exactly one of:

- **Accept:** what changes, with the ticket or diff that carries it.
- **Rebut:** the evidence the critic missed. A rebuttal without evidence is an accept.
- **Escalate:** a decision the owner has to make, as a question with options and a
  recommendation (ticket-flow's decision class).

Post the path statement, the verdict and the answers together where the project values say.
A finding never disappears without one of the three. If the critic and the orchestrator disagree
twice on the same point, the evidence decides it, not a third round: accept or rebut on the record, and
escalate only a decision on the **Ask only for** list in `rules/global.md`.

## proof

A chunk is done when its runtime proof is recorded against the gate it serves. Not when its
tests pass, not when a reviewer approved it, not when the PR merged. What counts as runtime proof,
including the bad input and the nothing-to-run case (docs, tooling, config), is build's
[evidence tiers](../build/references/evidence-tiers.md); this record adds only the delivery state
and the gate.

### The proof record

Post it where the project values say; for unticketed work, use the existing PR evidence comment
or record. Link it from the existing epic when applicable.

Match the record to the authorized endpoint. For premerge proof, state **premerge** and identify
the exact tested PR head or source revision; no merge commit or ticket closure is required.
A claim of merged, deployed or tracker Done requires the corresponding actual merge commit,
deployment evidence or ticket closure record. Proof does not authorize merge, deploy or closure;
perform those only when included in the authorized endpoint and their own gates pass.

```
Built: <what, in one line; PR or source and exact tested revision>
State: <premerge; or actual merge, deployment and closure artifacts for the delivery claimed>
Run: <the exact commands, on what state>
Shows: <the observed behaviour, with the bad input's outcome>
Serves: <gate G / priority P from the project values>, because <one line>
Not covered: <what this run does not prove>
Evidence: <links to logs, CI, screenshots, query output>
```

If "Serves" cannot name a gate or priority, stop and ask why the work was done. That is a
`direction` finding, not a wording problem.

### Pause points

Run `proof` before: moving a ticket to Done; deploying; writing "works", "fixed" or "live" in a
status update; closing a wave. If a chunk's proof would be the same as its unit tests, the chunk
was sized wrong or the tests are the entry point: say which.

## Anti-patterns

- The orchestrator runs `direction` on itself, or briefs the critic with conclusions instead of
  evidence sources.
- A path statement that lists only wins. The critic reads the tracker; omissions are findings.
- "On course" because the plan is being followed. The question is whether the plan moves a gate.
- A proof record written from memory of a run, or from a run on a branch that then changed.
- Answering a finding by adding a rule, a check or a test that pins wording. The default answer
  to drift is to delete, not to add.
- Running `direction` so often that it becomes the work. Wave boundaries and deploys are the
  cadence; between them, build.

## Stop

Stop when every finding has an answer and every chunk called done has a proof record. Do not
reopen a settled decision without new evidence. Do not turn a verdict into a new backlog: a
finding is a change to the path, or it is noise.

---

**See also:** `critique` breaks one claim at one moment and ends; `direction` is a standing check
of a path over time, with a statement the critic can falsify and findings the orchestrator must
answer. `ticket-flow` §8 is the wave verdict this feeds; `build` holds the evidence tiers the proof
record cites.
