import Darwin

/// Thin wrappers around `sysctlbyname` for the handful of integer keys RamRaider reads.
enum Sysctl {
    /// Reads an integer sysctl. Handles both 32-bit and 64-bit values; returns nil when the key
    /// does not exist on this machine (for example `iogpu.wired_limit_mb` on Intel Macs).
    static func integer(_ name: String) -> Int? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0 else { return nil }
        switch size {
        case MemoryLayout<Int32>.size:
            var value: Int32 = 0
            var length = size
            guard sysctlbyname(name, &value, &length, nil, 0) == 0 else { return nil }
            return Int(value)
        case MemoryLayout<Int64>.size:
            var value: Int64 = 0
            var length = size
            guard sysctlbyname(name, &value, &length, nil, 0) == 0 else { return nil }
            return Int(value)
        default:
            return nil
        }
    }

    /// `vm.swapusage` → (used, total) in bytes.
    static func swapUsage() -> (used: Int, total: Int)? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return (Int(usage.xsu_used), Int(usage.xsu_total))
    }
}
