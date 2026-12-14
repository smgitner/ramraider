import Foundation

/// Memory attributed to local LLMs. `gpuBytes` is the part a runtime reports as GPU-resident
/// (Ollama's `size_vram`); on Apple Silicon that memory is wired while the model is loaded.
struct LLMUsage: Sendable, Equatable {
    var totalBytes: Int
    var gpuBytes: Int

    static let none = LLMUsage(totalBytes: 0, gpuBytes: 0)
}

/// The five segments of the popover bar. They always add up to `segmentTotal`
/// (equal to physical RAM unless the kernel reports more in use than exists).
struct MemoryBreakdown: Sendable, Equatable {
    var total: Int
    var used: Int
    var llm: Int
    var apps: Int
    var system: Int
    var compressed: Int
    var freeAndCached: Int
    /// total − used − safety buffer. Negative means past the comfortable line.
    var headroom: Int
    var safetyBuffer: Int

    var segmentTotal: Int { llm + apps + system + compressed + freeAndCached }
    var displayedHeadroom: Int { max(0, headroom) }
}

enum HeadroomStatus: Sendable, Equatable {
    case good
    case caution
    case critical
}

enum HeadroomCalculator {
    /// Above this much headroom (with normal pressure) the dot is green.
    static let comfortableHeadroom = 4 * ByteFormat.gibibyte

    static func breakdown(snapshot: MemorySnapshot, llm: LLMUsage, safetyBuffer: Int) -> MemoryBreakdown {
        let app = snapshot.appBytes
        let wired = snapshot.wiredBytes
        let compressed = snapshot.compressedBytes
        let used = app + wired + compressed

        // LLM memory has to live somewhere in app or wired memory; it can't exceed both together.
        let llmTotal = min(max(0, llm.totalBytes), app + wired)
        let gpuPortion = min(max(0, llm.gpuBytes), llmTotal)
        let cpuPortion = llmTotal - gpuPortion

        var appLeft = app
        var wiredLeft = wired
        // GPU-resident weights are wired by the GPU driver: take them from wired first.
        let gpuFromWired = min(gpuPortion, wiredLeft)
        wiredLeft -= gpuFromWired
        let gpuFromApp = min(gpuPortion - gpuFromWired, appLeft)
        appLeft -= gpuFromApp
        // CPU-side memory (KV cache, runtime heap, process footprint) comes from app memory first.
        let cpuFromApp = min(cpuPortion, appLeft)
        appLeft -= cpuFromApp
        let cpuFromWired = min(cpuPortion - cpuFromApp, wiredLeft)
        wiredLeft -= cpuFromWired

        let attributedLLM = gpuFromWired + gpuFromApp + cpuFromApp + cpuFromWired

        return MemoryBreakdown(
            total: snapshot.totalBytes,
            used: used,
            llm: attributedLLM,
            apps: appLeft,
            system: wiredLeft,
            compressed: compressed,
            freeAndCached: max(0, snapshot.totalBytes - used),
            headroom: snapshot.totalBytes - used - max(0, safetyBuffer),
            safetyBuffer: max(0, safetyBuffer)
        )
    }

    static func status(pressure: PressureLevel, headroom: Int, swapGrowing: Bool) -> HeadroomStatus {
        if pressure == .critical || swapGrowing { return .critical }
        if pressure == .warning || headroom < comfortableHeadroom { return .caution }
        return .good
    }

    /// Swap counts as "growing" when it rose more than `threshold` within the last `window`.
    /// Swap that is merely sitting there from earlier pressure does not count.
    static func isSwapGrowing(
        history: [(date: Date, swapUsed: Int)],
        now: Date,
        window: TimeInterval = 30,
        threshold: Int = 64 * ByteFormat.mebibyte
    ) -> Bool {
        let recent = history.filter { now.timeIntervalSince($0.date) <= window }
        guard let latest = recent.max(by: { $0.date < $1.date }),
              let lowest = recent.map(\.swapUsed).min() else { return false }
        return latest.swapUsed - lowest > threshold
    }
}
