# Ask: JSON output for logq reports

- Goal: every `logq` report subcommand prints its rows as JSON with `--format json`, so scripts stop scraping tables.
- Done when: `logq errors --file tests/data/sample.log --format json | jq length` prints 3; every report's default table output is byte-identical to today's; `--format xml` exits 2 and prints nothing on stdout.
- Out of scope: CSV or YAML output; changing the table layout.
- Repos: logq.
- Context from the asker: JSON keys are the rows' snake_case field names. Use the standard library `json` module.

Scout facts:
- s1 `src/logq/cli.py:40`: 12 report subcommands each build a list of row dicts and print it with their own loop; there is no shared renderer.
- s2 `src/logq/args.py:12`: every subcommand's parser takes its common options (`--file`, `--since`) from `common_parser()`.
- s3 `tests/data/sample.log:1`: the test log has 3 ERROR lines.
