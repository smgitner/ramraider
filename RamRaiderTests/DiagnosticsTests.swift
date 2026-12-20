import Foundation
import Testing
@testable import RamRaider

private let GiB = ByteFormat.gibibyte
private let MiB = ByteFormat.mebibyte

private func proc(_ pid: Int32, _ name: String, path: String? = nil, parent: Int32 = 1,
                  mb: Int = 100, cpuMs: UInt64 = 0) -> ProcessSample {
    let path = path ?? "/usr/local/bin/\(name)"
    let bundle = ProcessScanner.outermostAppBundle(in: path)
    return ProcessSample(pid: pid, name: name, path: path, groupName: bundle?.name ?? name,
                         bundlePath: bundle?.path, footprint: mb * MiB, arguments: [],
                         cpuTimeNanos: cpuMs * 1_000_000, parentPID: parent)
}

private let claudeApp = "/Applications/Claude.app/Contents/MacOS/Claude"
private let claudeHelper = "/Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper"
private let claudeCodeBundled = "/Users/test/Library/Application Support/Claude/claude-code/claude.app/Contents/MacOS/claude"
private let chatGPTApp = "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"

@Suite("Process usage")
struct ProcessUsageTests {
    @Test func cpuPercentFromTwoScans() {
        let before = ScanResult(samples: [proc(10, "a", cpuMs: 1_000), proc(11, "b", cpuMs: 500)], unreadableCount: 0)
        let after = ScanResult(samples: [proc(10, "a", cpuMs: 3_000), proc(11, "b", cpuMs: 500), proc(12, "new", cpuMs: 900)],
                               unreadableCount: 0)
        let cpu = ProcessUsage.cpuPercent(before: before, after: after, elapsedNanos: 2_000_000_000)
        #expect(cpu[10] == 100)          // 2 s of CPU in 2 s = one full core
        #expect(cpu[11] == 0)
        #expect(cpu[12] == nil)          // started during the sample: no baseline
    }

    @Test func groupsSumMemoryAndCPU() {
        let samples = [proc(1, "Claude", path: claudeApp, mb: 512), proc(2, "Claude Helper", path: claudeHelper, mb: 512)]
        let groups = ProcessUsage.groups(samples, cpu: [1: 10, 2: 25.5])
        #expect(groups.count == 1)
        #expect(groups[0].name == "Claude")
        #expect(groups[0].memoryGb == 1)
        #expect(groups[0].cpuPercent == 35.5)
        #expect(groups[0].processes == 2)
    }

    @Test func topByCPUSkipsIdleApps() {
        let groups = [ProcessGroupUsage(name: "idle", memoryGb: 9, cpuPercent: 0, processes: 1),
                      ProcessGroupUsage(name: "busy", memoryGb: 1, cpuPercent: 120, processes: 3)]
        #expect(ProcessUsage.topByCPU(groups, limit: 5).map(\.name) == ["busy"])
        #expect(ProcessUsage.topByMemory(groups, limit: 1).map(\.name) == ["idle"])
    }

    @Test func displayNamesKeepAppAndToolsApart() {
        #expect(ProcessUsage.displayName(of: proc(1, "Claude", path: claudeApp)) == "Claude")
        #expect(ProcessUsage.displayName(of: proc(2, "claude", path: claudeCodeBundled)) == "claude (background)")
        #expect(ProcessUsage.displayName(of: proc(3, "claude")) == "claude (CLI)")
    }

    @Test func aiAppIncludesMCPServerChildren() {
        let samples = [
            proc(100, "Claude", path: claudeApp, mb: 800),
            proc(101, "Claude Helper", path: claudeHelper, parent: 100, mb: 200),
            proc(200, "node", parent: 100, mb: 300),           // MCP server
            proc(201, "node", parent: 100, mb: 300),           // MCP server
            proc(202, "uv", parent: 100, mb: 50),
            proc(203, "python3", parent: 202, mb: 150),        // grandchild
            proc(300, "Safari", path: "/Applications/Safari.app/Contents/MacOS/Safari", mb: 900),
        ]
        let apps = ProcessUsage.aiApps(samples, cpu: [200: 40, 201: 20])
        #expect(apps.count == 1)
        let claude = apps[0]
        #expect(claude.name == "Claude")
        #expect(claude.processes == 2)
        #expect(claude.memoryGb == 0.98)
        #expect(claude.childProcesses.count == 4)
        #expect(claude.childProcesses.cpuPercent == 60)
        #expect(claude.childProcesses.largest.first == "node ×2")
    }

