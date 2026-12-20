import Foundation

/// Pure aggregation of two process scans into per-app memory + CPU, and AI-app process trees.
enum ProcessUsage {
    /// Apps whose slowness people usually ask about. Matched with the same boundary rule as
    /// LLM names: `claude` matches the Claude app and the `claude` CLI, `chatgpt` matches
    /// "ChatGPT" and "ChatGPT Atlas".
    static let aiAppPatterns = ["Claude", "ChatGPT", "Codex", "Cursor", "Windsurf", "Perplexity", "Copilot", "Gemini"]

    /// CPU % of one core per pid between two scans taken `elapsedNanos` apart.
    static func cpuPercent(before: ScanResult, after: ScanResult, elapsedNanos: UInt64) -> [Int32: Double] {
        guard elapsedNanos > 0 else { return [:] }
        let start = Dictionary(before.samples.map { ($0.pid, $0.cpuTimeNanos) }, uniquingKeysWith: { a, _ in a })
        var result: [Int32: Double] = [:]
        for sample in after.samples {
            guard let previous = start[sample.pid], sample.cpuTimeNanos >= previous else { continue }
            result[sample.pid] = Double(sample.cpuTimeNanos - previous) / Double(elapsedNanos) * 100
        }
        return result
    }

    /// Groups processes by app (helpers under their app), with summed memory and CPU.
    static func groups(_ samples: [ProcessSample], cpu: [Int32: Double]) -> [ProcessGroupUsage] {
        var groups: [String: ProcessGroupUsage] = [:]
        for sample in samples {
            let key = sample.bundlePath ?? sample.groupName
            var group = groups[key] ?? ProcessGroupUsage(name: sample.groupName, memoryGb: 0, cpuPercent: 0, processes: 0)
            group.memoryGb += Double(sample.footprint) / Double(ByteFormat.gibibyte)
            group.cpuPercent += cpu[sample.pid] ?? 0
            group.processes += 1
            groups[key] = group
        }
        return groups.values.map(rounded)
    }

    static func topByMemory(_ groups: [ProcessGroupUsage], limit: Int) -> [ProcessGroupUsage] {
        Array(groups.sorted { $0.memoryGb == $1.memoryGb ? $0.name < $1.name : $0.memoryGb > $1.memoryGb }.prefix(limit))
    }

    static func topByCPU(_ groups: [ProcessGroupUsage], limit: Int) -> [ProcessGroupUsage] {
        Array(groups.filter { $0.cpuPercent >= 0.1 }
            .sorted { $0.cpuPercent == $1.cpuPercent ? $0.name < $1.name : $0.cpuPercent > $1.cpuPercent }
            .prefix(limit))
    }

    /// AI apps plus every process they started that lives outside their bundle (MCP servers,
    /// language servers, shells). A child that is itself an AI app is counted under its own name.
    static func aiApps(_ samples: [ProcessSample], cpu: [Int32: Double],
                       patterns: [String] = aiAppPatterns) -> [AIAppUsage] {
        let matcher = LLMNameMatcher(patterns: patterns)
        var members: [String: [ProcessSample]] = [:]
        var groupOfPID: [Int32: String] = [:]
        for sample in samples where matcher.match(sample) != nil {
            let name = displayName(of: sample)
            members[name, default: []].append(sample)
            groupOfPID[sample.pid] = name
        }
        guard !members.isEmpty else { return [] }

        var children: [Int32: [ProcessSample]] = [:]
        for sample in samples where sample.parentPID > 0 {
            children[sample.parentPID, default: []].append(sample)
        }

        var apps: [AIAppUsage] = []
        for (name, own) in members {
            // Breadth-first walk of descendants that aren't AI-app processes themselves.
            var queue = own.map(\.pid)
            var visited = Set(queue)
            var descendants: [ProcessSample] = []
            while let pid = queue.popLast() {
                for child in children[pid] ?? [] where !visited.contains(child.pid) {
                    visited.insert(child.pid)
                    // Another AI app started by this one (e.g. the Claude app running the
                    // `claude` CLI) reports its own tree; don't count it twice.
                    if let other = groupOfPID[child.pid], other != name { continue }
                    queue.append(child.pid)
                    if groupOfPID[child.pid] == nil { descendants.append(child) }
                }
            }

            let childGroups = groups(descendants, cpu: cpu)
            let largest = childGroups
                .sorted { $0.memoryGb > $1.memoryGb }
                .prefix(3)
                .map { $0.processes > 1 ? "\($0.name) ×\($0.processes)" : $0.name }

            apps.append(AIAppUsage(
                name: name,
                memoryGb: GB.of(own.reduce(0) { $0 + $1.footprint }),
                cpuPercent: GB.round1(own.reduce(0) { $0 + (cpu[$1.pid] ?? 0) }),
                processes: own.count,
                childProcesses: .init(
                    count: descendants.count,
                    memoryGb: GB.of(descendants.reduce(0) { $0 + $1.footprint }),
                    cpuPercent: GB.round1(descendants.reduce(0) { $0 + (cpu[$1.pid] ?? 0) }),
                    largest: Array(largest)
                )
            ))
        }
        return apps
            .filter { $0.memoryGb >= 0.01 || $0.childProcesses.count > 0 }
            .sorted { $0.memoryGb + $0.childProcesses.memoryGb > $1.memoryGb + $1.childProcesses.memoryGb }
    }

    /// Keeps the Claude app and the `claude` CLI (which Claude runs from a `claude.app` bundle
    /// in Application Support) apart: only bundles in an Applications folder keep the bare name.
    static func displayName(of sample: ProcessSample) -> String {
        guard let bundle = sample.bundlePath else { return "\(sample.groupName) (CLI)" }
        return bundle.contains("/Applications/") ? sample.groupName : "\(sample.groupName) (background)"
    }

    private static func rounded(_ group: ProcessGroupUsage) -> ProcessGroupUsage {
        var group = group
        group.memoryGb = (group.memoryGb * 100).rounded() / 100
        group.cpuPercent = GB.round1(group.cpuPercent)
        return group
    }
}
