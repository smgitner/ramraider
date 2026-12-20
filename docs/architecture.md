# RamRaider architecture

## Data flow

```
             every 2 s (configurable)                 every 5 s
MemorySampler ──► MemorySnapshot ─┐     ProcessScanner ──► ScanResult ─┐
   (Mach + sysctl, main actor)    │      (libproc, detached task)      │
                                  │     LLMAPIClient ──► Ollama / LM Studio models
DispatchSource memory-pressure ───┤      (URLSession, 500 ms timeout)  │
   (immediate resample)           │                                    ▼
                                  │                 LLMDetector.detect (pure, detached)
                                  ▼                                    │
                         HeadroomModel (@Observable, @MainActor) ◄─────┘
                           │  breakdown = HeadroomCalculator.breakdown(snapshot, llmUsage, buffer)
                           │  status    = HeadroomCalculator.status(pressure, headroom, swapGrowing)
                           │  alerts    = AlertPolicy.evaluate(...) → AlertManager.post
                           │  advice    = LLMAdvisor.advice(...)  ("What to do" tips)
                           ▼
              MenuBarLabel · PopoverView · SettingsView
```

## Principles

- **Pure core, thin I/O shell.** `MemorySnapshot`, `HeadroomCalculator`, `LLMNameMatcher`, `LLMDetector`, `LLMAdvisor`, `AppGroup`, `AlertPolicy` and `LLMAPIParser` are pure value logic, tested with fake inputs. Only `MemorySampler`, `ProcessScanner`, `LLMAPIClient` and `AlertManager` talk to the OS.
- **Headroom comes from system counters only.** LLM detection only splits the bar. A wrong or missing LLM reading can never make the headroom number wrong.
- **Cheap sampling.** A memory sample is one Mach call plus three sysctls. Process scans run off the main thread and cache each process's identity (name, path, bundle, arguments) by (pid, start time), so steady-state scans only call `proc_pid_rusage`. Measured at about 0.5% of one core on a 32 GB M-series Mac with about 1,000 processes.
- **Honest UI.** There are empty states ("No local LLM detected", "size unknown"), every LLM entry is labelled with its data source, and the unreadable-process count is shown.

## Concurrency

Swift 6 language mode with complete strict concurrency.

- `HeadroomModel` and `AppSettings` are `@MainActor @Observable`.
- `MemorySampler`, `LLMAPIClient` and `ProcessScanner` are `Sendable` final classes. The scanner's identity cache is guarded by `OSAllocatedUnfairLock`.
- The two loops are `Task`s owned by the model. The memory-pressure source fires on the main queue and calls `MainActor.assumeIsolated`.

## MCP server (`ramraider-mcp`)

A separate command-line target that reuses the app's Memory, Processes, LLM and HeadroomCalculator sources. It has no UI and no dependencies; XcodeGen embeds it in `RamRaider.app/Contents/MacOS/`, where the app's signature covers it.

```
stdin (newline-delimited JSON-RPC 2.0) ──► MCPServer.handle(line:)
                                            │ initialize · ping · tools/list · tools/call
                                            ▼
                              DiagnosticsCollector.collect(sampleSeconds:)
   scan #1 + CPU ticks + MemorySampler ─┐   (Ollama / LM Studio fetched in parallel)
   sleep sample_seconds                 │
   scan #2 + CPU ticks ─────────────────┤
                                        ▼
       ProcessUsage (CPU %, app groups, AI-app process trees)   SystemProbe (load, thermal, disk)
       HeadroomCalculator · LLMDetector · LLMAdvisor
                                        ▼
                      SlowdownAnalyzer.findings (pure rules) ──► DiagnosticReport (Encodable)
                                        ▼
stdout ◄── result: summary text + JSON text + structuredContent          stderr ◄── logs
```

- **Pure rules.** `ProcessUsage` and `SlowdownAnalyzer` take values and return values, and are unit-tested with synthetic process trees and states.
- **CPU % needs two scans.** Per-process CPU comes from the change in `ri_user_time + ri_system_time` (Mach ticks converted with `mach_timebase_info`) between two scans, so CPU-reporting tools block for `sample_seconds`.
- **AI-app trees.** Each AI app's descendants are found through `pbi_ppid`. A descendant that is itself an AI app (the Claude app running the Claude Code CLI) is reported under its own name only.
- **Privacy by construction.** `DiagnosticReport` has no fields for paths, pids, arguments or user names, so they can't leak into a conversation.
- **Settings.** Inside the app bundle the server's main bundle is RamRaider's, so it reads `UserDefaults.standard` (the app's safety buffer); run elsewhere, it reads the `app.ramraider.RamRaider` suite.

## Why some choices were made

- **127.0.0.1 instead of `localhost`.** Ollama and LM Studio bind IPv4 loopback by default; `localhost` can try `::1` first and wait for it to fail.
- **Non-template NSImage for the dot.** `MenuBarExtra` renders SF Symbols as monochrome templates, so the coloured dot is drawn into an `NSImage` with `isTemplate = false`.
- **Ad-hoc signing + hardened runtime.** This is "Sign to Run Locally". The sandbox is off because `proc_pid_rusage` on other processes doesn't work inside the App Sandbox.
- **Generated `.xcodeproj` is committed** so the project builds with plain `xcodebuild` without XcodeGen installed. `project.yml` stays the source of truth.

## Mac App Store target

`RamRaiderStore` uses the same memory sampler, headroom calculation, menu bar, and alert policy as the local app. Its separate target enables App Sandbox and the network client entitlement for the Ollama and LM Studio loopback APIs. It compiles out cross-process scanning and omits the MCP executable and setup UI. The local target retains those features.

`scripts/mac-app-store.sh check` tests the shared core and runs a live sample in an ad-hoc sandboxed archive. The store package action archives without the smoke-test code, exports locally through Xcode, and verifies the signature and sandbox entitlement on the exported payload. See [the release guide](mac-app-store.md).
