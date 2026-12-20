import Darwin
import Foundation

/// Gathers a full diagnostic report: two process scans `sampleSeconds` apart (for CPU %), memory
/// before and after (for swap growth), system readings, LLM APIs, AI apps and advice.
/// Used by the `ramraider-mcp` command-line server; read-only.
final class DiagnosticsCollector: Sendable {
    struct Settings: Sendable {
        var safetyBufferBytes: Int
        var llmPatterns: [String]

        /// Reads the menu bar app's preferences so both agree on the safety buffer and LLM names.
        static func fromRamRaiderApp() -> Settings {
            // Inside RamRaider.app the main bundle *is* the app, so its standard defaults are
            // the app's preferences; run standalone, read the app's domain by name.
            let appID = "app.ramraider.RamRaider"
            let defaults = Bundle.main.bundleIdentifier == appID ? UserDefaults.standard : UserDefaults(suiteName: appID)
            let bufferGB = defaults?.object(forKey: "safetyBufferGB") as? Double ?? 2.0
            let patterns = defaults?.stringArray(forKey: "llmPatterns") ?? LLMNameMatcher.defaultPatterns
            return Settings(safetyBufferBytes: .bytes(gigabytes: bufferGB), llmPatterns: patterns)
        }
    }

    private let sampler = MemorySampler()
    private let scanner = ProcessScanner()
    private let apiClient = LLMAPIClient()
    let settings: Settings

    init(settings: Settings = .fromRamRaiderApp()) {
        self.settings = settings
    }

    func collect(sampleSeconds: Double = 2, topLimit: Int = 8) async -> DiagnosticReport {
        let seconds = min(max(sampleSeconds, 0.5), 10)
        let ownPID = getpid()

        let memoryBefore = sampler.sample()
        let ticksBefore = SystemProbe.cpuTicks()
        let scanBefore = scanner.scan(excluding: ownPID)
        let startNanos = DispatchTime.now().uptimeNanoseconds

        async let ollama = apiClient.fetchOllama()
        async let lmStudio = apiClient.fetchLMStudio()
        try? await Task.sleep(for: .seconds(seconds))

        let scanAfter = scanner.scan(excluding: ownPID)
        let elapsed = DispatchTime.now().uptimeNanoseconds - startNanos
        let ticksAfter = SystemProbe.cpuTicks()
        let memoryAfter = sampler.sample() ?? memoryBefore
        let ollamaModels = await ollama
        let lmStudioModels = await lmStudio

        let cpu = ProcessUsage.cpuPercent(before: scanBefore, after: scanAfter, elapsedNanos: elapsed)
        let matcher = LLMNameMatcher(patterns: settings.llmPatterns)
        let detection = LLMDetector.detect(scan: scanAfter, matcher: matcher, ollama: ollamaModels, lmStudio: lmStudioModels)
        let groups = ProcessUsage.groups(scanAfter.samples, cpu: cpu)
        let aiApps = ProcessUsage.aiApps(scanAfter.samples, cpu: cpu)
        let cpuUsage = (ticksBefore.flatMap { start in ticksAfter.map { SystemProbe.usage(from: start, to: $0) } })
            ?? SystemProbe.CPUUsage(user: 0, system: 0, idle: 100)
        let load = SystemProbe.loadAverage()
        let disk = SystemProbe.diskSpace()
        let thermal = SystemProbe.thermalState()
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let uptime = ProcessInfo.processInfo.systemUptime
        let cores = ProcessInfo.processInfo.activeProcessorCount

        guard let snapshot = memoryAfter else {
            return emptyReport(seconds: seconds, note: "Couldn't read memory statistics (host_statistics64 failed).")
        }
        let swapDelta = snapshot.swapUsedBytes - (memoryBefore?.swapUsedBytes ?? snapshot.swapUsedBytes)
        let breakdown = HeadroomCalculator.breakdown(snapshot: snapshot, llm: detection.llmUsage, safetyBuffer: settings.safetyBufferBytes)
        let swapGrowing = swapDelta > 16 * ByteFormat.mebibyte
        let status = HeadroomCalculator.status(pressure: snapshot.pressure, headroom: breakdown.headroom, swapGrowing: swapGrowing)
        let advice = LLMAdvisor.advice(for: .init(snapshot: snapshot, breakdown: breakdown, swapGrowing: swapGrowing,
                                                 llms: detection.llmEntries, topApps: detection.topApps))
        let topCPU = ProcessUsage.topByCPU(groups, limit: topLimit)

        let findings = SlowdownAnalyzer.findings(for: .init(
            pressure: snapshot.pressure,
            headroomBytes: breakdown.headroom,
            swapUsedBytes: snapshot.swapUsedBytes,
            swapDeltaBytes: swapDelta,
            cpuBusyPercent: cpuUsage.busy,
            cores: cores,
            loadAverage1: load.first ?? 0,
            topCPU: topCPU,
            thermalState: thermal,
            lowPowerMode: lowPower,
            diskFreeBytes: disk?.free,
            diskTotalBytes: disk?.total,
            uptimeSeconds: uptime,
            aiApps: aiApps,
            advice: advice
        ))

        var notes = [
            "CPU percentages are of one core (Activity Monitor style): 200 means two cores busy.",
            "Memory figures use binary GB, like Activity Monitor.",
        ]
        if scanAfter.unreadableCount > 0 {
            notes.append("\(scanAfter.unreadableCount) processes owned by root or other users can't be read without admin rights (e.g. WindowServer, kernel_task); their memory still counts in the system totals.")
        }
        if aiApps.isEmpty {
            notes.append("No Claude, ChatGPT, Codex, Cursor or similar AI app process was found running.")
        }

        return DiagnosticReport(
            generatedAt: snapshot.timestamp,
            sampleSeconds: GB.round1(Double(elapsed) / 1e9),
            summary: SlowdownAnalyzer.summary(of: findings),
            findings: findings,
            memory: memorySection(snapshot: snapshot, breakdown: breakdown, status: status, swapDelta: swapDelta),
            cpu: CPUSection(cores: cores, loadAverage: load, userPercent: cpuUsage.user,
                            systemPercent: cpuUsage.system, idlePercent: cpuUsage.idle, busyPercent: GB.round1(cpuUsage.busy)),
            system: SystemSection(
                macosVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                model: SystemProbe.string("hw.model") ?? "unknown",
                chip: SystemProbe.string("machdep.cpu.brand_string") ?? "unknown",
                uptimeHours: GB.round1(uptime / 3600),
                thermalState: thermal,
                lowPowerMode: lowPower,
                diskFreeGb: GB.of(disk?.free ?? 0),
                diskTotalGb: GB.of(disk?.total ?? 0),
                unreadableProcesses: scanAfter.unreadableCount
            ),
            aiApps: aiApps,
            localLlms: detection.llmEntries.map { llmInfo($0, now: snapshot.timestamp) },
            topByMemory: ProcessUsage.topByMemory(groups, limit: topLimit),
            topByCpu: topCPU,
            advice: advice.map { AdviceInfo(severity: "\($0.severity)", title: $0.title, detail: $0.detail, command: $0.command) },
            notes: notes
        )
    }

