import Foundation

/// Everything the MCP `diagnose_mac_speed` tool returns. Encoded as JSON with snake_case keys.
/// Contains app/process names and numbers only: no file paths, pids or command lines.
struct DiagnosticReport: Encodable, Sendable {
    var generatedAt: Date
    var sampleSeconds: Double
    var summary: String
    var findings: [Finding]
    var memory: MemorySection
    var cpu: CPUSection
    var system: SystemSection
    var aiApps: [AIAppUsage]
    var localLlms: [LLMInfo]
    var topByMemory: [ProcessGroupUsage]
    var topByCpu: [ProcessGroupUsage]
    var advice: [AdviceInfo]
    var notes: [String]
}

struct Finding: Encodable, Sendable, Equatable {
    enum Severity: String, Encodable, Sendable, Comparable {
        case critical, warning, info, ok

        private var rank: Int {
            switch self {
            case .critical: 0
            case .warning: 1
            case .info: 2
            case .ok: 3
            }
        }

        static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rank < rhs.rank }
    }

    enum Area: String, Encodable, Sendable {
        case memory, cpu, thermal, power, disk, aiApps = "ai_apps", localLlm = "local_llm", system
    }

    var severity: Severity
    var area: Area
    var title: String
    var detail: String
    var suggestion: String?
}

struct MemorySection: Encodable, Sendable {
    var totalGb: Double
    var usedGb: Double
    var appGb: Double
    var wiredGb: Double
    var compressedGb: Double
    var cachedGb: Double
    var freeAndCachedGb: Double
    var headroomGb: Double
    var safetyBufferGb: Double
    var llmGb: Double
    var pressure: String
    var status: String
    var swapUsedGb: Double
    var swapTotalGb: Double
    var swapChangeMbDuringSample: Double
    var gpuWiredLimit: String
}

struct CPUSection: Encodable, Sendable {
    var cores: Int
    var loadAverage: [Double]
    var userPercent: Double
    var systemPercent: Double
    var idlePercent: Double
    var busyPercent: Double
}

struct SystemSection: Encodable, Sendable {
    var macosVersion: String
    var model: String
    var chip: String
    var uptimeHours: Double
    var thermalState: String
    var lowPowerMode: Bool
    var diskFreeGb: Double
    var diskTotalGb: Double
    var unreadableProcesses: Int
}

/// CPU percentages are of one core (Activity Monitor style): 250 means 2.5 cores busy.
struct ProcessGroupUsage: Encodable, Sendable, Equatable {
    var name: String
    var memoryGb: Double
    var cpuPercent: Double
    var processes: Int
}

struct AIAppUsage: Encodable, Sendable, Equatable {
    struct Children: Encodable, Sendable, Equatable {
        var count: Int
        var memoryGb: Double
        var cpuPercent: Double
        var largest: [String]
    }

    var name: String
    var memoryGb: Double
    var cpuPercent: Double
    var processes: Int
    /// Processes the app started that live outside its bundle, e.g. MCP servers (node, python, uv).
    var childProcesses: Children
}

struct LLMInfo: Encodable, Sendable {
    var name: String
    var memoryGb: Double
    var gpuGb: Double
    var memoryKnown: Bool
    var source: String
    var detail: String?
    var unloadsInSeconds: Int?
}

struct AdviceInfo: Encodable, Sendable {
    var severity: String
    var title: String
    var detail: String
    var command: String?
}

enum GB {
    /// Bytes → GB rounded to 2 decimals for readable JSON.
    static func of(_ bytes: Int) -> Double {
        (Double(bytes) / Double(ByteFormat.gibibyte) * 100).rounded() / 100
    }

    static func round1(_ value: Double) -> Double { (value * 10).rounded() / 10 }
}
