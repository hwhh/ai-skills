# Security policy

## Reporting a vulnerability

Report privately through GitHub: the repository's **Security** tab, then **Report a vulnerability**
(private vulnerability reporting). Do not open a public issue or PR for a vulnerability.

Include what you found, how to reproduce it and the commit you tested.

## Scope

In scope: the code in this repository that runs on your machine or in an agent's session: `install.sh`,
`scripts/`, `hooks/`, `githooks/` and the helpers under `skills/*/scripts/`; and skill, rule or agent text
that could make an agent leak secrets or run a destructive command.

Out of scope: vulnerabilities in Claude Code, Codex, GitHub or other tools these files configure (report
those to their vendors), and anything that needs an attacker who already controls your account or checkout.

Only the latest `main` is supported.
