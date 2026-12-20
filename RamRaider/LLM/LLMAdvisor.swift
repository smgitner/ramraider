import Foundation

/// One piece of advice for the "What to do" section.
struct AdviceTip: Identifiable, Sendable, Equatable {
    enum Severity: Int, Sendable, Comparable {
        case urgent = 0      // memory is overcommitted right now
        case suggestion = 1  // something worth changing
        case info = 2        // good to know
        case ok = 3          // all clear / capacity hint

        static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    var id: String
    var severity: Severity
    var title: String
    var detail: String
    /// A shell command the user can copy (e.g. `ollama stop llama3.2:latest`).
    var command: String?
}

/// Turns the live readings into a short, ranked list of things to do so a local LLM runs well
/// next to normal apps. Pure: every rule is driven by the inputs, so it is unit-tested with
/// fake states. Rules of thumb used:
/// - A 4-bit (Q4_K_M) model needs about 0.6 GB per billion parameters, plus ~1 GB for context.
/// - When `iogpu.wired_limit_mb` is 0, macOS lets the GPU wire roughly 2/3 of RAM on Macs with
///   36 GB or less and roughly 3/4 above that.
enum LLMAdvisor {
    static let maxTips = 3
    static let gbPerBillionParamsQ4 = 0.6
    static let contextOverheadGB = 1.0
    /// Memory left for macOS and apps when suggesting a higher GPU limit.
    static let reservedForSystem = 8 * ByteFormat.gibibyte

    struct Input: Sendable {
        var snapshot: MemorySnapshot
        var breakdown: MemoryBreakdown
        var swapGrowing: Bool
        var llms: [LLMEntry]
        var topApps: [AppGroup]
    }

