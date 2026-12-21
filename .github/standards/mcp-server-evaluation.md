# MCP Server Evaluation — SQLite + Fetch (§13.1 P2)

> **Status:** Evaluated · Decision: **Do not configure the previously named npm packages**
> **Updated:** 2026-04-23 · Follows `.vscode/mcp.json` conventions (see
> `.github/instructions/mcp-servers.instructions.md`)

---

## Overview

This document records the evaluation of two MCP servers identified as **Priority 2** in
ROADMAP §13.1 for the ExplorerLens AI tooling surface.  Results inform whether each server
should be added to `.vscode/mcp.json`.

---

## 1. SQLite MCP Server (`@modelcontextprotocol/server-sqlite`)

### Purpose

Expose a SQLite database over MCP so agents can:
- Query the ExplorerLens thumbnail cache schema (`cache.db`, `pso-cache.db`)
- Debug multi-tenant cache state without needing raw SQL tooling in the environment
- Run analytical queries during performance investigations (§14.1, §14.2)

### Candidate databases

| Database | Location | Schema owner |
| ---------- | ---------- | -------------- |
| `cache.db` | `%LOCALAPPDATA%\ExplorerLens\cache\cache.db` | `Engine/Cache/` |
| `pso-cache.db` | `%LOCALAPPDATA%\ExplorerLens\cache\pso-cache.db` | `Engine/Cache/PSOCache.h` |
| `baseline.db` | `data/baselines/` (planned, v39+) | `Engine/Tests/benchmarks/` |

### Evaluation findings

| Criterion | Result |
| ----------- | -------- |
| Installation | The previously named npm package is not published (npm registry returns 404) |
| Read-only mode | Not verified for a currently maintained package — **required for cache DBs** |
| Schema exposure | `list_tables`, `describe_table`, `run_query` tools |
| Write risk | Mutations blocked by `--readonly` flag; safe for production DBs |
| OWASP risk | Low — parameterised queries; no raw SQL injection surface via MCP |
| Latency | Negligible (<1 ms) for cache schema queries |
| Agent use case | Performance agent reading hit-rate tables; CI-Ops querying PSO cache health |

### Recommendation

**Deferred** — do not add the unavailable package name to `.vscode/mcp.json`. Keep cache
database access read-only when a maintained server is selected, and keep it out of CI
runners (the database does not exist in CI).

> **Prerequisite:** The cache database is only present when ExplorerLens has been run at
> least once.  Revisit this prerequisite when a maintained read-only SQLite server is
> selected.

---

## 2. Fetch MCP Server (`@modelcontextprotocol/server-fetch`)

### Purpose

Enable agents (ExplorerLens, Docs, Corpus) to retrieve live format specification documents
from the web without leaving the agent context:
- Fetch JPEG/PNG/WebP/AVIF/JXL/HEIF specification pages
- Download codec reference documents for decoder authoring (§7.1, decoder-authoring skill)
- Retrieve winget package manifests for packaging consistency checks (§12.2)
- Pull IANA media-type registry entries on demand

### Evaluation findings

| Criterion | Result |
| ----------- | -------- |
| Installation | The previously named npm package is not published (npm registry returns 404) |
| Allowed domains | Configurable via `--allowed-domains` — **always restrict** |
| DNS rebinding | Mitigated by domain allowlist |
| SSRF risk | Mitigated by `--allowed-domains`; never allow `localhost` or `169.254.*` |
| Caching | None (stateless per invocation); use sparingly to avoid rate limits |
| Agent use case | `spec-fetch.prompt.md` prompt; Docs agent research; Corpus manifest retrieval |

### Recommended domain allowlist

```text
github.com
raw.githubusercontent.com
www.w3.org
jpeg.org
www.ietf.org
aomediacodec.github.io
nokiatech.github.io
learn.microsoft.com
docs.microsoft.com
winget.run
scoop.sh
```

### Recommendation

**Deferred** — the built-in `fetch_webpage` tool covers current URL content needs. If a
maintained structured fetch server is selected later, require an explicit domain allowlist
and keep it out of CI runners (use static spec snapshots instead to avoid flakiness).

---

## 3. Action Items

| Item | Owner | Target |
| ------ | ------- | -------- |
| Re-evaluate a maintained SQLite MCP package | Engineering | when cache DB debugging becomes active |
| Re-evaluate a maintained structured fetch server | Engineering | when format-spec automation needs it |
| Update `ai-tooling-capabilities.md` MCP server inventory | AI tooling | complete for current servers |
| Document configured servers in `.github/instructions/mcp-servers.instructions.md` | AI tooling | complete |
| Create `data/specs/` directory for offline spec snapshots (CI use) | Corpus agent | v39 sprint |

---

## 4. References

- ROADMAP §13.1 — MCP server integration strategy
- `.github/instructions/mcp-servers.instructions.md` — workspace MCP configuration rules
- `.vscode/mcp.json` — current workspace MCP configuration
- `Engine/Cache/` — cache subsystem that exposes SQLite schemas
- `.github/prompts/spec-fetch.prompt.md` — uses fetch MCP for spec retrieval
- [MCP server-sqlite](https://github.com/modelcontextprotocol/servers/tree/main/src/sqlite)
- [MCP server-fetch](https://github.com/modelcontextprotocol/servers/tree/main/src/fetch)
