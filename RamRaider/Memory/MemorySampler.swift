import Darwin
import Foundation

/// Reads system-wide memory statistics. Each call costs a few microseconds: one Mach call and
/// three sysctls, so it is safe to run every couple of seconds on the main actor.
final class MemorySampler: Sendable {
    private let host: mach_port_t
    let totalBytes: Int
    let pageSize: Int

    init() {
        // mach_host_self() hands out a send right each call; take it once and reuse it.
        host = mach_host_self()
        totalBytes = Sysctl.integer("hw.memsize") ?? Int(ProcessInfo.processInfo.physicalMemory)
        pageSize = Self.kernelPageSize(host: host)
    }

    func sample(now: Date = .now) -> MemorySnapshot? {
        guard let pages = readPageCounts() else { return nil }
        let swap = Sysctl.swapUsage() ?? (0, 0)
        let pressure = PressureLevel(sysctlValue: Sysctl.integer("kern.memorystatus_vm_pressure_level") ?? 1)
        return MemorySnapshot(
            timestamp: now,
            totalBytes: totalBytes,
            pageSize: pageSize,
            pages: pages,
            swapUsedBytes: swap.used,
            swapTotalBytes: swap.total,
            pressure: pressure,
            gpuWiredLimitMB: Sysctl.integer("iogpu.wired_limit_mb")
        )
    }

    private func readPageCounts() -> VMPageCounts? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return VMPageCounts(
            free: Int(stats.free_count),
            active: Int(stats.active_count),
            inactive: Int(stats.inactive_count),
            speculative: Int(stats.speculative_count),
            wired: Int(stats.wire_count),
            compressed: Int(stats.compressor_page_count),
            internalPages: Int(stats.internal_page_count),
            external: Int(stats.external_page_count),
            purgeable: Int(stats.purgeable_count)
        )
    }

    /// The kernel's VM page size (16 KB on Apple Silicon). Swift 6 refuses to read the C global
    /// `vm_kernel_page_size` directly, so ask Mach for the same value via `host_page_size`.
    private static func kernelPageSize(host: mach_port_t) -> Int {
        var size: vm_size_t = 0
        if host_page_size(host, &size) == KERN_SUCCESS, size > 0 { return Int(size) }
        return Int(getpagesize())
    }
}
