import Darwin
import Foundation
import os

/// One readable process. `groupName` is the outermost app bundle the executable lives in
/// (so "Google Chrome Helper (Renderer)" groups under "Google Chrome"), or the executable name.
struct ProcessSample: Sendable, Equatable {
    var pid: Int32
    var name: String
    var path: String
    var groupName: String
    var bundlePath: String?
    /// `ri_phys_footprint`: the number Activity Monitor shows in its Memory column.
    var footprint: Int
    /// Command-line arguments; only collected for interpreter processes (Python) so the
    /// LLM matcher can recognise `python -m mlx_lm.server`. Never displayed or logged.
    var arguments: [String] = []
    /// Total CPU time (user + system) in nanoseconds since the process started.
    var cpuTimeNanos: UInt64 = 0
    /// Parent process id, used to attribute child processes (e.g. MCP servers) to their app.
    var parentPID: Int32 = 0
}

struct ScanResult: Sendable {
    var samples: [ProcessSample]
    /// Processes we could not read (owned by root or another user).
    var unreadableCount: Int
}

/// Walks every process with libproc. Runs off the main thread. Names, paths and arguments never
/// change for a running process, so they are cached per (pid, start time); each pass after the
/// first only reads every process's footprint.
final class ProcessScanner: Sendable {
    static func isInterpreter(_ name: String) -> Bool {
        name.lowercased().hasPrefix("python")
    }

    #if !RAMRAIDER_APP_STORE
    private struct ProcessKey: Hashable {
        var pid: Int32
        var startTime: UInt64
    }

    private struct Identity {
        var name: String
        var path: String
        var groupName: String
        var bundlePath: String?
        var arguments: [String]
    }

    private let identities = OSAllocatedUnfairLock<[ProcessKey: Identity]>(initialState: [:])

    func scan(excluding excludedPID: Int32 = getpid()) -> ScanResult {
        let pids = Self.allPIDs()
        var cache = identities.withLock { $0 }
        var seen = Set<ProcessKey>()
        var samples: [ProcessSample] = []
        samples.reserveCapacity(pids.count)
        var unreadable = 0

        for pid in pids where pid > 0 && pid != excludedPID {
            guard let usage = Self.usage(of: pid) else {
                unreadable += 1
                continue
            }
            let key = ProcessKey(pid: pid, startTime: usage.ri_proc_start_abstime)
            let identity: Identity
            if let cached = cache[key] {
                identity = cached
            } else if let fresh = Self.identity(of: pid) {
                identity = fresh
                cache[key] = fresh
            } else {
                unreadable += 1
                continue
            }
            seen.insert(key)
            samples.append(ProcessSample(
                pid: pid,
                name: identity.name,
                path: identity.path,
                groupName: identity.groupName,
                bundlePath: identity.bundlePath,
                footprint: Int(usage.ri_phys_footprint),
                arguments: identity.arguments,
                cpuTimeNanos: Self.nanoseconds(fromMachTicks: usage.ri_user_time &+ usage.ri_system_time),
                // Not cached: a process is reparented (to launchd) when its parent exits, and a stale
                // parent PID could be reused by a new process and attribute this one to it.
                parentPID: Self.parentPID(of: pid)
            ))
        }

        // Forget processes that have exited.
        let liveCache = cache.filter { seen.contains($0.key) }
        identities.withLock { $0 = liveCache }
        return ScanResult(samples: samples, unreadableCount: unreadable)
    }

    private static func identity(of pid: Int32) -> Identity? {
        let path = executablePath(of: pid) ?? ""
        let name = path.isEmpty ? processName(of: pid) : (path as NSString).lastPathComponent
        guard !name.isEmpty else { return nil }
        let bundle = outermostAppBundle(in: path)
        return Identity(
            name: name,
            path: path,
            groupName: bundle?.name ?? friendlyName(forExecutable: name),
            bundlePath: bundle?.path,
            arguments: isInterpreter(name) ? arguments(of: pid) : []
        )
    }

    /// Finds the first (outermost) `.app` component of an executable path.
    /// `/Applications/Google Chrome.app/Contents/Frameworks/…/Google Chrome Helper.app/Contents/MacOS/…`
    /// → ("Google Chrome", "/Applications/Google Chrome.app").
    static func outermostAppBundle(in path: String) -> (name: String, path: String)? {
        guard let range = path.range(of: ".app/") else { return nil }
        let bundlePath = String(path[..<range.lowerBound]) + ".app"
        let name = String((bundlePath as NSString).lastPathComponent.dropLast(4))
        guard !name.isEmpty else { return nil }
        return (name, bundlePath)
    }

    /// WebKit's shared XPC helpers (Safari tabs, Mail, in-app web views) live outside any app
    /// bundle; give them one readable name instead of `com.apple.WebKit.WebContent` etc.
    static func friendlyName(forExecutable name: String) -> String {
        name.hasPrefix("com.apple.WebKit.") ? "WebKit (Safari & web views)" : name
    }

    // MARK: - libproc

    /// On Apple Silicon `ri_user_time` / `ri_system_time` are in Mach absolute-time ticks, not
    /// nanoseconds (the timebase is 125/3); convert with `mach_timebase_info`.
    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        guard mach_timebase_info(&info) == KERN_SUCCESS, info.denom > 0 else { return (1, 1) }
        return (UInt64(info.numer), UInt64(info.denom))
    }()

    static func nanoseconds(fromMachTicks ticks: UInt64) -> UInt64 {
        ticks.multipliedReportingOverflow(by: timebase.numer).partialValue / timebase.denom
    }

    private static func parentPID(of pid: Int32) -> Int32 {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return 0 }
        return Int32(bitPattern: info.pbi_ppid)
    }

    private static func allPIDs() -> [Int32] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var buffer = [Int32](repeating: 0, count: Int(estimate) + 64)
        let count = buffer.withUnsafeMutableBytes { raw in
            proc_listallpids(raw.baseAddress, Int32(raw.count))
        }
        guard count > 0 else { return [] }
        return Array(buffer.prefix(Int(count)))
    }

    /// `ri_phys_footprint` is what Activity Monitor shows; fails for root/other users' processes.
    private static func usage(of pid: Int32) -> rusage_info_v4? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return result == 0 ? info : nil
    }

    private static func executablePath(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func processName(of pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return "" }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Reads argv via `KERN_PROCARGS2` (layout: argc, exec path, padding, argv…).
    private static func arguments(of pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }

        let argc = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }   // exec path
        while index < size, buffer[index] == 0 { index += 1 }   // padding

        var arguments: [String] = []
        while index < size, arguments.count < Int(argc) {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            arguments.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return arguments
    }
    #endif
}
