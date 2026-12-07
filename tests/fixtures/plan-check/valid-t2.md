# Plan: CSV export

Context, rationale and sources live in prose. Only the block below is machine-read.

```json plan
{
  "version": 1,
  "slug": "csv-export",
  "tier": "T2",
  "depth": 1,
  "goal": "Reports download as CSV through the shared exporter.",
  "done_when": ["A 1M-row report downloads as valid CSV from the API and the web client."],
  "out_of_scope": ["Spreadsheet formats"],
  "repos": ["app", "lib"],
  "red_flags": ["public API shape"],
  "unknowns": [{"id": "u1", "claim": "The exporter can stream rows without buffering.", "spike": "c1"}],
  "sources": [
    {"id": "s1", "ref": "src/exporter.ts:12"},
    {"id": "s2", "ref": "https://example.com/csv-lib/docs", "fetched": "2026-10-17", "version": "2.1.0"}
  ],
  "challenges": [
    {
      "id": "ch1",
      "claim": "A maintained package already writes CSV.",
      "evidence": ["s2"],
      "better_alternative": "Adopt the package instead of writing a writer.",
      "recommendation": "Use the package.",
      "disposition": "accepted"
    },
    {
      "id": "ch2",
      "claim": "Streaming is unnecessary.",
      "evidence": ["s1"],
      "better_alternative": "Buffer all rows.",
      "recommendation": "Keep buffering.",
      "disposition": "rejected",
      "reason": "Reports reach 1M rows."
    }
  ],
  "decisions": [{"id": "d1", "question": "Include a header row?", "recommendation": "Yes.", "answer": "Yes."}],
  "criteria": [
    {"id": "k1", "check": "the spike prints peak memory for 1M rows", "fails_at_base": "no spike output exists", "bad_input": "a zero-row report still prints a result", "runtime": true},
    {"id": "k2", "check": "the parser reads a quoted comma field", "fails_at_base": "base splits the field on the comma", "bad_input": "an unterminated quote returns a parse error", "runtime": false},
    {"id": "k3", "check": "GET /export?id=1 streams CSV", "fails_at_base": "base returns 404", "bad_input": "an unknown report id returns 404", "runtime": true},
    {"id": "k4", "check": "the client saves the download", "fails_at_base": "the export button is absent", "bad_input": "a failed request shows an error toast", "runtime": true}
  ],
  "chunks": [
    {"id": "c1", "title": "Spike streaming", "repo": "lib", "demo": "run the spike script", "depends": [], "files": ["docs/spike.md"], "est_loc": 80, "size": "S", "risk": [], "criteria": ["k1"], "gate_cmd": "bash spike.sh"},
    {"id": "c2", "title": "Parser", "repo": "lib", "demo": "parse a quoted field", "depends": ["c1"], "files": ["src/parser.ts", "src/shared.ts"], "est_loc": 350, "size": "M", "risk": [], "criteria": ["k2"], "gate_cmd": "npm test"},
    {"id": "c3", "title": "Writer", "repo": "lib", "demo": "write rows", "depends": ["c2"], "files": ["src/shared.ts", "src/writer.ts"], "est_loc": 300, "size": "M", "risk": [], "criteria": ["k2", "k3"], "gate_cmd": "npm test"},
    {"id": "c4", "title": "Endpoint", "repo": "app", "demo": "curl the export", "depends": ["c3"], "files": ["src/parser.ts", "src/api.ts"], "est_loc": 700, "size": "L", "risk": ["public-api"], "criteria": ["k3"], "gate_cmd": "npm test | tail -n 20"},
    {"id": "c5", "title": "Client button", "repo": "app", "demo": "click export", "depends": ["c1"], "files": ["src/client.ts"], "est_loc": 300, "size": "M", "risk": [], "criteria": ["k4"], "gate_cmd": "npm test"},
    {"id": "c6", "title": "CI step", "repo": "app", "demo": "the workflow runs", "depends": ["c5"], "files": [".github/workflows/ci.yml", ".github/workflows/lint.yml"], "est_loc": 150, "size": "S", "risk": [], "criteria": ["k4"], "gate_cmd": "actionlint"},
    {"id": "c7", "title": "Retire the legacy exporter", "repo": "app", "demo": "legacy paths are gone", "depends": ["c4"], "files": ["src/legacy/exporter.ts", "src/legacy/index.ts"], "est_loc": 1400, "size": "XL", "risk": [], "criteria": ["k3"], "gate_cmd": "npm test", "split": true}
  ],
  "critic": [
    {"round": 1, "sev": "P1", "claim": "No streaming proof.", "disposition": "accepted"},
    {"round": 1, "sev": "P1", "claim": "Add a retry path.", "disposition": "rejected", "reason": "The client already retries."},
    {"round": 2, "sev": "P2", "claim": "Rename c4.", "disposition": "open"}
  ]
}
```
