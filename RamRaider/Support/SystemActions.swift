import AppKit
import OSLog

/// One-shot actions the popover footer offers: opening Terminal and purging the disk cache.
/// Callers: PopoverView.footerButtons and PopoverView.runPurge.
enum SystemActions {
    private static let log = Logger(subsystem: "app.ramraider", category: "SystemActions")

    /// Opens (or brings forward) macOS's Terminal app.
    @MainActor
    static func openTerminal() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            log.error("Terminal.app not found")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            if let error { log.error("Opening Terminal failed: \(error.localizedDescription)") }
        }
    }

    enum PurgeResult: Equatable {
        case success
        case cancelled
        case failed(String)
    }

    /// Runs /usr/sbin/purge with administrator rights. macOS shows its own password dialog,
    /// so RamRaider never sees the password. Not available in the sandboxed App Store build.
    static func purgeMemory() async -> PurgeResult {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = [
                "-e",
                "do shell script \"/usr/sbin/purge\" with administrator privileges " +
                    "with prompt \"RamRaider wants to purge the disk cache to free memory.\"",
            ]
            let errorPipe = Pipe()
            process.standardError = errorPipe
            process.standardOutput = FileHandle.nullDevice
            process.terminationHandler = { finished in
                let data = errorPipe.fileHandleForReading.readDataToEndOfFile()
                let message = String(decoding: data, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: interpret(status: finished.terminationStatus, stderr: message))
            }
            do {
                try process.run()
            } catch {
                log.error("Launching osascript failed: \(error.localizedDescription)")
                continuation.resume(returning: .failed(error.localizedDescription))
            }
        }
    }

    /// Maps osascript's exit status and error text to a result. Error -128 is "User canceled."
    static func interpret(status: Int32, stderr: String) -> PurgeResult {
        if status == 0 { return .success }
        if stderr.contains("-128") { return .cancelled }
        log.error("purge failed (\(status)): \(stderr, privacy: .public)")
        return .failed(stderr.isEmpty ? "exit status \(status)" : stderr)
    }
}
