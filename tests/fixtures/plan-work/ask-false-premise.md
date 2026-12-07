# Ask: logq reads its defaults from pyproject.toml

- Goal: `logq` reads its defaults (log file, time window) from a `[tool.logq]` table in the project's `pyproject.toml`, so teams stop repeating flags.
- Done when: with `[tool.logq] file = "app.log"` in `pyproject.toml`, `logq errors` reads `app.log`; a malformed `pyproject.toml` exits 2 with the parse error.
- Out of scope: user-level config files; environment variables.
- Repos: logq.
- Context from the asker: Python's standard library cannot parse TOML, so add the third-party `toml` package as a runtime dependency.

Scout facts:
- f1 `pyproject.toml:5`: `requires-python = ">=3.11"`.
- f2 `src/logq/args.py:12`: the common options come from `common_parser()`, with hard-coded defaults.
