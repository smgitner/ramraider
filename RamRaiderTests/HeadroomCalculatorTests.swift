import Foundation
import Testing
@testable import RamRaider

private let GiB = ByteFormat.gibibyte
private let page = 16_384
private let pagesPerGiB = GiB / page

/// Builds a fake snapshot from GiB amounts so tests read like the spec.
private func snapshot(
    total: Int = 32,
    internalGiB: Double,
    purgeableGiB: Double = 0,
    wiredGiB: Double,
    compressedGiB: Double = 0,
    externalGiB: Double = 0,
    pressure: PressureLevel = .normal
) -> MemorySnapshot {
    func pages(_ gib: Double) -> Int { Int(gib * Double(pagesPerGiB)) }
    return MemorySnapshot(
        timestamp: Date(timeIntervalSince1970: 0),
        totalBytes: total * GiB,
        pageSize: page,
        pages: VMPageCounts(
            free: 0, active: 0, inactive: 0, speculative: 0,
            wired: pages(wiredGiB),
            compressed: pages(compressedGiB),
            internalPages: pages(internalGiB),
            external: pages(externalGiB),
            purgeable: pages(purgeableGiB)
        ),
        swapUsedBytes: 0,
        swapTotalBytes: 0,
        pressure: pressure,
        gpuWiredLimitMB: 0
    )
}

@Suite("Snapshot math")
struct SnapshotMathTests {
    @Test func appMemoryExcludesPurgeable() {
        let s = snapshot(internalGiB: 10, purgeableGiB: 1, wiredGiB: 3, compressedGiB: 2, externalGiB: 4)
        #expect(s.appBytes == 9 * GiB)
        #expect(s.usedBytes == (9 + 3 + 2) * GiB)
        #expect(s.cachedBytes == 5 * GiB)
    }

    @Test func appMemoryNeverNegative() {
        let s = snapshot(internalGiB: 1, purgeableGiB: 2, wiredGiB: 1)
        #expect(s.appBytes == 0)
    }
}

@Suite("Headroom breakdown")
struct HeadroomBreakdownTests {
    @Test func headroomIsTotalMinusUsedMinusBuffer() {
        let s = snapshot(internalGiB: 12, wiredGiB: 4, compressedGiB: 2)
        let b = HeadroomCalculator.breakdown(snapshot: s, llm: .none, safetyBuffer: 2 * GiB)
        #expect(b.used == 18 * GiB)
        #expect(b.headroom == (32 - 18 - 2) * GiB)
        #expect(b.freeAndCached == 14 * GiB)
    }

    @Test func headroomCanGoNegativeButDisplaysZero() {
        let s = snapshot(internalGiB: 25, wiredGiB: 6)
        let b = HeadroomCalculator.breakdown(snapshot: s, llm: .none, safetyBuffer: 2 * GiB)
        #expect(b.headroom == -1 * GiB)
        #expect(b.displayedHeadroom == 0)
    }

    @Test func segmentsAlwaysSumToTotal() {
        let s = snapshot(internalGiB: 12, wiredGiB: 8, compressedGiB: 3)
        for llm in [LLMUsage.none,
                    LLMUsage(totalBytes: 5 * GiB, gpuBytes: 5 * GiB),
                    LLMUsage(totalBytes: 6 * GiB, gpuBytes: 0),
                    LLMUsage(totalBytes: 50 * GiB, gpuBytes: 30 * GiB)] {
            let b = HeadroomCalculator.breakdown(snapshot: s, llm: llm, safetyBuffer: 2 * GiB)
            #expect(b.segmentTotal == 32 * GiB, "llm=\(llm)")
        }
    }

    @Test func gpuMemoryComesFromWiredFirst() {
        // Ollama: 5 GB model fully on GPU → it is wired, so "System" shrinks, "Apps" doesn't.
        let s = snapshot(internalGiB: 10, wiredGiB: 8)
        let b = HeadroomCalculator.breakdown(snapshot: s, llm: LLMUsage(totalBytes: 5 * GiB, gpuBytes: 5 * GiB), safetyBuffer: 0)
        #expect(b.llm == 5 * GiB)
        #expect(b.system == 3 * GiB)
        #expect(b.apps == 10 * GiB)
    }

    @Test func cpuMemoryComesFromAppsFirst() {
        // Process-estimated footprint (no GPU split) comes out of app memory.
        let s = snapshot(internalGiB: 10, wiredGiB: 8)
        let b = HeadroomCalculator.breakdown(snapshot: s, llm: LLMUsage(totalBytes: 4 * GiB, gpuBytes: 0), safetyBuffer: 0)
        #expect(b.llm == 4 * GiB)
        #expect(b.apps == 6 * GiB)
        #expect(b.system == 8 * GiB)
    }

    @Test func gpuOverflowSpillsIntoApps() {
        let s = snapshot(internalGiB: 10, wiredGiB: 3)
        let b = HeadroomCalculator.breakdown(snapshot: s, llm: LLMUsage(totalBytes: 5 * GiB, gpuBytes: 5 * GiB), safetyBuffer: 0)
        #expect(b.system == 0)
        #expect(b.apps == 8 * GiB)
        #expect(b.llm == 5 * GiB)
    }

    @Test func llmIsCappedAtAppPlusWired() {
        // An over-reported model size can't push other segments negative.
        let s = snapshot(internalGiB: 4, wiredGiB: 2, compressedGiB: 1)
        let b = HeadroomCalculator.breakdown(snapshot: s, llm: LLMUsage(totalBytes: 20 * GiB, gpuBytes: 20 * GiB), safetyBuffer: 0)
        #expect(b.llm == 6 * GiB)
        #expect(b.apps == 0)
        #expect(b.system == 0)
        #expect(b.compressed == 1 * GiB)
    }

