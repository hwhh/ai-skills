---
name: correct
description: >-
  Mine a repo for mistakes agents repeat and eliminate each class at the highest level that works:
  architecture, types/lint/CI, behaviour tests, then prose rules last. Proves each check fails on a
  past mistake and deletes obsolete rules.
disable-model-invocation: true
---

# correct — turn repeated mistakes into structural guards

Operationalises `rules/global.md`: a mistake seen twice gets a fix to the mechanism, not another
line in `AGENTS.md`. Assume every contributor sees only the files it opened, copies the nearest
example, and takes the shortest path that passes CI.

## 1. Find repeat mistake classes
Read recent commits, reverts, PR review threads, `AGENTS.md`/`CLAUDE.md`, and workaround comments.
Group defects into classes. A class qualifies once it has occurred at least twice (or once when an
existing un-enforced rule was violated again).

## 2. Fix each class at the highest level that works
Work strictly top-down; justify why a higher level could not enforce it:

1. **Architecture:** give each piece of state one owner and each task one supported way. Hide
   internals so the wrong import fails. Replace hand-synced lists with one source of truth. Delete
   legacy paths and dead code an agent would copy.
2. **Types, lint or CI:** make illegal states unrepresentable. When bad code still compiles, add a
   lint or CI check whose error message names the exact file, type or function to use instead. If
   legacy code already violates it, ratchet so new additions fail.
3. **Behaviour test:** add or tighten an end-to-end test through the real entry point; delete tests
   that still pass when the behaviour breaks or fail on pure refactors.
4. **Prose rule (last resort):** only for judgement calls no tool can check.

## 3. Prove each guard and prune dead prose
- Land the highest-leverage classes in small commits (one class per commit).
- **Prove every new check fails on a real past mistake** (reproduce against the bad pattern or
  reverted commit, then confirm it passes on the fix). Run the exact same check locally and in CI.
- Any exception lives inline at the offending site with a reason, expiry date and owner approval.
- Pair surviving rules in `AGENTS.md` with what enforces them, and **delete prose rules whose
  mistake is now structurally impossible** so always-on context shrinks over time.

## Report
For each class: evidence of recurrence (commits/PRs/lines), level chosen, why higher levels did not
fit, proof the guard fails on the bad input, and any prose rule deleted.