    static func advice(for input: Input) -> [AdviceTip] {
        var tips: [AdviceTip] = []
        let snapshot = input.snapshot
        let headroom = input.breakdown.headroom
        let knownLLMs = input.llms.filter { $0.memoryKnown && $0.bytes > 0 }
        let biggestLLM = knownLLMs.max { $0.bytes < $1.bytes }
        let biggestApp = input.topApps.first { $0.bytes >= ByteFormat.gibibyte }

        let overcommitted = snapshot.pressure == .critical || input.swapGrowing || headroom < 0
        let tight = overcommitted || snapshot.pressure == .warning || headroom < HeadroomCalculator.comfortableHeadroom

        // 1. Out of room: free memory, biggest wins first.
        if tight {
            let severity: AdviceTip.Severity = overcommitted ? .urgent : .suggestion
            let why = overcommitted
                ? (input.swapGrowing ? "macOS is swapping to disk, which makes the model and your apps crawl." : "macOS is compressing memory hard.")
                : "Headroom is under \(ByteFormat.gigabytes(HeadroomCalculator.comfortableHeadroom, decimals: 0))."

            if let llm = biggestLLM {
                tips.append(AdviceTip(
                    id: "unload:\(llm.id)",
                    severity: severity,
                    title: "Unload \(llm.name) when you're not using it",
                    detail: "\(why) Unloading it frees about \(ByteFormat.gigabytes(llm.bytes)).",
                    command: unloadCommand(for: llm)
                ))
            }
            if let app = biggestApp {
                tips.append(AdviceTip(
                    id: "app:\(app.id)",
                    severity: severity,
                    title: "Close \(app.name) or some of its windows",
                    detail: "It's using \(ByteFormat.gigabytes(app.bytes))\(app.processCount > 1 ? " across \(app.processCount) processes" : ""). \(biggestLLM == nil ? why : "That memory goes straight back to the model.")",
                    command: nil
                ))
            }
            if biggestLLM != nil {
                tips.append(AdviceTip(
                    id: "smaller-model",
                    severity: .suggestion,
                    title: "Use a smaller or more compressed model",
                    detail: "A 4-bit build (Q4_K_M) needs about half the memory of an 8-bit one. A shorter context length (num_ctx) also shrinks the KV cache by gigabytes.",
                    command: nil
                ))
            }
        }

        // 2. A model that doesn't fit on the GPU runs partly on the CPU, which is much slower.
        let gpuCap = gpuWiredLimit(snapshot)
        for llm in knownLLMs where llm.source == .ollamaAPI && llm.gpuBytes < llm.bytes * 95 / 100 {
            let percent = llm.bytes > 0 ? llm.gpuBytes * 100 / llm.bytes : 0
            let baseDetail = "Only \(percent)% of it is in GPU memory, so the rest runs on the CPU and generates slowly. Free memory or choose a smaller model."
            #if RAMRAIDER_APP_STORE
            let detail = baseDetail
            let command: String? = nil
            #else
            var detail = baseDetail
            var command: String?
            if snapshot.gpuWiredLimitMB == 0, snapshot.totalBytes - reservedForSystem > gpuCap {
                let limitMB = (snapshot.totalBytes - reservedForSystem) / ByteFormat.mebibyte
                detail += " Advanced: raise the GPU memory limit (keeps \(ByteFormat.gigabytes(reservedForSystem, decimals: 0)) for macOS; resets when you restart)."
                command = "sudo sysctl iogpu.wired_limit_mb=\(limitMB)"
            }
            #endif
            tips.append(AdviceTip(
                id: "gpu-offload:\(llm.id)",
                severity: .suggestion,
                title: "\(llm.name) doesn't fully fit on the GPU",
                detail: detail,
                command: command
            ))
        }

        // 3. Several models loaded at once.
        if knownLLMs.count >= 2, headroom < 2 * HeadroomCalculator.comfortableHeadroom {
            let total = knownLLMs.reduce(0) { $0 + $1.bytes }
            let usesOllama = knownLLMs.contains { $0.source == .ollamaAPI }
            tips.append(AdviceTip(
                id: "multiple-models",
                severity: .suggestion,
                title: "\(knownLLMs.count) models are loaded at once",
                detail: "Together they hold \(ByteFormat.gigabytes(total)). Unload the ones you aren't using\(usesOllama ? ", or limit Ollama to one model at a time (then restart Ollama)" : "").",
                command: usesOllama ? "launchctl setenv OLLAMA_MAX_LOADED_MODELS 1" : nil
            ))
        }

        // 4. Ollama models pinned in memory forever (keep_alive -1).
        let now = snapshot.timestamp
        for llm in knownLLMs where llm.source == .ollamaAPI {
            guard let expires = llm.expiresAt, expires.timeIntervalSince(now) > 365 * 24 * 3600 else { continue }
            tips.append(AdviceTip(
                id: "keep-alive:\(llm.id)",
                severity: tight ? .suggestion : .info,
                title: "\(llm.name) never unloads",
                detail: "It's set to stay loaded (keep_alive -1), holding \(ByteFormat.gigabytes(llm.bytes)) even when idle. Let Ollama unload idle models after 5 minutes instead (then restart Ollama).",
                command: "launchctl setenv OLLAMA_KEEP_ALIVE 5m"
            ))
        }

        // 5. Old swap that isn't growing.
        if !input.swapGrowing, snapshot.swapUsedBytes >= ByteFormat.gibibyte / 2 {
            tips.append(AdviceTip(
                id: "old-swap",
                severity: .info,
                title: "\(ByteFormat.gigabytes(snapshot.swapUsedBytes)) is sitting in swap",
                detail: "Left over from earlier memory pressure. It isn't slowing anything down unless it keeps growing; it clears as apps touch that memory again or after a restart.",
                command: nil
            ))
        }

        // 6. Capacity: how big a model still fits, on the GPU and in RAM.
        if !tight {
            let gpuInUse = knownLLMs.reduce(0) { $0 + $1.gpuBytes }
            let room = max(0, min(headroom, gpuCap - gpuInUse))
            if room >= ByteFormat.gibibyte {
                let roomGB = Double(room) / Double(ByteFormat.gibibyte)
                let params = Int((roomGB - contextOverheadGB) / gbPerBillionParamsQ4)
                let size = params >= 1 ? " That's roughly a \(params)B-parameter model at 4-bit (Q4_K_M)." : ""
                if knownLLMs.isEmpty {
                    tips.append(AdviceTip(
                        id: "capacity",
                        severity: .ok,
                        title: "Room for a model up to about \(ByteFormat.gigabytes(room, decimals: 0))",
                        detail: "No local model is loaded.\(size) Keep the safety buffer free for your apps.",
                        command: nil
                    ))
                } else {
                    let allOnGPU = knownLLMs.allSatisfy { $0.source != .ollamaAPI || $0.gpuBytes >= $0.bytes * 95 / 100 }
                    tips.append(AdviceTip(
                        id: "capacity",
                        severity: .ok,
                        title: allOnGPU ? "Your model fits, with room to spare" : "About \(ByteFormat.gigabytes(room, decimals: 0)) still free",
                        detail: "About \(ByteFormat.gigabytes(room, decimals: 0)) more fits alongside it.\(size)",
                        command: nil
                    ))
                }
            }
        }

        // Keep the most important tips; remove duplicates by id; stable within a severity.
        var seen = Set<String>()
        return tips
            .enumerated()
            .sorted { ($0.element.severity, $0.offset) < ($1.element.severity, $1.offset) }
            .map(\.element)
            .filter { seen.insert($0.id).inserted }
            .prefix(maxTips)
            .map { $0 }
    }

    /// The memory the GPU may wire: the explicit `iogpu.wired_limit_mb`, or macOS's default.
    static func gpuWiredLimit(_ snapshot: MemorySnapshot) -> Int {
        if let mb = snapshot.gpuWiredLimitMB, mb > 0 { return mb * ByteFormat.mebibyte }
        let fraction = snapshot.totalBytes > 36 * ByteFormat.gibibyte ? 0.75 : 2.0 / 3.0
        return Int(Double(snapshot.totalBytes) * fraction)
    }

    static func unloadCommand(for llm: LLMEntry) -> String? {
        switch llm.source {
        case .ollamaAPI: "ollama stop \(llm.name)"
        case .lmStudioAPI: "lms unload --all"
        case .process: nil
        }
    }
}
