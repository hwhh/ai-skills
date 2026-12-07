---
name: debug-issue
description: >-
  Diagnose and fix something broken: bug report, crash, error, exception, traceback, regression, wrong output, "it's broken", "why does X crash/fail/raise/happen", "fix this bug". Reproduce with runtime evidence first, find the root cause, prove the fix, strip debug code. New features: build.
---

# debug-issue — reproduce, then fix

**A fix for a bug you haven't reproduced is a guess.** It may be a correct guess, but neither you
nor the user can tell. The order is fixed: reproduce, diagnose, fix, prove, strip instrumentation.

A diagnosis-only request stays read-only: report the evidence, don't invent a fix. For a fix
request, **build** owns isolation, review, regression proof and the PR; this skill supplies
the reproduction and the diagnosis. Run the loop without checking in, and report once at the end
unless only the user can decide (which of two intended behaviours is right, a breaking change).

## 1. Reproduce it and capture real evidence

Get a **deterministic** reproduction: exact steps, inputs and environment that fail every time.
Then capture what happened at runtime, not what you think happens:

- **Logs, stack traces, actual values.** Add temporary instrumentation if the existing logging
  is too coarse; you strip it in step 5.
- **Apps:** run in a fresh isolated runtime (**iso-runtime**). Arm `iso_oslog <process>` before
  reproducing, and `iso_shot` the broken state: the screenshot shows what broke, the log why.
- **Services and CLIs:** capture the failing request and response, or the command's full output.

Reading code is not reproduction: a theory from reading alone is a hypothesis.

> **If it won't reproduce** (timing, environment, a one-off from production), say so. Investigate
> statically to the most likely mechanism, state it, and **mark the diagnosis unverified**.
> Never present an unverified fix as confirmed.

## 2. Find the root cause, not the symptom

Trace from the evidence to the mechanism: what input, state or ordering makes this code produce
that result? Write the causal chain out; if you can't, you haven't found it.

Separate the **proximate** cause (the line that threw) from the **root** cause (why it was
reachable in that state); fixing only the first brings the bug back under a different stack trace.
If the root cause has other reachable call paths, they are part of this bug.

## 3. Fix it, minimally

- **Fix the cause.** A null check over a value that is wrongly null is a cover-up.
- **No drive-by refactors or renames:** they bury the fix and make it unreviewable.
- **Never fix a bug by weakening what caught it:** don't loosen an assertion, delete a failing
  test, widen a type or edit a CI check. A genuinely wrong test is a separate, stated change.

## 4. Prove the fix

1. **Re-run the exact reproduction from step 1.** Same steps, inputs and environment, not a
   similar case you find more convenient. It must now pass.
2. **Add a regression test that fails on the old code and passes on the new.** If you can't make
   it fail before the fix, it isn't testing the bug. If the path can't be tested, say why.

Exercise the failure sequence the mechanism can affect, such as repeated failures and recovery,
concurrent calls, child processes surviving cleanup, or existing and new API consumer modes.
Check the resulting state through the normal entry point. Run focused checks before opening or
updating the PR. CI owns the full project gate; a named debug question that needs it can justify
a local full gate in an interactive run.

## 5. Strip the instrumentation, always

Everything added to see inside the system comes out: debug prints, extra log lines, temporary env
flags, commented-out experiments, hardcoded test values, that one `sleep`.

```bash
git diff        # read every hunk: is each line part of the fix, or part of looking?
```

This is the step most often forgotten, and how debug logging reaches production. Logging worth
keeping is fine; name it in the report so it is a decision, not a leftover.

## 6. Report

- **Symptom:** what was observed, and the reproduction.
- **Root cause:** the mechanism, in one or two sentences.
- **Fix:** what changed and why that addresses the cause.
- **Proof:** the reproduction now passing, plus the regression test.
- Anything left unverified, and any instrumentation deliberately kept.
