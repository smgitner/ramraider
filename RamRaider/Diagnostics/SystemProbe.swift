import Darwin
import Foundation

/// System-wide readings beyond memory: CPU ticks, load average, thermal state, power mode,
/// disk space and machine identity. All cheap, read-only calls.
enum SystemProbe {
    struct CPUTicks: Sendable, Equatable {
        var user: UInt64
        var system: UInt64
        var idle: UInt64
        var nice: UInt64

        var total: UInt64 { user + system + idle + nice }
    }

    struct CPUUsage: Sendable, Equatable {
        var user: Double
        var system: Double
        var idle: Double
        var busy: Double { max(0, 100 - idle) }
    }

    private static let host = mach_host_self()

    static func cpuTicks() -> CPUTicks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let ticks = info.cpu_ticks
        return CPUTicks(user: UInt64(ticks.0), system: UInt64(ticks.1), idle: UInt64(ticks.2), nice: UInt64(ticks.3))
    }

    /// Percent of all cores between two tick readings.
    static func usage(from start: CPUTicks, to end: CPUTicks) -> CPUUsage {
        let total = Double(end.total &- start.total)
        guard total > 0 else { return CPUUsage(user: 0, system: 0, idle: 100) }
        func pct(_ a: UInt64, _ b: UInt64) -> Double { GB.round1(Double(b &- a) / total * 100) }
        return CPUUsage(
            user: pct(start.user + start.nice, end.user + end.nice),
            system: pct(start.system, end.system),
            idle: pct(start.idle, end.idle)
        )
    }

    static func loadAverage() -> [Double] {
        var loads = [Double](repeating: 0, count: 3)
        guard getloadavg(&loads, 3) == 3 else { return [] }
        return loads.map { ($0 * 100).rounded() / 100 }
    }

    static func thermalState() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }

    static func diskSpace() -> (free: Int, total: Int)? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
              let free = values.volumeAvailableCapacityForImportantUsage,
              let total = values.volumeTotalCapacity else { return nil }
        return (Int(free), total)
    }

    static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
