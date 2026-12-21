---
applyTo: ".vscode/mcp.json"
---

# MCP Server Configuration Rules — ExplorerLens

## Overview

MCP (Model Context Protocol) servers extend Copilot agent capabilities with external
tool access. Configuration lives in `.vscode/mcp.json` (workspace-scoped).

## Current Server Inventory

| Server | Package | Scope | Purpose |
| -------- | --------- | ------- | --------- |
| `github` | Official GitHub MCP (HTTP) | `https://api.githubcopilot.com/mcp`; VS Code/GitHub auth | Issues, PRs, Actions, repo metadata |
| `filesystem` | `@modelcontextprotocol/server-filesystem@2026.8.31` | `${workspaceFolder}` | Full workspace read/write |
| `project-docs` | `@modelcontextprotocol/server-filesystem@2026.8.31` | `.github/`, `docs/` | Docs-only editing scope |
| `memory` | `@modelcontextprotocol/server-memory@2026.8.31` | `C:\ProgramData\ExplorerLens\MCP\memory.jsonl` | Persistent cross-workspace agent memory |
| `sequential-thinking` | `@modelcontextprotocol/server-sequential-thinking@2026.8.31` | Machine-wide shim | Structured reasoning tool |
| `playwright` | `@playwright/mcp@0.0.81` | Headless, isolated browser | Browser automation and rendered-page checks |
| `context7` | `@upstash/context7-mcp@4.1.1` | Machine-wide shim; optional API key | Current third-party library documentation |

## Adding a New MCP Server

### Checklist

1. **Justify the addition** — document what agent workflow requires it.
2. **Minimize scope** — prefer narrow filesystem paths over full workspace access.
3. **Use machine-wide packages** — resolve pinned command shims from
  `${env:PROGRAMDATA}\npm` and use a machine-wide npm cache such as
  `${env:PROGRAMDATA}\npm-cache`. Do not use `npx -y` in committed workspace config.
4. **Include PATH fallback** — put machine Node.js, machine npm, Git, and machine Scoop paths before the
  inherited PATH; never add user npm, Scoop, or nvm paths:
   ```json
   "env": {
    "PATH": "${env:PROGRAMFILES}\\nodejs;${env:PROGRAMDATA}\\npm;${env:PROGRAMFILES}\\Git\\cmd;${env:PROGRAMDATA}\\scoop\\shims;${env:PATH}",
    "npm_config_cache": "${env:PROGRAMDATA}\\npm-cache"
   }
   ```
5. **Never hardcode tokens** — use `${input:...}` for secrets with `"password": true`.
6. **Test locally** — validate the pinned shim, package manifest, and server startup command before committing.
7. **Update inventory** — after adding a server, update:
   - This file (server inventory table above)
   - `.github/copilot-instructions.md` (MCP Servers section)
   - `.github/standards/ai-tooling-capabilities.md` (MCP inventory)

### Template

```json
"server-name": {
  "command": "${env:ProgramData}\\npm\\mcp-server-package.cmd",
  "args": [
    "${workspaceFolder}\\target-dir"
  ],
  "env": {
    "PATH": "${env:PROGRAMFILES}\\nodejs;${env:PROGRAMDATA}\\npm;${env:PROGRAMFILES}\\Git\\cmd;${env:PROGRAMDATA}\\scoop\\shims;${env:PATH}",
    "npm_config_cache": "${env:PROGRAMDATA}\\npm-cache"
  }
}
```

## Security Rules

1. **No secrets in mcp.json** — use `inputs` array with `"password": true` for tokens.
2. **Filesystem scope** — never scope `server-filesystem` to a parent of `${workspaceFolder}`.
3. **Pin packages** — install exact versions machine-wide and invoke their direct shims; do not use mutable `@latest` or unpinned `npx` commands.
4. **Audit before merge** — any change to `mcp.json` requires security review.
5. **No proxy URLs** — never embed corporate proxy configuration in committed files.

## Removing a Server

1. Remove the server entry from `"servers"` in `mcp.json`.
2. Remove any associated `inputs` entries if no other server uses them.
3. Update the three inventory files listed in step 7 of the checklist above.

## Troubleshooting

| Symptom | Cause | Fix |
| --------- | ------- | ----- |
| "Cannot find module" | Node.js not on PATH | Add the machine-wide Node.js path to `env.PATH` |
| "EACCES" or "Access denied" | Filesystem scope too narrow | Widen the server's path arguments |
| Token prompt on every session | VS Code doesn't cache MCP inputs | Use `"type": "promptString"` — this is expected |
| Server not appearing in Copilot | mcp.json syntax error | Validate JSON; check VS Code Output > MCP panel |

## When NOT to Add an MCP Server

- The functionality is already available via built-in VS Code tools (file search, terminal).
- The server requires a large runtime dependency (e.g., Docker, Python) not in the dev environment.
- The server handles sensitive data that should not transit through agent context.

## GitHub MCP Authentication

The workspace uses the official GitHub MCP HTTP endpoint. Authenticate through the VS Code
GitHub/Copilot session; no PAT is stored in `.vscode/mcp.json`. A local stdio PAT fallback
is not configured. If that fallback is enabled deliberately in user-level configuration,
use the least permissions needed from this table:

| Scope | Why Needed | Required? |
| ------- | ----------- | ----------- |
| `repo` | Read/write repo contents, issues, PRs, releases | ✅ Required |
| `workflow` | Trigger and view GitHub Actions workflow runs | ✅ Required |
| `read:packages` | Read packages from GitHub Packages (NuGet, Container) | ✅ Required |
| `write:packages` | Publish packages (for Release agent) | ✅ Required |
| `actions:read` | Read Actions secrets, variables, runner groups | ✅ Required for CI-Ops agent |
| `admin:repo_hook` | Manage webhooks | ⏳ Deferred — not needed yet |
| `delete_repo` | Delete repository | ❌ Never grant |

**Verification script:**
```powershell
# Check current PAT scopes (requires gh CLI authenticated)
gh auth status --show-token
# Or via API:
gh api /user -H "Accept: application/json" | Select-Object login
```

The GitHub MCP endpoint and GitHub Actions permissions are separate from repository release
credentials. Authenticode signing passwords, NuGet keys, and other publishing secrets are
not provided by this MCP configuration.

## Evaluated and Deferred Servers

| Server | Package | Decision | Rationale |
| -------- | --------- | ---------- | ----------- |
| Git MCP | Native `git` CLI | **CLI-first** | Use `run_in_terminal` with PowerShell and native `git` for status, history, diff, staging, commits, tags, branches, stash, and push. Use `gh` for GitHub Actions, releases, issues, and pull requests. Do not depend on GitKraken MCP. |
| SQLite MCP | `@modelcontextprotocol/server-sqlite` | **Deferred** | The previously evaluated npm package name is not published (registry returns 404). Do not add an unverified package; use repository and terminal tooling until a maintained package is selected. |
| Fetch MCP | `@modelcontextprotocol/server-fetch` | **Deferred** | The previously evaluated npm package name is not published (registry returns 404), and the built-in `fetch_webpage` tool covers current URL content needs. |