    @Test func nestedAIAppIsNotCountedTwice() {
        // The Claude app launches Claude Code, which launches its own MCP servers.
        let samples = [
            proc(100, "Claude", path: claudeApp, mb: 800),
            proc(110, "claude", path: claudeCodeBundled, parent: 100, mb: 140),
            proc(111, "node", parent: 110, mb: 300),
            proc(120, "node", parent: 100, mb: 200),
            proc(130, "claude", parent: 1, mb: 120),           // a terminal `claude` CLI
            proc(131, "node", parent: 130, mb: 100),
        ]
        let apps = ProcessUsage.aiApps(samples, cpu: [:])
        let app = apps.first { $0.name == "Claude" }
        let bundled = apps.first { $0.name == "claude (background)" }
        let cli = apps.first { $0.name == "claude (CLI)" }
        #expect(app?.childProcesses.count == 1)                  // only pid 120
        #expect(bundled?.childProcesses.count == 1)              // only pid 111
        #expect(bundled?.memoryGb == GB.of(140 * MiB))
        #expect(cli?.childProcesses.count == 1)                  // only pid 131
    }

    @Test func multipleAIAppsAndEmptyOnesFiltered() {
        let samples = [
            proc(1, "ChatGPT", path: chatGPTApp, mb: 2_000),
            proc(2, "Claude", path: claudeApp, mb: 500),
            proc(3, "ChatGPT for Chrome", path: "/Applications/ChatGPT for Chrome.app/Contents/MacOS/x", mb: 0),
            proc(4, "Finder", path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"),
        ]
        let apps = ProcessUsage.aiApps(samples, cpu: [:])
        #expect(apps.map(\.name) == ["ChatGPT", "Claude"])
    }

    @Test func noAIAppsMeansEmpty() {
        #expect(ProcessUsage.aiApps([proc(1, "Safari", path: "/Applications/Safari.app/Contents/MacOS/Safari")], cpu: [:]).isEmpty)
    }
}

@Suite("System probe math")
struct SystemProbeTests {
    @Test func cpuUsageFromTicks() {
        let start = SystemProbe.CPUTicks(user: 100, system: 50, idle: 850, nice: 0)
        let end = SystemProbe.CPUTicks(user: 400, system: 150, idle: 1_450, nice: 0)
        let usage = SystemProbe.usage(from: start, to: end)   // +300 user, +100 sys, +600 idle
        #expect(usage.user == 30)
        #expect(usage.system == 10)
        #expect(usage.idle == 60)
        #expect(usage.busy == 40)
    }

    @Test func zeroElapsedTicksIsIdle() {
        let ticks = SystemProbe.CPUTicks(user: 1, system: 1, idle: 1, nice: 0)
        #expect(SystemProbe.usage(from: ticks, to: ticks).busy == 0)
    }
}

@Suite("Slowdown analyzer")
struct SlowdownAnalyzerTests {
    private func input(
        pressure: PressureLevel = .normal, headroomGB: Double = 12, swapGB: Double = 0, swapDeltaMB: Int = 0,
        busy: Double = 20, load: Double = 2, topCPU: [ProcessGroupUsage] = [], thermal: String = "nominal",
        lowPower: Bool = false, diskFreeGB: Double = 200, diskTotalGB: Int = 1_000, uptimeDays: Double = 1,
        aiApps: [AIAppUsage] = [], advice: [AdviceTip] = []
    ) -> SlowdownAnalyzer.Input {
        .init(pressure: pressure, headroomBytes: Int(headroomGB * Double(GiB)), swapUsedBytes: Int(swapGB * Double(GiB)),
              swapDeltaBytes: swapDeltaMB * MiB, cpuBusyPercent: busy, cores: 10, loadAverage1: load, topCPU: topCPU,
              thermalState: thermal, lowPowerMode: lowPower, diskFreeBytes: Int(diskFreeGB * Double(GiB)),
              diskTotalBytes: diskTotalGB * GiB, uptimeSeconds: uptimeDays * 86_400, aiApps: aiApps, advice: advice)
    }

    private func app(_ name: String, gb: Double = 1, cpu: Double = 5, children: Int = 0,
                     childGB: Double = 0, childCPU: Double = 0) -> AIAppUsage {
        AIAppUsage(name: name, memoryGb: gb, cpuPercent: cpu, processes: 3,
                   childProcesses: .init(count: children, memoryGb: childGB, cpuPercent: childCPU,
                                         largest: ["node ×\(children)"]))
    }

    @Test func healthyMacSaysLookElsewhere() {
        let findings = SlowdownAnalyzer.findings(for: input())
        #expect(findings.count == 1)
        #expect(findings[0].severity == .ok)
        #expect(findings[0].detail.contains("network or the service itself"))
        #expect(SlowdownAnalyzer.summary(of: findings) == "No local bottleneck found")
    }

    @Test func swappingAndCriticalPressure() {
        let findings = SlowdownAnalyzer.findings(for: input(pressure: .critical, headroomGB: -1, swapDeltaMB: 200))
        #expect(Array(findings.map(\.title).prefix(2)) == ["Swapping to disk right now", "Memory is overcommitted"])
        #expect(findings.allSatisfy { $0.severity != .ok })
    }