    private func memorySection(snapshot: MemorySnapshot, breakdown: MemoryBreakdown,
                               status: HeadroomStatus, swapDelta: Int) -> MemorySection {
        let gpu: String = switch snapshot.gpuWiredLimitMB {
        case nil: "not available"
        case 0?: "macOS default (about \(Int(GB.of(LLMAdvisor.gpuWiredLimit(snapshot)).rounded())) GB)"
        case let mb?: "\(GB.of(mb * ByteFormat.mebibyte)) GB (iogpu.wired_limit_mb=\(mb))"
        }
        return MemorySection(
            totalGb: GB.of(snapshot.totalBytes),
            usedGb: GB.of(snapshot.usedBytes),
            appGb: GB.of(snapshot.appBytes),
            wiredGb: GB.of(snapshot.wiredBytes),
            compressedGb: GB.of(snapshot.compressedBytes),
            cachedGb: GB.of(snapshot.cachedBytes),
            freeAndCachedGb: GB.of(breakdown.freeAndCached),
            headroomGb: GB.of(breakdown.headroom),
            safetyBufferGb: GB.of(breakdown.safetyBuffer),
            llmGb: GB.of(breakdown.llm),
            pressure: snapshot.pressure.label.lowercased(),
            status: "\(status)",
            swapUsedGb: GB.of(snapshot.swapUsedBytes),
            swapTotalGb: GB.of(snapshot.swapTotalBytes),
            swapChangeMbDuringSample: GB.round1(Double(swapDelta) / Double(ByteFormat.mebibyte)),
            gpuWiredLimit: gpu
        )
    }

    private func llmInfo(_ entry: LLMEntry, now: Date) -> LLMInfo {
        var unloads: Int?
        if let expires = entry.expiresAt {
            let remaining = expires.timeIntervalSince(now)
            unloads = remaining > 365 * 24 * 3600 ? nil : max(0, Int(remaining))
        }
        return LLMInfo(name: entry.name, memoryGb: GB.of(entry.bytes), gpuGb: GB.of(entry.gpuBytes),
                       memoryKnown: entry.memoryKnown, source: entry.sourceLabel, detail: entry.detail,
                       unloadsInSeconds: unloads)
    }

    private func emptyReport(seconds: Double, note: String) -> DiagnosticReport {
        DiagnosticReport(
            generatedAt: .now, sampleSeconds: seconds, summary: note, findings: [],
            memory: MemorySection(totalGb: 0, usedGb: 0, appGb: 0, wiredGb: 0, compressedGb: 0, cachedGb: 0,
                                  freeAndCachedGb: 0, headroomGb: 0, safetyBufferGb: 0, llmGb: 0, pressure: "unknown",
                                  status: "unknown", swapUsedGb: 0, swapTotalGb: 0, swapChangeMbDuringSample: 0, gpuWiredLimit: "unknown"),
            cpu: CPUSection(cores: 0, loadAverage: [], userPercent: 0, systemPercent: 0, idlePercent: 0, busyPercent: 0),
            system: SystemSection(macosVersion: "", model: "", chip: "", uptimeHours: 0, thermalState: "unknown",
                                  lowPowerMode: false, diskFreeGb: 0, diskTotalGb: 0, unreadableProcesses: 0),
            aiApps: [], localLlms: [], topByMemory: [], topByCpu: [], advice: [], notes: [note]
        )
    }
}
