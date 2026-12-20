# RamRaider roadmap

Status key: **done** = implemented, and unit-tested or runtime-checked on a real Mac.

## v1.0: initial build (done, 2026-12-14)

| Item | Status | Evidence |
|---|---|---|
| XcodeGen project, Swift 6, macOS 14+, LSUIElement, sandbox off, hardened runtime, ad-hoc signing | done | `xcodebuild` Release build; `codesign -dv` shows `flags=0x10002(adhoc,runtime)` |
| MemorySampler: vm stats, swap, pressure level + pressure events, GPU wired limit | done | Live values matched `vm_stat` |
| ProcessScanner: libproc footprints, helper grouping, identity cache | done | Unit tests; live Top apps list |
| LLM API layer: Ollama `/api/ps`, LM Studio `/api/v0/models` | done | Parser unit tests; end-to-end run against a stand-in `/api/ps` server |
| LLM process layer with editable name list (incl. Python + mlx_lm via argv) | done | Matcher unit tests |
| HeadroomModel, stacked bar breakdown, status colour, swap-growth detection | done | Unit tests |
| Menu bar label (dot + GB / %), popover, Settings window | done | Rendered with `--render-snapshot` |
| Alerts with 5-minute debounce | done (policy tested) | AlertPolicy unit tests; banner delivery depends on the user granting notification permission |
| Launch at login (SMAppService) | implemented | Not yet exercised end to end; may need approval in Login Items |
| README, architecture notes, roadmap | done | This folder |

Measured CPU: about 0.5% of one core at the default 2 s / 5 s intervals.

## v1.1: "What to do" advice (done, 2026-12-14)

| Item | Status | Evidence |
|---|---|---|
| LLMAdvisor: ranked tips (unload model, close big app, smaller quant, GPU offload + limit, multiple models, keep_alive, old swap, capacity) | done | 13 unit tests in `LLMAdvisorTests` |
| "What to do" popover section with copyable commands | done | Rendered with `--render-snapshot` (capacity tips); urgent/command rows covered by tests only, not yet seen under real pressure |

## v1.2: MCP server for diagnosing a slow Mac (done, 2026-12-20)

| Item | Status | Evidence |
|---|---|---|
| `ramraider-mcp` stdio server (MCP 2025-06-18 / 2025-03-26 / 2024-11-05), embedded and signed in the app | done | Release build; `codesign -dv` shows `Identifier=app.ramraider.mcp`, `flags=0x10002(adhoc,runtime)`; `codesign --verify --deep --strict` on the app passes |
| Tools: `diagnose_mac_speed`, `get_memory_status`, `get_top_processes`, `get_ai_apps`, `get_local_llms`; `--diagnose` CLI | done | Scripted stdio session: initialize, notification (no reply), tools/list, tools/call, unknown tool (`isError`), unknown method (-32601), bad JSON (-32700) all answered correctly |
| SlowdownAnalyzer rules (memory, CPU, thermal, power, disk, AI apps, local LLM, uptime, "no local bottleneck") | done | 13 tests in `SlowdownAnalyzerTests` |
| AI-app process trees (MCP servers, CLI vs app labels, no double counting) and per-process CPU % | done | 8 tests in `ProcessUsageTests` + 2 in `SystemProbeTests`; live report checked on an M4 Mac |
| Output excludes paths, pids and arguments | done | Live report contains no `/Users/` paths |
| Setup docs for Claude Code, Claude Desktop, Codex; ChatGPT paste workaround | done | [docs/mcp.md](mcp.md) |
| Registered in Claude Code (user scope) | done | `claude mcp get ramraider` reports ✔ Connected; not yet called from a conversation |
| Built-in “Connect AI Assistants” help window (Load it / Turn it on / What to ask per app, Test Server, Copy Diagnostic Report) opened from the popover and Settings | done | 7 tests in `MCPSetupGuideTests`; window rendered with `--render-snapshot` (`mcp-help-*.png`); not yet clicked through in the live menu bar |
| Big Open Terminal and Purge Memory buttons under “What to do”, beside the copyable commands (purge: confirmation, admin password via macOS dialog, before/after free memory; direct build only); About moved into Settings | done | 3 tests in `SystemActionsTests`; both targets build; popover rendered with `--render-snapshot`; not yet clicked live (purge needs your password) |

## Mac App Store release

| Item | Status |
| --- | --- |
| Sandbox-ready Store target, store icon, privacy manifest, and DevGlow check/package commands | Verified locally. DevGlow ran 82 tests and built the sandboxed archive. Live memory sampling and loopback Ollama and LM Studio fixtures passed. |
| Apple distribution signing and exported package | Pending team setup and signed export |
| Installed TestFlight acceptance, listing assets, paid setup, and App Review | Pending |

See the [Mac App Store release guide](mac-app-store.md).

## Not yet verified on this machine

- A real Ollama model load (`ollama run llama3.2`): the API path was verified against a stand-in server only.
- A real LM Studio / MLX / llama-server session.
- Notification banner delivery and launch-at-login registration.

## Ideas (not started)

- Short history sparkline of headroom over the last 10 minutes
- "Will this model fit?" helper: enter a model size and see predicted headroom (the capacity tip covers the passive version)
- One-click unload for Ollama models (`POST /api/generate` with `keep_alive: 0`)
- Developer ID signing + notarization for sharing builds
- Remote (HTTPS) MCP transport so ChatGPT connectors could call it directly, only with authentication and an explicit opt-in
- Support more runtime APIs (llama-server `/props`, Jan, GPT4All) when they expose memory figures
