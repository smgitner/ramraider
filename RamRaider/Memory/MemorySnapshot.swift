import Foundation

/// macOS memory pressure level as reported by `kern.memorystatus_vm_pressure_level`.
enum PressureLevel: Int, Sendable, Equatable, Comparable {
    case normal = 1
    case warning = 2
    case critical = 4

    init(sysctlValue: Int) {
        switch sysctlValue {
        case 4: self = .critical
        case 2: self = .warning
        default: self = .normal
        }
    }

    var label: String {
        switch self {
        case .normal: "Normal"
        case .warning: "Warning"
        case .critical: "Critical"
        }
    }

    static func < (lhs: PressureLevel, rhs: PressureLevel) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Raw page counts from `host_statistics64(HOST_VM_INFO64)`.
struct VMPageCounts: Sendable, Equatable {
    var free: Int
    var active: Int
    var inactive: Int
    var speculative: Int
    var wired: Int
    var compressed: Int
    var internalPages: Int
    var external: Int
    var purgeable: Int
}

/// One reading of system memory. Pure value type so the math can be tested with fake numbers.
struct MemorySnapshot: Sendable, Equatable {
    var timestamp: Date
    var totalBytes: Int
    var pageSize: Int
    var pages: VMPageCounts
    var swapUsedBytes: Int
    var swapTotalBytes: Int
    var pressure: PressureLevel
    /// `iogpu.wired_limit_mb`; 0 means the macOS default, nil means the key is unavailable.
    var gpuWiredLimitMB: Int?

    /// Activity Monitor's "App Memory": anonymous (internal) pages that can't simply be purged.
    var appBytes: Int { max(0, pages.internalPages - pages.purgeable) * pageSize }
    /// Memory the kernel and GPU have locked in place.
    var wiredBytes: Int { pages.wired * pageSize }
    /// Physical memory occupied by the compressor.
    var compressedBytes: Int { pages.compressed * pageSize }
    /// Activity Monitor's "Memory Used".
    var usedBytes: Int { appBytes + wiredBytes + compressedBytes }
    /// Activity Monitor's "Cached Files": file-backed and purgeable pages macOS can drop quickly.
    var cachedBytes: Int { (pages.external + pages.purgeable) * pageSize }
    var freeBytes: Int { pages.free * pageSize }
}
