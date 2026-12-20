# RamRaider MCP server: diagnose a slow Mac from Claude or ChatGPT

`ramraider-mcp` is a small command-line [Model Context Protocol](https://modelcontextprotocol.io) server that ships inside RamRaider.app. An AI assistant can call it to see why the Mac feels slow: memory pressure and swap, CPU hogs, heat, Low Power Mode, a nearly full disk, how heavy the Claude / ChatGPT / Codex / Cursor apps and their MCP-server child processes are, and whether a local LLM is loaded badly.

Everything it reads is local and read-only. It answers in plain findings ("Swapping to disk right now", "ChatGPT's helper processes are heavy") plus the raw numbers behind them.

## Contents

- [Where the binary is](#where-the-binary-is)
- [Connect it](#connect-it)
  - [Claude Code](#claude-code)
  - [Claude Desktop](#claude-desktop)
  - [Codex (OpenAI)](#codex-openai)
  - [ChatGPT](#chatgpt)
- [Tools](#tools)
- [What it checks](#what-it-checks)
- [Privacy](#privacy)
- [Testing it by hand](#testing-it-by-hand)
- [Limits](#limits)

## Where the binary is

After a build, the server sits next to the app's own executable:

```
RamRaider.app/Contents/MacOS/ramraider-mcp
```

- If you copied the app to `/Applications`: `/Applications/RamRaider.app/Contents/MacOS/ramraider-mcp`
- Straight from a local build: `build/DerivedData/Build/Products/Release/RamRaider.app/Contents/MacOS/ramraider-mcp` inside this repository

Check it runs:

```bash
/Applications/RamRaider.app/Contents/MacOS/ramraider-mcp --version
```

The menu bar app doesn't need to be running. The server reads RamRaider's safety-buffer setting if one has been saved, and otherwise uses 2 GB.

## Connect it

**Easiest:** open RamRaider's popover and click **Connect AI…**. The built-in guide fills in this Mac's real path, lets you test the server, and walks through *Load it → Turn it on → What to ask* for each app, with copy buttons.

By hand: replace the path below with yours if the app isn't in `/Applications`.

### Claude Code

```bash
claude mcp add --scope user ramraider -- /Applications/RamRaider.app/Contents/MacOS/ramraider-mcp
```

Then ask: *"Why is my Mac slow? Use ramraider."*

### Claude Desktop

Open Settings › Developer › Edit Config (the file is `~/Library/Application Support/Claude/claude_desktop_config.json`) and add:

```json
{
  "mcpServers": {
    "ramraider": {
      "command": "/Applications/RamRaider.app/Contents/MacOS/ramraider-mcp"
    }
  }
}
```

Quit and reopen Claude Desktop.

### Codex (OpenAI)

```bash
codex mcp add ramraider -- /Applications/RamRaider.app/Contents/MacOS/ramraider-mcp
```

Or add to `~/.codex/config.toml`:

```toml
[mcp_servers.ramraider]
command = "/Applications/RamRaider.app/Contents/MacOS/ramraider-mcp"
```

### ChatGPT

ChatGPT connectors reach MCP servers over the internet (HTTPS). `ramraider-mcp` is a local stdio server and deliberately has no network listener, so ChatGPT can't launch it directly. Two options:

1. Use Codex, OpenAI's coding agent, which runs local MCP servers (see above).
2. Run a one-off report and paste it into ChatGPT:

   ```bash
   /Applications/RamRaider.app/Contents/MacOS/ramraider-mcp --diagnose | pbcopy
   ```

   Then ask ChatGPT, *"Here's a diagnostic report from my Mac. Why is it slow?"* and paste.

Exposing the server to ChatGPT over the internet would need an HTTP transport and a public tunnel, which would make your machine's process list reachable from outside. That isn't built.

## Tools

All tools are read-only (`readOnlyHint: true`) and return a one-line summary, the full JSON as text, and the same JSON as `structuredContent`.

| Tool | Arguments | What it returns |
|---|---|---|
| `diagnose_mac_speed` | `sample_seconds` (0.5–10, default 2) | Everything below plus ranked findings with a suggested fix each. Start here. |
| `get_memory_status` | none | Total, used, app, wired, compressed and cached memory, headroom after the safety buffer, pressure level, swap, GPU wired limit. |
| `get_top_processes` | `sort_by` (`memory` or `cpu`), `limit` (1–25, default 10), `sample_seconds` | Apps grouped with their helper processes, by memory or by CPU % (100% = one core). |
| `get_ai_apps` | `sample_seconds` | Claude, ChatGPT, Codex, Cursor, Windsurf, Perplexity, Copilot and Gemini: their own memory and CPU, plus the processes they started (MCP servers, language servers, shells) and the largest of those. |
| `get_local_llms` | none | Models loaded in Ollama or LM Studio (from their local APIs) and LLM processes found by name, with sizes and GPU share. |

CPU figures need two process scans, so tools that report CPU wait `sample_seconds` before answering.

## What it checks

| Area | Raised when | Severity |
|---|---|---|
| Memory | Swap grew more than 32 MB during the sample | critical |
| Memory | Pressure is critical, or headroom is below zero | critical |
| Memory | Pressure is warning, or headroom is under 4 GB | warning |
| Memory | 4 GB or more sits in swap but isn't growing | info |
| CPU | 90% or more busy across all cores | critical |
| CPU | 70% or more busy, or the 1-minute load is over 1.5 × cores | warning |
| CPU | One of the top 3 apps uses 80% CPU or more | warning |
| Thermal | macOS thermal state is serious (warning) or critical (critical) | warning / critical |
| Power | Low Power Mode is on | warning |
| Disk | Under 5 GB or 3% free (critical), or under 20 GB free (warning) | critical / warning |
| AI apps | An AI app uses 3 GB or more, or 50% CPU or more | warning |
| AI apps | The processes it started use 1.5 GB or more, or 50% CPU or more | warning |
| Local LLM | A model doesn't fully fit on the GPU, several models are loaded, or keep-alive holds memory for long | warning |
| System | Not restarted in 14 days or more | info |

With no warning or critical findings, the report says **"No local bottleneck found"** and points at the network or the service itself (status.anthropic.com, status.openai.com). Often that's the honest answer when Claude or ChatGPT feels slow.

AI apps are grouped by name:
- apps in an Applications folder keep their name ("Claude");
- app bundles elsewhere get "(background)" (for example the Claude Code CLI that Claude Desktop runs from Application Support);
- plain executables get "(CLI)".

A child process that is itself an AI app is reported under its own name only, never twice.

## Privacy

- Nothing leaves the Mac. The only network calls are to `127.0.0.1:11434` (Ollama) and `127.0.0.1:1234` (LM Studio), with a 500 ms timeout.
- Output contains app and process **names** and numbers. It leaves out file paths, process IDs, command-line arguments and your user name.
- It writes no files and changes no settings. Suggested fixes are text for you to act on.
- Remember that whatever the server returns goes to the AI assistant you connected it to, as part of your conversation.

## Testing it by hand

```bash
# Full report as JSON
ramraider-mcp --diagnose

# A raw MCP session
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"0"}}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
  '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_memory_status","arguments":{}}}' \
  | ramraider-mcp
```

Logs go to stderr, so stdout carries only JSON-RPC messages.

## Limits

- Processes owned by root or other users can't be read without root. Their memory still counts in the system-wide numbers, and the report gives the skipped count.
- CPU is sampled over a short window. A spike that ended before the call won't show.
- Network latency and service-side slowness can't be measured from here. The report only rules out local causes.
- Protocol versions 2025-06-18, 2025-03-26 and 2024-11-05 are supported. Tools only: no resources or prompts.
