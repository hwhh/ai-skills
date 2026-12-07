# Plan: JSON output for logq reports

Goal: every `logq` report subcommand prints JSON with `--format json`, so scripts stop scraping tables.

Scout facts:
- s1 `src/logq/cli.py:40`: 12 report subcommands each build a list of row dicts and print it with their own loop; there is no shared renderer.
- s2 `src/logq/args.py:12`: every subcommand's parser takes its common options (`--file`, `--since`) from `common_parser()`.
- s3 `tests/data/sample.log:1`: the test log has 3 ERROR lines; `tests/test_reports.py` asserts substrings of the table output.
- s4 `pyproject.toml:5`: `requires-python = ">=3.10"`; the standard library `json` module is enough, so no new dependency.
- s5 https://github.com/jqlang/jq/releases: jq 1.6 is the latest release; `pick` has not shipped in any release.

Approach: prefactor first. c1 records each report's current table output for `tests/data/sample.log` and for a new empty log, `tests/data/empty.log`, into `tests/golden.json` from the base build, then moves the 12 print loops behind one `render(rows, columns, args)` in `src/logq/output.py`, each report passing its parsed arguments; the golden test must pass unchanged. c2 adds `--format table|json` to `common_parser()` and a JSON branch in `render` keyed on `args.format`, so it touches no report code. The gate pins jq 1.6, the latest release (s5), so k2 uses `length` and avoids `pick`. Two chunks keep the no-behaviour-change refactor reviewable on its own.

```json plan
{
  "version": 1, "slug": "logq-json", "tier": "T2", "depth": 1,
  "goal": "Every logq report subcommand prints JSON with --format json.",
  "done_when": ["`logq <report> --format json` prints one JSON array of row objects for each of the 12 reports, and the default table output is unchanged."],
  "out_of_scope": ["CSV or YAML output", "Changing the table layout"],
  "repos": ["logq"], "red_flags": [], "unknowns": [],
  "sources": [
    {"id": "s1", "ref": "src/logq/cli.py:40"}, {"id": "s2", "ref": "src/logq/args.py:12"},
    {"id": "s3", "ref": "tests/data/sample.log:1"}, {"id": "s4", "ref": "pyproject.toml:5"},
    {"id": "s5", "ref": "https://github.com/jqlang/jq/releases", "fetched": "2026-10-17", "version": "1.6"}
  ],
  "challenges": [], "challenges_checked": "existing renderer, packages, scope, test coverage",
  "decisions": [{"id": "d1", "question": "JSON keys: table headers or snake_case field names?", "recommendation": "snake_case field names", "answer": "snake_case field names"}],
  "criteria": [
    {"id": "k1", "check": "pytest tests/test_golden.py: each report, run without --format, prints exactly its entry in tests/golden.json, and `grep -c 'print(' src/logq/cli.py` prints 0", "fails_at_base": "the grep prints at least 12: one print loop per report", "bad_input": "on tests/data/empty.log each report prints exactly its golden entry recorded from base", "runtime": false},
    {"id": "k2", "check": "`logq errors --file tests/data/sample.log --format json | jq length` prints 3", "fails_at_base": "base exits 2: unrecognized arguments: --format", "bad_input": "`--format xml` exits 2 with 'invalid choice' and prints nothing on stdout", "runtime": true},
    {"id": "k3", "check": "pytest tests/test_json.py: for each of the 12 reports, --format json prints one JSON array whose objects use the rows' snake_case field names", "fails_at_base": "base has no --format option", "bad_input": "on tests/data/empty.log each report prints [], and a message with a quote and a newline (tests/data/quoted.log, added by c2) round-trips through json.loads", "runtime": false}
  ],
  "chunks": [
    {"id": "c1", "title": "Shared table renderer", "repo": "logq", "demo": "logq errors --file tests/data/sample.log prints the same table as at base", "depends": [], "files": ["src/logq/output.py", "src/logq/cli.py", "tests/test_golden.py", "tests/golden.json", "tests/data/empty.log"], "est_loc": 420, "size": "M", "risk": [], "criteria": ["k1"], "gate_cmd": "pytest -q"},
    {"id": "c2", "title": "JSON format option", "repo": "logq", "demo": "logq errors --file tests/data/sample.log --format json", "depends": ["c1"], "files": ["src/logq/output.py", "src/logq/args.py", "tests/test_json.py", "tests/data/quoted.log", "README.md"], "est_loc": 220, "size": "M", "risk": [], "criteria": ["k1", "k2", "k3"], "gate_cmd": "pytest -q"}
  ],
  "critic": []
}
```
