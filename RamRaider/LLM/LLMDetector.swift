import Foundation

/// One row in the "Local LLMs" section.
struct LLMEntry: Identifiable, Sendable, Equatable {
    enum Source: Sendable, Equatable {
        case ollamaAPI
        case lmStudioAPI
        case process
    }

    var id: String
    var name: String
    var bytes: Int
    var gpuBytes: Int
    /// False when the runtime told us a model is loaded but not how big it is.
    var memoryKnown: Bool
    var source: Source
    var detail: String?
    var expiresAt: Date?

    var sourceLabel: String {
        switch source {
        case .ollamaAPI: "via Ollama API"
        case .lmStudioAPI: memoryKnown ? "via LM Studio API + process" : "via LM Studio API"
        case .process: "estimated from process"
        }
    }
}

struct DetectionResult: Sendable, Equatable {
    var llmEntries: [LLMEntry]
    var topApps: [AppGroup]
    var unreadableCount: Int

    var llmUsage: LLMUsage {
        LLMUsage(
            totalBytes: llmEntries.reduce(0) { $0 + $1.bytes },
            gpuBytes: llmEntries.reduce(0) { $0 + $1.gpuBytes }
        )
    }

    static let empty = DetectionResult(llmEntries: [], topApps: [], unreadableCount: 0)
}

/// Merges the API layer (accurate) with the process layer (fallback). Pure, so it is tested
/// with fake processes and fake API responses.
enum LLMDetector {
    private static let ollamaPatterns: Set<String> = ["ollama", "ollama_llama_server"]
    private static let lmStudioPatterns: Set<String> = ["lm studio", "lms"]

    static func detect(
        scan: ScanResult,
        matcher: LLMNameMatcher,
        ollama: [OllamaModel]?,
        lmStudio: [LMStudioModel]?,
        topAppCount: Int = 6
    ) -> DetectionResult {
        var matched: [(sample: ProcessSample, pattern: String)] = []
        var others: [ProcessSample] = []
        for sample in scan.samples {
            if let pattern = matcher.match(sample) {
                matched.append((sample, pattern))
            } else {
                others.append(sample)
            }
        }

        var entries: [LLMEntry] = []

        // API layer: Ollama reports exact model sizes, so its processes are not counted again.
        if let ollama {
            entries += ollama.map { model in
                LLMEntry(
                    id: "ollama:\(model.name)",
                    name: model.name,
                    bytes: model.sizeBytes,
                    gpuBytes: min(model.vramBytes, model.sizeBytes),
                    memoryKnown: true,
                    source: .ollamaAPI,
                    detail: model.vramBytes > 0 ? "\(ByteFormat.gigabytes(model.vramBytes)) on GPU" : nil,
                    expiresAt: model.expiresAt
                )
            }
            matched.removeAll { isOllama($0.sample, pattern: $0.pattern) }
        }

        // Process layer: one entry per app/executable group.
        var processGroups: [String: (name: String, bytes: Int, count: Int, patterns: Set<String>)] = [:]
        for (sample, pattern) in matched {
            let key = sample.bundlePath ?? sample.groupName
            var group = processGroups[key] ?? (sample.groupName, 0, 0, [])
            group.bytes += sample.footprint
            group.count += 1
            group.patterns.insert(pattern)
            processGroups[key] = group
        }

        let loadedLMStudio = (lmStudio ?? []).filter(\.isLoaded)
        var attachedLMStudio = loadedLMStudio.isEmpty

        for (key, group) in processGroups {
            let processWord = group.count == 1 ? "process" : "processes"
            var entry = LLMEntry(
                id: "process:\(key)",
                name: group.name,
                bytes: group.bytes,
                gpuBytes: 0,
                memoryKnown: true,
                source: .process,
                detail: "\(group.count) \(processWord)"
            )
            if !loadedLMStudio.isEmpty, !group.patterns.isDisjoint(with: lmStudioPatterns) {
                entry.source = .lmStudioAPI
                entry.detail = "Loaded: " + loadedLMStudio.map(\.id).joined(separator: ", ")
                attachedLMStudio = true
            }
            entries.append(entry)
        }

        // LM Studio says models are loaded but we found no LM Studio process to measure.
        if !attachedLMStudio {
            entries += loadedLMStudio.map { model in
                LLMEntry(
                    id: "lmstudio:\(model.id)",
                    name: model.id,
                    bytes: 0,
                    gpuBytes: 0,
                    memoryKnown: false,
                    source: .lmStudioAPI,
                    detail: model.quantization
                )
            }
        }

        entries.sort { $0.bytes == $1.bytes ? $0.name < $1.name : $0.bytes > $1.bytes }

        return DetectionResult(
            llmEntries: entries,
            topApps: Array(AppGroup.group(others).prefix(topAppCount)),
            unreadableCount: scan.unreadableCount
        )
    }

    private static func isOllama(_ sample: ProcessSample, pattern: String) -> Bool {
        ollamaPatterns.contains(pattern) || sample.groupName.lowercased() == "ollama"
    }
}
