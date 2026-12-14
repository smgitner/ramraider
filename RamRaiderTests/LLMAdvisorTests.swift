import Foundation
import Testing
@testable import RamRaider

private let GiB = ByteFormat.gibibyte
private let now = Date(timeIntervalSince1970: 1_000_000)

/// Fake state: 32 GB Mac, `usedGiB` in use split into app/wired, optional swap and pressure.
private func input(
    usedGiB: Double,
    wiredGiB: Double = 4,
    pressure: PressureLevel = .normal,
    swapGiB: Double = 0,
    swapGrowing: Bool = false,
    gpuLimitMB: Int? = 0,
    llms: [LLMEntry] = [],
    apps: [AppGroup] = []
) -> LLMAdvisor.Input {
    let page = 16_384
    func pages(_ gib: Double) -> Int { Int(gib * Double(GiB / page)) }
    let snapshot = MemorySnapshot(
        timestamp: now,
        totalBytes: 32 * GiB,
        pageSize: page,
        pages: VMPageCounts(free: 0, active: 0, inactive: 0, speculative: 0,
                            wired: pages(wiredGiB), compressed: 0,
                            internalPages: pages(usedGiB - wiredGiB), external: 0, purgeable: 0),
        swapUsedBytes: Int(swapGiB * Double(GiB)),
        swapTotalBytes: swapGiB > 0 ? 4 * GiB : 0,
        pressure: pressure,
        gpuWiredLimitMB: gpuLimitMB
    )
    let llmUsage = LLMUsage(totalBytes: llms.reduce(0) { $0 + $1.bytes }, gpuBytes: llms.reduce(0) { $0 + $1.gpuBytes })
    let breakdown = HeadroomCalculator.breakdown(snapshot: snapshot, llm: llmUsage, safetyBuffer: 2 * GiB)
    return LLMAdvisor.Input(snapshot: snapshot, breakdown: breakdown, swapGrowing: swapGrowing, llms: llms, topApps: apps)
}

private func ollama(_ name: String, gb: Double, gpuGB: Double? = nil, expiresIn: TimeInterval = 300) -> LLMEntry {
    LLMEntry(id: "ollama:\(name)", name: name, bytes: Int(gb * Double(GiB)),
             gpuBytes: Int((gpuGB ?? gb) * Double(GiB)), memoryKnown: true,
             source: .ollamaAPI, detail: nil, expiresAt: now.addingTimeInterval(expiresIn))
}

private let chrome = AppGroup(name: "Google Chrome", bundlePath: "/Applications/Google Chrome.app", bytes: 5 * GiB, processCount: 21)

@Suite("LLM advisor")
struct LLMAdvisorTests {
    @Test func noModelLoadedShowsCapacity() {
        // 32 − 10 used − 2 buffer = 20 GB headroom; GPU default cap ≈ 21.3 GB → room 20 GB.
        let tips = LLMAdvisor.advice(for: input(usedGiB: 10))
        #expect(tips.count == 1)
        #expect(tips[0].id == "capacity")
        #expect(tips[0].severity == .ok)
        #expect(tips[0].title == "Room for a model up to about 20 GB")
        #expect(tips[0].detail.contains("31B-parameter"))   // (20 − 1) / 0.6 = 31.6
    }

    @Test func capacityIsLimitedByGPUCap() {
        // 10 GB RAM headroom, but an 18 GB model already on the GPU: 21.3 − 18 ≈ 3 GB left.
        let tips = LLMAdvisor.advice(for: input(usedGiB: 20, wiredGiB: 18, llms: [ollama("qwen", gb: 18)]))
        let capacity = tips.first { $0.id == "capacity" }
        #expect(capacity?.title == "Your model fits, with room to spare")
        #expect(capacity?.detail.hasPrefix("About 3 GB more fits") == true)
    }

    @Test func overcommittedTellsYouToUnloadModelThenCloseBiggestApp() {
        let tips = LLMAdvisor.advice(for: input(usedGiB: 31, wiredGiB: 12, pressure: .critical,
                                                llms: [ollama("llama3.1:8b", gb: 9)], apps: [chrome]))
        #expect(tips.map(\.id) == ["unload:ollama:llama3.1:8b", "app:/Applications/Google Chrome.app", "smaller-model"])
        #expect(tips[0].severity == .urgent)
        #expect(tips[0].command == "ollama stop llama3.1:8b")
        #expect(tips[1].detail.contains("21 processes"))
        #expect(!tips.contains { $0.id == "capacity" })
    }

