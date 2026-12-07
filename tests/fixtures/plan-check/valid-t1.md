# Plan: add a validated field

Prose before the block is ignored by plan-check.

```json
{"this": "is an ordinary json block and is not counted"}
```

```json plan
{
  "version": 1,
  "slug": "add-field",
  "tier": "T1",
  "depth": 1,
  "goal": "The widget endpoint accepts and validates a new optional label field.",
  "done_when": ["POST /widgets stores a valid label and rejects an over-long one."],
  "out_of_scope": ["Backfilling labels on existing widgets"],
  "repos": ["app"],
  "red_flags": [],
  "unknowns": [],
  "sources": [{"id": "s1", "ref": "src/widgets.ts:40"}],
  "challenges": [],
  "challenges_checked": "scope creep, existing validators, naming, storage cost",
  "decisions": [],
  "criteria": [
    {
      "id": "k1",
      "check": "POST /widgets with label \"ok\" returns 201 and echoes the label",
      "fails_at_base": "base returns 201 without a label key",
      "bad_input": "a 300-character label returns 422",
      "runtime": true
    }
  ],
  "chunks": [
    {
      "id": "c1",
      "title": "Add the label field",
      "repo": "app",
      "demo": "curl POST /widgets with a label and read it back",
      "depends": [],
      "files": ["src/widgets.ts", "src/widgets.test.ts"],
      "est_loc": 120,
      "size": "S",
      "risk": [],
      "criteria": ["k1"],
      "gate_cmd": "npm test | tail -n 20"
    }
  ],
  "critic": []
}
```

Prose after the block is ignored too.
