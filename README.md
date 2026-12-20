# RamRaider

A native macOS menu bar app that answers one question while you run a local LLM (Ollama, LM Studio, MLX, llama.cpp…) next to your normal apps on an Apple Silicon Mac:

> **How much more memory can my apps use before macOS falls into heavy compression and swap?**

That number is the **headroom**. It sits in the menu bar next to a coloured dot. Click it to see where the memory went.

![Popover: headroom, stacked memory bar, local LLMs, top apps](docs/images/popover.png)

## Contents

- [Requirements](#requirements)
- [Build and run](#build-and-run)
- [Mac App Store builds](#mac-app-store-builds)
- [Using RamRaider](#using-ramraider)
- [How the numbers are calculated](#how-the-numbers-are-calculated)
- [How LLMs are detected](#how-llms-are-detected)
- [What to do: the advice rules](#what-to-do-the-advice-rules)
- [MCP server: ask Claude or ChatGPT why your Mac is slow](#mcp-server-ask-claude-or-chatgpt-why-your-mac-is-slow)
- [Verifying against Activity Monitor](#verifying-against-activity-monitor)
- [Known caveats](#known-caveats)
- [Project layout](#project-layout)
- [Docs](#docs)

## Requirements

- Apple Silicon Mac, macOS 14 Sonoma or later
- Xcode 16 or later (built and tested with Xcode 27.2 / Swift 6.4)
- Optional: [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`), only needed if you change `project.yml`

No third-party dependencies.

## Build and run

```bash
# Build (Release)
xcodebuild -project RamRaider.xcodeproj -scheme RamRaider -configuration Release -derivedDataPath build/DerivedData build

# Run the unit tests
xcodebuild -project RamRaider.xcodeproj -scheme RamRaider -derivedDataPath build/DerivedData test

# Launch
open build/DerivedData/Build/Products/Release/RamRaider.app
```

The Xcode project is generated from `project.yml`. After editing `project.yml`, regenerate it with `xcodegen generate`. You can also open `RamRaider.xcodeproj` in Xcode and press ⌘R.

To install, copy `RamRaider.app` to `/Applications`. **Launch at login** works most reliably from there.

**Signing:** the app is signed ad hoc ("Sign to Run Locally") with the hardened runtime enabled and the App Sandbox off. The sandbox has to be off because the app reads other processes' memory. An ad-hoc build runs on the Mac that built it. To share it, sign with a Developer ID and notarize.

### Rendering a snapshot (developer check)

```bash
build/DerivedData/Build/Products/Release/RamRaider.app/Contents/MacOS/RamRaider --render-snapshot /tmp/ramraider
```

This waits for one sample and one process scan. It then writes `popover.png` and `menubar.png` rendered from live data, prints the raw numbers, and quits. It's useful when macOS hides the menu bar item in the overflow (•••) or when you want the raw values to compare with `vm_stat`.

## Mac App Store builds

In DevGlow, run **RamRaider 1 — Check Mac App Store Build** to test a sandboxed archive, then **RamRaider 2 — Build Signed Mac App Store Package** to export an installer for App Store Connect. See the [Mac App Store release guide](docs/mac-app-store.md) for signing and first-sale setup.

The walkthrough below covers the full local build. The store build keeps memory headroom, alerts and Ollama/LM Studio API detection. The local build includes Top Apps, process-based model detection and the MCP server.

## Using RamRaider

**Menu bar:** a dot plus the headroom, e.g. `● 12.4 GB`. In Settings you can switch to a percentage of RAM.

| Dot | Meaning |
|---|---|
| 🟢 green | Pressure normal and more than 4 GB of headroom |
| 🟡 yellow | Pressure *warning*, or less than 4 GB of headroom |
| 🔴 red | Pressure *critical*, or swap is actively growing (more than 64 MB in the last 30 s) |

**Popover (click the menu bar item):**

- Big headroom number, total RAM, and the current pressure level
- A stacked bar: **LLM | Apps | System (wired) | Compressed | Free/cached**, with a legend in GB
- **What to do:** up to three ranked tips for running your model efficiently, such as unloading a model, closing a big app, using a smaller quantization, or how big a model still fits. Commands come with a copy button (see [the rules](#what-to-do-the-advice-rules))
- **Local LLMs:** each loaded model or LLM process, its memory, where the number came from, and for Ollama how long until the model unloads
- **Top apps:** the six largest apps by memory footprint, with helper processes grouped under their app
- Swap used, the GPU wired-memory cap, Settings (⌘,), **Connect AI…** (the built-in MCP setup guide), Quit (⌘Q)
- Under **What to do**, two big buttons next to the copyable commands: **Open Terminal** (copy a command, open Terminal, paste with ⌘V) and **Purge Memory** (asks first, then runs macOS's `purge` with your admin password to empty the disk cache; it doesn't close apps or shrink a loaded model; not in the App Store build)
- **About** is in Settings: version, “RamRaider © SMG Mediaworks LLC” and a button for the standard About panel

**Settings:** safety buffer (default 2 GB), refresh interval (default 2 s), low-headroom alert threshold (default 3 GB), alerts on/off, launch at login, GB vs %, the list of LLM process names, and a button to open the MCP setup guide.

**Alerts:** a notification when headroom drops below your threshold or pressure turns critical. You get at most one notification every 5 minutes. macOS asks for notification permission on first launch.

## How the numbers are calculated

Every 2 s RamRaider reads `host_statistics64(HOST_VM_INFO64)` and a few sysctls. These are the same counters Activity Monitor's Memory tab uses.

| Quantity | Formula | Activity Monitor equivalent |
|---|---|---|
| Total | `sysctl hw.memsize` | Physical Memory |
| App memory | `(internal_page_count − purgeable_count) × page size` | App Memory |
| Wired | `wire_count × page size` | Wired Memory |
| Compressed | `compressor_page_count × page size` | Compressed |
| **Used** | **App + Wired + Compressed** | **Memory Used** |
| Cached | `(external_page_count + purgeable_count) × page size` | Cached Files |
| Swap | `sysctl vm.swapusage` | Swap Used |
| Pressure | `sysctl kern.memorystatus_vm_pressure_level` (1 normal, 2 warning, 4 critical), plus a `DispatchSource` memory-pressure source that triggers an immediate resample | Memory Pressure graph |
| GPU cap | `sysctl iogpu.wired_limit_mb` (0 = macOS default) | — |

The page size comes from `host_page_size` (16 KB on Apple Silicon). It returns the same value as `vm_kernel_page_size`, which Swift 6 can't read directly.

**Headroom = Total − Used − Safety buffer.**

Cached files don't count against headroom, because macOS drops them as soon as apps need the memory. The safety buffer (default 2 GB) is held back so the number means "comfortably available" rather than "until zero". Headroom can go negative. The menu bar then shows `0.0 GB` and the dot turns yellow or red.

**The stacked bar** splits *Used* into segments that always add up to total RAM:

- **LLM:** memory reported by the LLM runtime (see below). GPU-resident memory (Ollama's `size_vram`) is taken out of *wired* first, because Metal wires model weights while they're loaded. CPU-side and process-estimated memory is taken out of *app memory* first. LLM memory is capped at App + Wired, so a bad report can't push other segments negative.
- **Apps:** app memory minus the LLM's share
- **System (wired):** wired memory minus the LLM's share
- **Compressed:** compressor memory
- **Free / cached:** Total − Used

Attributing memory to the LLM changes only how the bar is split. It never changes the headroom.

> Deliberate deviation from the original brief: it defined Apps as `used − llm − wired`, which would count compressed memory twice in the bar. RamRaider shows Compressed as its own segment, so Apps excludes it.

**Per-process memory** (Top apps and process-detected LLMs) is `proc_pid_rusage(RUSAGE_INFO_V4).ri_phys_footprint`, the same number as Activity Monitor's *Memory* column. Processes inside an app bundle are grouped under the outermost `.app` (all of Chrome's helpers count as "Google Chrome"), and WebKit's shared helpers are grouped as "WebKit (Safari & web views)". Processes are scanned every 5 s off the main thread. Each process's name and path are cached by pid and start time, so later scans only read footprints.

## How LLMs are detected

1. **API layer (preferred, most accurate).** Polled every 5 s with a 500 ms timeout. A server that isn't running is skipped silently.
   - **Ollama:** `GET http://127.0.0.1:11434/api/ps` gives each loaded model's `size`, `size_vram` and `expires_at`. Shown as *"via Ollama API"* with an unload countdown. When this API answers, Ollama's own processes aren't counted again.
   - **LM Studio:** `GET http://127.0.0.1:1234/api/v0/models`, keeping models with `state == "loaded"`. LM Studio doesn't report memory, so RamRaider shows the LM Studio app's process footprint labelled with the loaded model names (*"via LM Studio API + process"*). If no LM Studio process can be found, the model is listed as *size unknown* and adds nothing to the bar.
   - Local HTTP is allowed by `NSAllowsLocalNetworking` in `Info.plist`.
2. **Process layer (fallback).** Each process's name and app name are matched against a user-editable list. The default list: `ollama`, `ollama_llama_server`, `llama-server`, `llama-cli`, `LM Studio`, `lms`, `mlx_lm`, `mlx`, `Jan`, `GPT4All`, `koboldcpp`.
   - A name matches when it equals a pattern or starts with the pattern followed by a non-alphanumeric character. Matching ignores case. So `ollama` matches `ollama_llama_server`, but `lms` doesn't match `lmsd`.
   - For Python processes RamRaider also reads the command-line arguments (`KERN_PROCARGS2`), so `python -m mlx_lm.server` is detected. Arguments are used only for matching. They're never displayed, stored or logged.
   - These entries are labelled *"estimated from process"*.

LLM processes are left out of the *Top apps* list so they aren't counted twice.

## What to do: the advice rules

`LLMAdvisor` turns the live readings into at most three tips, most urgent first. Each rule depends only on measured values:

| Situation | Tip | Copyable command |
|---|---|---|
| Pressure critical, swap growing, or headroom below zero (**urgent**), or under 4 GB / pressure warning (**suggestion**) | Unload the largest model; close the largest app (≥ 1 GB); use a smaller or 4-bit model or a shorter context | `ollama stop <model>` / `lms unload --all` |
| An Ollama model has less than 95% of its weights on the GPU | It's running partly on the CPU (slow); free memory or pick a smaller model. If the GPU limit is the macOS default, it also offers to raise it, leaving 8 GB for macOS | `sudo sysctl iogpu.wired_limit_mb=<RAM − 8 GB>` (resets at restart) |
| Two or more models loaded and headroom under 8 GB | Unload the unused ones | `launchctl setenv OLLAMA_MAX_LOADED_MODELS 1` |
| An Ollama model with `keep_alive -1` (never unloads) | Let idle models unload after 5 minutes | `launchctl setenv OLLAMA_KEEP_ALIVE 5m` |
| ≥ 0.5 GB in swap that isn't growing | Info only: leftover swap is harmless | — |
| Plenty of room | How big a model still fits: the smaller of headroom and the GPU wired limit minus what models already use, converted to a parameter count | — |

Rules of thumb: a 4-bit (Q4_K_M) model needs about **0.6 GB per billion parameters plus ~1 GB** for context. When `iogpu.wired_limit_mb` is 0, macOS's GPU limit is about **2/3 of RAM on Macs with 36 GB or less, and 3/4 above that**. RamRaider never runs these commands itself. It only shows them for you to copy.

## MCP server: ask Claude or ChatGPT why your Mac is slow

The app bundle also contains `ramraider-mcp`, a read-only [MCP](https://modelcontextprotocol.io) server. Claude Code, Claude Desktop and Codex can call it to diagnose a slow Mac. It checks memory pressure and swap, CPU hogs, heat, Low Power Mode, disk space, how heavy the Claude / ChatGPT / Cursor apps and the MCP servers they started are, and local LLMs. It answers with ranked findings and a fix for each, and says "No local bottleneck found" when the slowness is the network or the service.

```bash
claude mcp add --scope user ramraider -- /Applications/RamRaider.app/Contents/MacOS/ramraider-mcp
```

**Built-in help:** click **Connect AI…** in the popover (or Settings › AI assistants). The window shows the server's real path, a Test Server button, and for Claude Code, Claude Desktop, Codex and ChatGPT: **1. Load it** (the exact command or config snippet, with copy buttons), **2. Turn it on** (restart and how to check it's connected), and **3. What to ask**. For ChatGPT it has a Copy Diagnostic Report button.

ChatGPT can't launch local MCP servers. Run `ramraider-mcp --diagnose | pbcopy` and paste the report instead. Setup for every client, the five tools, the rules and the privacy notes are in [docs/mcp.md](docs/mcp.md).

## Verifying against Activity Monitor

1. Open **Activity Monitor → Memory** and look at the summary panel at the bottom.
2. **Memory Used** should be within a few hundred MB of **Total − Free/cached** in the RamRaider popover. The two apps sample at different moments, so expect small drift. App Memory, Wired, Compressed and Swap map one-to-one (table above).
3. Compare **Top apps** with Activity Monitor's Memory column. Activity Monitor lists Chrome's helpers separately, so add them up, or use View → All Processes, Hierarchically.
4. Load a model and watch the LLM segment grow:

   ```bash
   ollama run llama3.2
   ```

   Within 5 s the **Local LLMs** section shows `llama3.2:latest` *via Ollama API*, with the same size `ollama ps` reports and an "Unloads in…" countdown. The purple **LLM** segment grows by that amount, mostly out of *System (wired)*, and the headroom drops by roughly the model size. Then run:

   ```bash
   ollama stop llama3.2
   ```

   The model disappears and the headroom recovers.
5. For raw counters, run `vm_stat` next to `RamRaider --render-snapshot /tmp/rr`. Anonymous − purgeable pages × 16384 should match `app=`, and "Pages occupied by compressor" × 16384 should match `compressed=`.

## Known caveats

- **mmap under-counting.** llama.cpp-based runtimes (Ollama, llama-server, LM Studio, koboldcpp) memory-map model weights. Mapped, file-backed pages often don't appear in a process's `ri_phys_footprint`, so the process layer can under-report a model's size by gigabytes. When an API reports a size, RamRaider uses it instead and labels the source. The *headroom* number isn't affected, because it comes from system-wide counters.
- **Root processes can't be read.** Without root, `proc_pid_rusage` fails for processes owned by root or other users (`WindowServer`, `kernel_task`, most daemons). RamRaider skips them and says how many were skipped. Their memory still counts in the system-wide numbers.
- **GPU cap default.** When `iogpu.wired_limit_mb` is 0, macOS picks the GPU wired limit itself, roughly 75% of RAM on larger Macs and about two-thirds on smaller ones. The footer shows "default (~75% of RAM)"; the advice uses the 2/3 vs 3/4 estimate.
- **Advice is guidance, not a guarantee.** Parameter counts and the GPU-limit default are rules of thumb. The GPU-offload tip only appears for Ollama, because it's the only runtime that reports how much of a model is on the GPU.
- **Attribution is an estimate.** Unified memory doesn't label pages by owner. The LLM split between wired and app memory follows the runtime's GPU/CPU report or a reasonable default. Totals are exact; the split is approximate.
- **Ad-hoc signing.** Launch at login and notifications work with the ad-hoc signature on the Mac that built the app. macOS may ask you to approve the login item in System Settings → General → Login Items.
- **Menu bar overflow.** On a crowded menu bar macOS may hide the item behind the ••• overflow. Drag it with ⌘ to reorder, or use `--render-snapshot` to check it.

## Project layout

```
project.yml                  XcodeGen spec (source of truth for the Xcode project)
RamRaider/
  App/RamRaiderApp.swift     MenuBarExtra + Settings scenes
  Memory/                    MemorySnapshot (pure math), MemorySampler (Mach + sysctl)
  Processes/                 ProcessScanner (libproc), AppGroup (helper grouping)
  LLM/                       LLMAPIClient (Ollama / LM Studio), LLMNameMatcher, LLMDetector, LLMAdvisor
  Model/                     HeadroomCalculator (pure), HeadroomModel (@Observable), AppSettings
  Alerts/                    AlertPolicy (pure debounce), AlertManager (UserNotifications)
  UI/                        MenuBarLabel, PopoverView, MemoryBarView, SettingsView, MCPHelpView, SnapshotRenderer
  Help/                      MCPSetupGuide (pure): per-app load / turn-on steps built from the server's real path
  Diagnostics/               SystemProbe (CPU ticks, load, thermal, disk), ProcessUsage, SlowdownAnalyzer (pure),
                             DiagnosticsCollector, DiagnosticReport (JSON shape)
RamRaiderMCP/                ramraider-mcp: stdio JSON-RPC server + --diagnose CLI, embedded in the app
RamRaiderTests/              Swift Testing suites with fake stats (85 tests)
docs/                        Architecture notes and roadmap
```

## Docs

- [docs/architecture.md](docs/architecture.md): data flow, threading, and design decisions
- [docs/mcp.md](docs/mcp.md): the MCP server, setup for Claude / Codex / ChatGPT, tools and privacy
- [docs/roadmap.md](docs/roadmap.md): what's done and what's next
