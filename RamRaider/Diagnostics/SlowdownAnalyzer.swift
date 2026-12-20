import Foundation

/// Turns measured numbers into plain-language findings about why the Mac feels slow. Pure, so
/// every rule is unit-tested. Thresholds are deliberately conservative: a finding should point
/// at something the user can actually change.
enum SlowdownAnalyzer {
    struct Input: Sendable {
        var pressure: PressureLevel
        var headroomBytes: Int
        var swapUsedBytes: Int
        var swapDeltaBytes: Int
        var cpuBusyPercent: Double
        var cores: Int
        var loadAverage1: Double
        var topCPU: [ProcessGroupUsage]
        var thermalState: String
        var lowPowerMode: Bool
        var diskFreeBytes: Int?
        var diskTotalBytes: Int?
        var uptimeSeconds: Double
        var aiApps: [AIAppUsage]
        var advice: [AdviceTip]
    }

    static func findings(for input: Input) -> [Finding] {
        var findings: [Finding] = []
        let gib = Double(ByteFormat.gibibyte)

        // Memory
        if input.swapDeltaBytes > 32 * ByteFormat.mebibyte {
            findings.append(Finding(
                severity: .critical, area: .memory,
                title: "Swapping to disk right now",
                detail: "Swap grew by \(Int(Double(input.swapDeltaBytes) / Double(ByteFormat.mebibyte))) MB during the sample. Every app, including Claude, ChatGPT and any local model, slows down while macOS swaps.",
                suggestion: "Quit the biggest app or unload a local model (see top_by_memory and local_llms)."
            ))
        }
        if input.pressure == .critical || input.headroomBytes < 0 {
            findings.append(Finding(
                severity: .critical, area: .memory,
                title: "Memory is overcommitted",
                detail: "Memory pressure is \(input.pressure.label.lowercased()) and headroom is \(ByteFormat.gigabytes(max(0, input.headroomBytes))). macOS is compressing memory hard.",
                suggestion: "Close large apps or browser tabs, or unload a local LLM."
            ))
        } else if input.pressure == .warning || input.headroomBytes < HeadroomCalculator.comfortableHeadroom {
            findings.append(Finding(
                severity: .warning, area: .memory,
                title: "Memory is getting tight",
                detail: "Only \(ByteFormat.gigabytes(input.headroomBytes)) of headroom (pressure: \(input.pressure.label.lowercased())). Opening more apps or a bigger model will start swapping.",
                suggestion: "Free a few GB before loading a model or starting a long AI session."
            ))
        }
        if input.swapDeltaBytes <= 32 * ByteFormat.mebibyte, input.swapUsedBytes >= 4 * ByteFormat.gibibyte {
            findings.append(Finding(
                severity: .info, area: .memory,
                title: "\(ByteFormat.gigabytes(input.swapUsedBytes)) is in swap",
                detail: "Left over from earlier memory pressure; it isn't growing now. Apps whose memory was swapped out may stutter when you switch back to them.",
                suggestion: "A restart clears it."
            ))
        }

        // CPU
        if input.cpuBusyPercent >= 90 {
            findings.append(Finding(
                severity: .critical, area: .cpu,
                title: "CPU is maxed out",
                detail: "All \(input.cores) cores were \(Int(input.cpuBusyPercent))% busy during the sample.",
                suggestion: "See top_by_cpu for what's using it."
            ))
        } else if input.cpuBusyPercent >= 70 || (input.cores > 0 && input.loadAverage1 > Double(input.cores) * 1.5) {
            findings.append(Finding(
                severity: .warning, area: .cpu,
                title: "CPU is under heavy load",
                detail: "CPU was \(Int(input.cpuBusyPercent))% busy; 1-minute load average \(input.loadAverage1) on \(input.cores) cores.",
                suggestion: "See top_by_cpu for what's using it."
            ))
        }
        for hog in input.topCPU.prefix(3) where hog.cpuPercent >= 80 {
            let cores = hog.cpuPercent / 100
            findings.append(Finding(
                severity: .warning, area: .cpu,
                title: "\(hog.name) is using \(Int(hog.cpuPercent))% CPU",
                detail: "That's about \(cores.formatted(.number.precision(.fractionLength(1)))) cores' worth across \(hog.processes) process\(hog.processes == 1 ? "" : "es").",
                suggestion: "If you aren't actively using it, quit or restart \(hog.name)."
            ))
        }

        // Thermal and power
        switch input.thermalState {
        case "critical":
            findings.append(Finding(severity: .critical, area: .thermal, title: "The Mac is overheating",
                                    detail: "macOS reports a critical thermal state and is heavily throttling the CPU and GPU.",
                                    suggestion: "Let it cool: close heavy work, unblock vents, avoid soft surfaces."))
        case "serious":
            findings.append(Finding(severity: .warning, area: .thermal, title: "The Mac is hot and throttling",
                                    detail: "macOS reports a serious thermal state, which lowers CPU and GPU speed. Local LLMs generate noticeably slower when throttled.",
                                    suggestion: "Reduce sustained load or improve airflow."))
        default:
            break
        }
        if input.lowPowerMode {
            findings.append(Finding(severity: .warning, area: .power, title: "Low Power Mode is on",
                                    detail: "Low Power Mode caps CPU and GPU performance, which slows local models and heavy apps.",
                                    suggestion: "Turn it off in System Settings › Battery while you need speed."))
        }

        // Disk
        if let free = input.diskFreeBytes, let total = input.diskTotalBytes, total > 0 {
            let freeGB = Double(free) / gib
            if freeGB < 5 || Double(free) / Double(total) < 0.03 {
                findings.append(Finding(severity: .critical, area: .disk, title: "Disk is almost full",
                                        detail: "Only \(ByteFormat.gigabytes(free)) free. macOS needs free space for swap and caches; when it runs out, everything slows down.",
                                        suggestion: "Free at least 20 GB (large downloads, old local models in ~/.ollama or ~/.lmstudio)."))
            } else if freeGB < 20 {
                findings.append(Finding(severity: .warning, area: .disk, title: "Disk space is low",
                                        detail: "\(ByteFormat.gigabytes(free)) free. Swap and model downloads need room.",
                                        suggestion: "Free some space, e.g. unused local models."))
            }
        }

        // AI apps (Claude, ChatGPT, …) and the processes they started
        for app in input.aiApps {
            if app.memoryGb >= 3 {
                findings.append(Finding(severity: .warning, area: .aiApps, title: "\(app.name) is using \(app.memoryGb.formatted()) GB",
                                        detail: "Long conversations, many open chats and large attachments keep a lot of web content in memory.",
                                        suggestion: "Quit and reopen \(app.name), or start a new conversation."))
            }
            if app.cpuPercent >= 50 {
                findings.append(Finding(severity: .warning, area: .aiApps, title: "\(app.name) is busy (\(Int(app.cpuPercent))% CPU)",
                                        detail: "Streaming very long responses or rendering large chats is CPU-heavy in the app itself.",
                                        suggestion: "Close chats you aren't using; restart the app if it stays high while idle."))
            }
            let children = app.childProcesses
            if children.count > 0, children.memoryGb >= 1.5 || children.cpuPercent >= 50 {
                findings.append(Finding(severity: .warning, area: .aiApps, title: "\(app.name)'s helper processes are heavy",
                                        detail: "\(children.count) processes started by \(app.name) (MCP servers, tools, shells) use \(children.memoryGb.formatted()) GB and \(Int(children.cpuPercent))% CPU. Largest: \(children.largest.joined(separator: ", ")).",
                                        suggestion: "Turn off MCP servers or extensions you don't use."))
            }
        }

        // Local LLM tips that matter for speed
        for tip in input.advice where tip.id.hasPrefix("gpu-offload") || tip.id == "multiple-models" || tip.id.hasPrefix("keep-alive") {
            findings.append(Finding(severity: tip.severity == .info ? .info : .warning, area: .localLlm,
                                    title: tip.title, detail: tip.detail, suggestion: tip.command.map { "Run: \($0)" }))
        }

        // Uptime
        let days = Int(input.uptimeSeconds / 86_400)
        if days >= 14 {
            findings.append(Finding(severity: .info, area: .system, title: "Not restarted in \(days) days",
                                    detail: "Long uptimes accumulate swap, leaked memory in background apps and stuck processes.",
                                    suggestion: "Restart when convenient."))
        }

        if !findings.contains(where: { $0.severity <= .warning }) {
            findings.append(Finding(severity: .ok, area: .system, title: "No local bottleneck found",
                                    detail: "Memory, CPU, thermals, power mode and disk all look healthy. If Claude or ChatGPT still feels slow, the delay is most likely the network or the service itself (server load, very long conversations, large uploads).",
                                    suggestion: "Check status.anthropic.com or status.openai.com, and try a new conversation."))
        }

        return findings.enumerated()
            .sorted { ($0.element.severity, $0.offset) < ($1.element.severity, $1.offset) }
            .map(\.element)
    }

    static func summary(of findings: [Finding]) -> String {
        let critical = findings.filter { $0.severity == .critical }
        let warnings = findings.filter { $0.severity == .warning }
        guard !critical.isEmpty || !warnings.isEmpty else {
            return findings.first { $0.severity == .ok }?.title ?? "No problems found"
        }
        var counts: [String] = []
        if !critical.isEmpty { counts.append("\(critical.count) critical") }
        if !warnings.isEmpty { counts.append("\(warnings.count) warning\(warnings.count == 1 ? "" : "s")") }
        let headlines = (critical + warnings).prefix(3).map(\.title).joined(separator: "; ")
        return counts.joined(separator: ", ") + ": " + headlines
    }
}