    @Test func llmDoesNotChangeHeadroom() {
        // Headroom depends only on what macOS reports as used; LLM attribution just splits the bar.
        let s = snapshot(internalGiB: 12, wiredGiB: 6)
        let without = HeadroomCalculator.breakdown(snapshot: s, llm: .none, safetyBuffer: 2 * GiB)
        let with = HeadroomCalculator.breakdown(snapshot: s, llm: LLMUsage(totalBytes: 8 * GiB, gpuBytes: 6 * GiB), safetyBuffer: 2 * GiB)
        #expect(without.headroom == with.headroom)
    }
}

@Suite("Status colour")
struct StatusTests {
    @Test func greenWhenNormalAndRoomy() {
        #expect(HeadroomCalculator.status(pressure: .normal, headroom: 5 * GiB, swapGrowing: false) == .good)
    }

    @Test func yellowWhenUnderFourGB() {
        #expect(HeadroomCalculator.status(pressure: .normal, headroom: 3 * GiB, swapGrowing: false) == .caution)
    }

    @Test func yellowOnWarningPressure() {
        #expect(HeadroomCalculator.status(pressure: .warning, headroom: 10 * GiB, swapGrowing: false) == .caution)
    }

    @Test func redOnCriticalOrGrowingSwap() {
        #expect(HeadroomCalculator.status(pressure: .critical, headroom: 10 * GiB, swapGrowing: false) == .critical)
        #expect(HeadroomCalculator.status(pressure: .normal, headroom: 10 * GiB, swapGrowing: true) == .critical)
    }

    @Test func pressureLevelsFromSysctl() {
        #expect(PressureLevel(sysctlValue: 1) == .normal)
        #expect(PressureLevel(sysctlValue: 2) == .warning)
        #expect(PressureLevel(sysctlValue: 4) == .critical)
        #expect(PressureLevel(sysctlValue: 0) == .normal)
    }
}

@Suite("Swap growth")
struct SwapGrowthTests {
    let now = Date(timeIntervalSince1970: 1_000)

    @Test func steadySwapIsNotGrowing() {
        let history = (0..<10).map { (date: now.addingTimeInterval(Double(-$0 * 2)), swapUsed: 2 * GiB) }
        #expect(!HeadroomCalculator.isSwapGrowing(history: history, now: now))
    }

    @Test func risingSwapIsGrowing() {
        let history = [(date: now.addingTimeInterval(-20), swapUsed: 1 * GiB),
                       (date: now, swapUsed: 1 * GiB + 200 * ByteFormat.mebibyte)]
        #expect(HeadroomCalculator.isSwapGrowing(history: history, now: now))
    }

    @Test func oldGrowthOutsideWindowIsIgnored() {
        let history = [(date: now.addingTimeInterval(-50), swapUsed: 0),
                       (date: now.addingTimeInterval(-10), swapUsed: 1 * GiB),
                       (date: now, swapUsed: 1 * GiB)]
        #expect(!HeadroomCalculator.isSwapGrowing(history: history, now: now))
    }

    @Test func shrinkingSwapIsNotGrowing() {
        let history = [(date: now.addingTimeInterval(-10), swapUsed: 2 * GiB),
                       (date: now, swapUsed: 1 * GiB)]
        #expect(!HeadroomCalculator.isSwapGrowing(history: history, now: now))
    }
}

@Suite("Alert policy")
struct AlertPolicyTests {
    let start = Date(timeIntervalSince1970: 10_000)
    let threshold = 3 * GiB

    @Test func firesOnceWhenHeadroomDrops() {
        var policy = AlertPolicy()
        #expect(policy.evaluate(headroom: 5 * GiB, threshold: threshold, pressure: .normal, now: start) == nil)
        #expect(policy.evaluate(headroom: 2 * GiB, threshold: threshold, pressure: .normal, now: start.addingTimeInterval(2)) == .lowHeadroom(bytes: 2 * GiB))
        #expect(policy.evaluate(headroom: 1 * GiB, threshold: threshold, pressure: .normal, now: start.addingTimeInterval(4)) == nil)
    }

    @Test func debouncesFlappingToFiveMinutes() {
        var policy = AlertPolicy()
        #expect(policy.evaluate(headroom: 2 * GiB, threshold: threshold, pressure: .normal, now: start) != nil)
        _ = policy.evaluate(headroom: 5 * GiB, threshold: threshold, pressure: .normal, now: start.addingTimeInterval(10))
        // Dropped again 20 s later: held back by the debounce…
        #expect(policy.evaluate(headroom: 2 * GiB, threshold: threshold, pressure: .normal, now: start.addingTimeInterval(20)) == nil)
        // …and fires once the 5-minute window has passed, if still low.
        #expect(policy.evaluate(headroom: 2 * GiB, threshold: threshold, pressure: .normal, now: start.addingTimeInterval(301)) != nil)
    }

    @Test func escalatesToCriticalAfterDebounce() {
        var policy = AlertPolicy()
        #expect(policy.evaluate(headroom: 2 * GiB, threshold: threshold, pressure: .normal, now: start) == .lowHeadroom(bytes: 2 * GiB))
        #expect(policy.evaluate(headroom: 1 * GiB, threshold: threshold, pressure: .critical, now: start.addingTimeInterval(60)) == nil)
        #expect(policy.evaluate(headroom: 1 * GiB, threshold: threshold, pressure: .critical, now: start.addingTimeInterval(300)) == .criticalPressure)
        #expect(policy.evaluate(headroom: 1 * GiB, threshold: threshold, pressure: .critical, now: start.addingTimeInterval(900)) == nil)
    }
}
