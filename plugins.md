# Optional Claude Code plugins

Audit snapshot (2026-11-02): no plugins are enabled in this setup. This catalogue is optional; it is not a
required installation list. App-managed plugins and bundled skills remain with their runtime.
Claude Code’s [`/simplify`](https://code.claude.com/docs/en/commands) is built in and needs
no `code-simplifier` plugin.

| Plugin | Use when needed |
|---|---|
| `frontend-design` | Visual direction for UI work |
| `typescript-lsp` | TypeScript language server integration |
| `pyright-lsp` | Python language server integration |
| `github` | GitHub integration beyond the installed `gh` CLI |

Inspect available plugins with `/plugin` in Claude Code. Language server plugins are optional
and require the corresponding language server binary; install only for languages you use.
Enablement lives in `~/.claude/settings.json` under `enabledPlugins`, alongside machine-local
preferences, so that file is not tracked here.
