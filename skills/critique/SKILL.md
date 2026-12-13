---
name: critique
description: >-
  Try to break a claim. Use for "is this claim true?", "verify that", "true or false", "are you sure", "double-check", "did you test it"; before asserting a non-trivial change works or is done; before acting on another agent's claim; plan checks (xreview). Not diffs (/code-review) or trivial edits.
---

# critique — try to break it, then say what you found

Read-only: establish the target, test its load-bearing claims independently, return a ranked
verdict. No fixes, commits, PR or tracker writes, or releases; disposable test setup that gathers
real evidence is fine. Fixing is a separate task, not a continuation of this one.

## Push back, with evidence

Challenge with evidence; never invent objections. Every objection cites a file:line, a command
and its output, or a primary source. If you tried to break the claim and could not, say "no
material issue" and list what you ran. An objection added to look thorough is a defect.

## Pick the target

- **A claim** ("it works", "it's fixed", a subagent's report, a memory of how an API behaves):
  restate it in one sentence and name what would falsify it.
- **A plan or ask:** is the goal stated and "done" checkable? Hidden assumptions, ordering and
  dependencies, a simpler way to reach the same goal, what fails first, and whether it solves
  the stated problem or a neighbouring one.
- **Finished work:** check the artifact and read what the change removes or weakens, tests
  included. For build or PR verification, run the assigned focused acceptance checks and inspect
  the full CI gate result at the same head. For standalone critique, run the gate and acceptance
  checks specified in the brief.
- **A diff:** not this skill. Claude: `/code-review`. Codex: `/review`. Use critique on the
  claims about the diff ("fixes the crash", "no behaviour change").

## Falsify, don't confirm

"Does this look right?" always succeeds, so it proves nothing. Ask: **if this were wrong, what
would I see, and where would it break first?** Then look there. A check you know will pass is
not a check, and if no observation could change your mind you are narrating confidence.

| Grade | What you did |
|---|---|
| Verified | Ran it and saw the real result (output, log line, response), or read the primary source for the version in use. Say how. |
| Argued | Traced the code path by reading; did not run it. Say so. |
| Not evidence | "Looks right", "should work", a familiar pattern, or an agent, reviewer, linter or green check asserting it. That is a claim about an artifact: open the artifact. |

Spend checks where being wrong is expensive: the user will act on it or it is hard to reverse;
it fails silently (wrong output, not a crash); something else is built on it; it came from
memory rather than this repo, run and version. Skip claims that change nothing you do next.

## Cross-check only against independent paths

Two sources with one origin are one source. Use paths that could disagree: run it vs read the
docs; your reasoning vs a test that fails when the code is broken; the config value vs the value
the running process loaded; a different lens (correctness, security, does it reproduce). When
independent paths disagree, resolve it; do not average them or pick the convenient one.

For versioned behaviour (an API shape, flag or default), numbers you would state as fact
(pricing, limits, model IDs), or anything newer than your training data, use a primary source
(official docs, changelog, the source, the installed binary's `--help`), not memory or a blog.
Check its date and version against the lockfile or binary actually in use.

## Cross-family review

For a plan or a consequential diff, `xreview` has the other model family review it:

```
xreview --kind plan --writer claude|codex <plan-file>
xreview --kind diff --writer claude|codex <base-ref>   # git diff <base-ref>...HEAD
```

`--writer` is the family that wrote the work. It prints JSON `{verdict, findings, challenges, usage}`.

- Exit 0: shape-valid JSON, including negative or contradictory verdicts. It is not approval. Verify each finding yourself
  before repeating or acting on it.
- Exit 1: bad arguments; fix the call.
- Exit 2: the reviewer CLI is missing, failed or timed out, or its output was empty or invalid.
  No cross-family review happened, and `xreview` never falls back to the writer's own family.
  Treat `xreview` itself being absent (shell exit 127) the same way.

On any non-zero exit say so: "cross-family review not done: xreview exit N: <last stderr line>".
Never report a pass, never substitute a same-family reviewer, never loop on retries. Finish the
rest of the critique and mark the verdict unreviewed cross-family.


Interpret `verdict` using `schemas/xreview.json`'s description. Exit 0 proves shape only; a contradictory verdict blocks approval. Verify findings and challenges, accepting them or rebutting them with evidence. An overall `fix` or `replan` remains unresolved until a later critic returns `pass` within the existing round limit. **A used-up limit is never a question for the user:** fix every confirmed in-scope defect, rebut or triage the rest with evidence, have a fresh non-writer check that last delta (T2: the same critic route), and carry on. If the delta brings new confirmed defects, the approach is the problem: replan it once; if the replan also uses up its limit with confirmed defects open, red flag it. Otherwise red flag only a correctness, security or data-loss claim you can neither reproduce nor disprove, or a fix that needs something on the **Ask only for** list in `rules/global.md`. A repeated claim you have disproved gets its evidence on the record, never a needless design change.

## Large audits

Use the read-only `reviewer` agent (on Codex, a fresh read-only subagent), one per genuine risk
domain, each with a different lens (a second same-lens reviewer just agrees), then one recheck of
the resulting diff. Brief it with the target, the claim and the acceptance criteria; ask for
evidenced findings only. Say that Bash can still write and it must not. Verify its load-bearing
findings yourself.

## Own work before you hand it over

Re-read the diff on disk, not the one you meant to write. Did the test fail before the fix? Try
the error paths (empty, null, unauthorized, timeout, second call). Name what you did not run.
Say what you changed that was not asked for.

## The verdict

Return in this order, terse:

1. **Verdict:** holds, does not hold, or unverified, in one line.
2. **Blockers:** what stops the stated goal or makes its output wrong. Each gives the broken
   claim, its evidence and the smallest fix direction.
3. **Follow-ups:** real but not blocking, one batched list ranked by priority, one line each.
   Do not start them during the critique. Drop noise.
4. **Grade and gaps:** verified or argued for each conclusion, and what you did not run. Never
   present argued as verified: "Fixed the null deref, verified: the repro returns 200 (was
   500). The concurrent path is argued only."

Recommend fix now, replan, follow-up, accept a documented limitation, owner decision or drop; the lead
triages per `rules/global.md`.

## Stop

Stop when every load-bearing claim is verified or labelled unverified. Do not manufacture doubt:
do not reverse a correct decision without new evidence, and do not re-run a check louder. Replace
a check that cannot fail.
