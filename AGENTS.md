# ai-skills

Gate: tests/run.sh
Reviewer check: `test`

`test` is ordinary PR-controlled CI: a fork PR runs its own workflow, so it proves nothing about trust. Review evidence is the independent verifier's `evidence/verified` status plus its verdict comment, which pr-ready checks against the verifier identity.

Contributing rules: [CONTRIBUTING.md](CONTRIBUTING.md). Security reports: [SECURITY.md](SECURITY.md).