    @Test func lowHeadroomIsWarning() {
        let findings = SlowdownAnalyzer.findings(for: input(headroomGB: 2.5))
        #expect(findings.first?.title == "Memory is getting tight")
        #expect(findings.first?.severity == .warning)
    }

    @Test func oldSwapIsInfo() {
        let findings = SlowdownAnalyzer.findings(for: input(swapGB: 6))
        #expect(findings.contains { $0.severity == .info && $0.title.hasSuffix("is in swap") })
    }

    @Test func cpuSaturationAndHogs() {
        let hog = ProcessGroupUsage(name: "cloudd", memoryGb: 0.2, cpuPercent: 180, processes: 1)
        let findings = SlowdownAnalyzer.findings(for: input(busy: 95, topCPU: [hog]))
        #expect(findings.first?.title == "CPU is maxed out")
        #expect(findings.contains { $0.title == "cloudd is using 180% CPU" })
    }

    @Test func highLoadAverageWithoutBusyCPU() {
        let findings = SlowdownAnalyzer.findings(for: input(busy: 40, load: 20))
        #expect(findings.contains { $0.title == "CPU is under heavy load" })
    }

    @Test func thermalPowerAndDisk() {
        let findings = SlowdownAnalyzer.findings(for: input(thermal: "serious", lowPower: true, diskFreeGB: 3))
        let titles = Set(findings.map(\.title))
        #expect(titles.contains("The Mac is hot and throttling"))
        #expect(titles.contains("Low Power Mode is on"))
        #expect(titles.contains("Disk is almost full"))
        #expect(findings.first?.severity == .critical)
    }

    @Test func lowDiskIsWarning() {
        let findings = SlowdownAnalyzer.findings(for: input(diskFreeGB: 15, diskTotalGB: 250))   // 6% free
        #expect(findings.first?.title == "Disk space is low")
    }

    @Test func heavyAIAppAndItsMCPServers() {
        let findings = SlowdownAnalyzer.findings(for: input(aiApps: [
            app("ChatGPT", gb: 3.4, cpu: 70, children: 98, childGB: 3.45, childCPU: 12),
            app("Claude", gb: 1, cpu: 5, children: 4, childGB: 0.4, childCPU: 2),
        ]))
        let titles = findings.map(\.title)
        #expect(titles.contains("ChatGPT is using 3.4 GB"))
        #expect(titles.contains("ChatGPT is busy (70% CPU)"))
        #expect(titles.contains("ChatGPT's helper processes are heavy"))
        #expect(!titles.contains { $0.hasPrefix("Claude") })
        #expect(findings.first { $0.title.contains("helper") }?.detail.contains("98 processes") == true)
    }

    @Test func localLLMAdviceBecomesFindings() {
        let tip = AdviceTip(id: "gpu-offload:ollama:big", severity: .suggestion, title: "big doesn't fully fit on the GPU",
                            detail: "Only 60% on GPU.", command: "sudo sysctl iogpu.wired_limit_mb=24576")
        let unrelated = AdviceTip(id: "capacity", severity: .ok, title: "Room", detail: "", command: nil)
        let findings = SlowdownAnalyzer.findings(for: input(advice: [tip, unrelated]))
        let llm = findings.first { $0.area == .localLlm }
        #expect(llm?.severity == .warning)
        #expect(llm?.suggestion == "Run: sudo sysctl iogpu.wired_limit_mb=24576")
        #expect(!findings.contains { $0.title == "Room" })
    }

    @Test func longUptimeIsInfo() {
        let findings = SlowdownAnalyzer.findings(for: input(uptimeDays: 20))
        #expect(findings.contains { $0.title == "Not restarted in 20 days" && $0.severity == .info })
        #expect(findings.contains { $0.severity == .ok })   // info alone still means "no bottleneck"
    }

    @Test func summaryCountsAndOrders() {
        let findings = SlowdownAnalyzer.findings(for: input(pressure: .critical, lowPower: true))
        #expect(SlowdownAnalyzer.summary(of: findings) == "1 critical, 1 warning: Memory is overcommitted; Low Power Mode is on")
    }
}

@Suite struct SystemActionsTests {
    @Test func purgeSuccess() {
        #expect(SystemActions.interpret(status: 0, stderr: "") == .success)
    }

    @Test func purgeCancelledAtPasswordDialog() {
        #expect(SystemActions.interpret(status: 1, stderr: "0:68: execution error: User canceled. (-128)") == .cancelled)
    }

    @Test func purgeFailureKeepsMessage() {
        #expect(SystemActions.interpret(status: 1, stderr: "boom") == .failed("boom"))
        #expect(SystemActions.interpret(status: 2, stderr: "") == .failed("exit status 2"))
    }
}