    @Test func lowHeadroomIsASuggestionNotUrgent() {
        // 32 − 27 − 2 = 3 GB headroom, normal pressure.
        let tips = LLMAdvisor.advice(for: input(usedGiB: 27, wiredGiB: 10, llms: [ollama("mistral", gb: 5)]))
        #expect(tips.first?.severity == .suggestion)
        #expect(tips.first?.id == "unload:ollama:mistral")
    }

    @Test func growingSwapIsUrgentEvenWithoutAModel() {
        let tips = LLMAdvisor.advice(for: input(usedGiB: 20, swapGiB: 2, swapGrowing: true, apps: [chrome]))
        #expect(tips.first?.severity == .urgent)
        #expect(tips.first?.id == "app:/Applications/Google Chrome.app")
        #expect(tips.first?.detail.contains("swapping") == true)
        #expect(!tips.contains { $0.id == "old-swap" })
    }

    @Test func partialGPUOffloadSuggestsRaisingTheLimit() {
        let tips = LLMAdvisor.advice(for: input(usedGiB: 26, wiredGiB: 20, llms: [ollama("llama3:70b", gb: 24, gpuGB: 18)]))
        let offload = tips.first { $0.id == "gpu-offload:ollama:llama3:70b" }
        #expect(offload != nil)
        #expect(offload?.detail.contains("75%") == true)
        // 32 GB − 8 GB reserved = 24 GB = 24576 MB.
        #expect(offload?.command == "sudo sysctl iogpu.wired_limit_mb=24576")
    }

    @Test func noLimitCommandWhenAlreadyCustomised() {
        let tips = LLMAdvisor.advice(for: input(usedGiB: 26, wiredGiB: 20, gpuLimitMB: 28_000,
                                                llms: [ollama("big", gb: 24, gpuGB: 18)]))
        let offload = tips.first { $0.id.hasPrefix("gpu-offload") }
        #expect(offload != nil)
        #expect(offload?.command == nil)
    }

    @Test func keepAliveForeverIsFlagged() {
        let tips = LLMAdvisor.advice(for: input(usedGiB: 12, llms: [ollama("phi3", gb: 3, expiresIn: 300 * 365 * 24 * 3600)]))
        let pinned = tips.first { $0.id == "keep-alive:ollama:phi3" }
        #expect(pinned?.severity == .info)
        #expect(pinned?.command == "launchctl setenv OLLAMA_KEEP_ALIVE 5m")
    }

    @Test func multipleModelsWhenRoomIsLimited() {
        let tips = LLMAdvisor.advice(for: input(usedGiB: 24, wiredGiB: 12,
                                                llms: [ollama("a", gb: 5), ollama("b", gb: 4)]))
        #expect(tips.contains { $0.id == "multiple-models" && $0.command == "launchctl setenv OLLAMA_MAX_LOADED_MODELS 1" })
    }

    @Test func oldSwapIsInfoOnly() {
        let tips = LLMAdvisor.advice(for: input(usedGiB: 10, swapGiB: 1.5))
        #expect(tips.contains { $0.id == "old-swap" && $0.severity == .info })
    }

    @Test func neverMoreThanThreeTipsAndMostSevereFirst() {
        let tips = LLMAdvisor.advice(for: input(usedGiB: 31, wiredGiB: 20, pressure: .critical, swapGiB: 1,
                                                llms: [ollama("a", gb: 8, gpuGB: 4, expiresIn: 1e10), ollama("b", gb: 6)],
                                                apps: [chrome]))
        #expect(tips.count == LLMAdvisor.maxTips)
        #expect(tips.map(\.severity) == tips.map(\.severity).sorted())
        #expect(tips[0].severity == .urgent)
    }

    @Test func lmStudioAndProcessUnloadCommands() {
        var lms = ollama("qwen", gb: 6); lms.source = .lmStudioAPI
        var proc = ollama("llama-server", gb: 6); proc.source = .process
        #expect(LLMAdvisor.unloadCommand(for: lms) == "lms unload --all")
        #expect(LLMAdvisor.unloadCommand(for: proc) == nil)
    }

    @Test func defaultGPUCapDependsOnRAM() {
        var s = input(usedGiB: 10).snapshot
        #expect(LLMAdvisor.gpuWiredLimit(s) == Int(Double(32 * GiB) * (2.0 / 3.0)))
        s.totalBytes = 64 * GiB
        #expect(LLMAdvisor.gpuWiredLimit(s) == 48 * GiB)
        s.gpuWiredLimitMB = 40_000
        #expect(LLMAdvisor.gpuWiredLimit(s) == 40_000 * ByteFormat.mebibyte)
    }
}
