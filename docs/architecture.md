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

## Why some choices were made

- **127.0.0.1 instead of `localhost`.** Ollama and LM Studio bind IPv4 loopback by default; `localhost` can try `::1` first and wait for it to fail.
- **Non-template NSImage for the dot.** `MenuBarExtra` renders SF Symbols as monochrome templates, so the coloured dot is drawn into an `NSImage` with `isTemplate = false`.
- **Ad-hoc signing + hardened runtime.** This is "Sign to Run Locally". The sandbox is off because `proc_pid_rusage` on other processes doesn't work inside the App Sandbox.
- **Generated `.xcodeproj` is committed** so the project builds with plain `xcodebuild` without XcodeGen installed. `project.yml` stays the source of truth.
