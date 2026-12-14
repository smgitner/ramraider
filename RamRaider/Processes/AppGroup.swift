import Foundation

/// Processes summed under one app (Chrome + all its helpers) for the "Top apps" list.
struct AppGroup: Identifiable, Sendable, Equatable {
    var name: String
    var bundlePath: String?
    var bytes: Int
    var processCount: Int

    var id: String { bundlePath ?? name }

    static func group(_ samples: [ProcessSample]) -> [AppGroup] {
        var groups: [String: AppGroup] = [:]
        for sample in samples {
            let key = sample.bundlePath ?? sample.groupName
            if var existing = groups[key] {
                existing.bytes += sample.footprint
                existing.processCount += 1
                groups[key] = existing
            } else {
                groups[key] = AppGroup(
                    name: sample.groupName,
                    bundlePath: sample.bundlePath,
                    bytes: sample.footprint,
                    processCount: 1
                )
            }
        }
        return groups.values.sorted { $0.bytes == $1.bytes ? $0.name < $1.name : $0.bytes > $1.bytes }
    }
}
