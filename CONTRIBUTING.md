# Contributing

Every change lands as a pull request.

- **Run the gate locally:** `bash tests/run.sh` must exit 0. CI runs the same command as the `test` check.
- **Required to merge:** the `test` check, plus an independent verifier's `evidence/verified` status on the
  PR head. The author does not verify their own change.
- **Keep it publishable:** no private names, hosts, internal addresses, tokens or home paths in the tree
  or its history. `tests/publish-gate.sh` runs the publication gate over a snapshot of `HEAD` and fails on
  any finding that is not listed, with a reason, in [`docs/publish-allowlist.json`](docs/publish-allowlist.json).
  An allowlist entry is the digest of one exact line, so editing that line needs a new entry.
- **The gate is vendored:** `scripts/publish_gate.py` is a verbatim copy of `scripts/publish_gate.py` from
  the Lattice repository at commit `76fa7bdf68408e99b1b76fe49de9ffc26d95b488`, sha256
  `0e4acfda1f44dd5fb067893567a202ee21740d5169c344e903c3cfd1d46c809d`. Change it only by re-copying a newer
  upstream version and updating this note.
- **Add a skill:** see [Adding a skill](README.md#adding-a-skill).

## Before making the repository public (maintainers)

Run the gate on the exact repository and refs that will become public, never only on a CI snapshot: a fresh
one-commit root, with your private terms file kept outside the repo, and `--expect-root` and `--expect-tree` set to
that root commit and its tree:

```
python3 -I scripts/publish_gate.py --repo <fresh-root-repo> --terms <private-terms-file> \
  --allow docs/publish-allowlist.json --expect-root <root-sha> --expect-tree <tree-sha>
```

It must exit 0 before any visibility change. The CI proof (`tests/publish-gate.sh`) checks committed content with
synthetic terms only; it does not check history or your private terms.

By contributing you agree your work is licensed under the [Apache License 2.0](LICENSE).
