#if !RAMRAIDER_APP_STORE || RAMRAIDER_STORE_SMOKE
import AppKit
import SwiftUI

/// Developer verification tool: `RamRaider --render-snapshot <directory>` waits for one full
/// sample + process scan, renders the real popover and menu bar label with live data to
/// `popover.png` and `menubar.png`, prints the headline numbers, and quits. Lets you check the
/// UI and the numbers without clicking the menu bar (useful when macOS hides the item in the
/// menu bar overflow). AppKit controls (the footer buttons) may render as blanks.
@MainActor
enum SnapshotRenderer {
    static func directoryArgument() -> URL? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--render-snapshot"), index + 1 < arguments.count else { return nil }
        #if RAMRAIDER_STORE_SMOKE
        return FileManager.default.temporaryDirectory
        #else
        return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
        #endif
    }

    static func run(model: HeadroomModel, into directory: URL) {
        Task { @MainActor in
            #if RAMRAIDER_STORE_SMOKE
            model.sampleNow(allowAlert: false)
            await model.scanNow()
            #else
            for _ in 0..<40 where !(model.hasScanned && model.snapshot != nil) {
                try? await Task.sleep(for: .milliseconds(250))
            }
            #endif
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            render(PopoverView(model: model).background(Color(nsColor: .windowBackgroundColor)),
                   to: directory.appendingPathComponent("popover.png"))
            #if !RAMRAIDER_APP_STORE
            for client in [MCPSetupGuide.Client.claudeCode, .chatGPT] {
                render(MCPHelpView(client: client).content.padding(20).background(Color(nsColor: .windowBackgroundColor)),
                       to: directory.appendingPathComponent("mcp-help-\(client.rawValue).png"))
            }
            #endif
            render(MenuBarLabel(model: model).padding(4).background(Color(nsColor: .windowBackgroundColor)),
                   to: directory.appendingPathComponent("menubar.png"))
            printSummary(model)
            exit(model.hasScanned && model.snapshot != nil ? EXIT_SUCCESS : EXIT_FAILURE)
        }
    }

    private static func render(_ view: some View, to url: URL) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            FileHandle.standardError.write(Data("Failed to render \(url.lastPathComponent)\n".utf8))
            return
        }
        try? png.write(to: url)
    }

    private static func printSummary(_ model: HeadroomModel) {
        guard let s = model.snapshot, let b = model.breakdown else { return }
        func gb(_ v: Int) -> String { ByteFormat.gigabytes(v, decimals: 2) }
        let lines = [
            "total=\(gb(s.totalBytes)) app=\(gb(s.appBytes)) wired=\(gb(s.wiredBytes)) compressed=\(gb(s.compressedBytes)) used=\(gb(s.usedBytes)) cached=\(gb(s.cachedBytes))",
            "headroom=\(gb(b.headroom)) buffer=\(gb(b.safetyBuffer)) pressure=\(s.pressure.label) swap=\(gb(s.swapUsedBytes)) gpuLimitMB=\(s.gpuWiredLimitMB.map(String.init) ?? "n/a")",
            "bar: llm=\(gb(b.llm)) apps=\(gb(b.apps)) system=\(gb(b.system)) compressed=\(gb(b.compressed)) free+cached=\(gb(b.freeAndCached))",
            "llms: " + model.detection.llmEntries.map { "\($0.name) \(gb($0.bytes)) [\($0.sourceLabel)]" }.joined(separator: "; "),
            "top: " + model.detection.topApps.map { "\($0.name) \(gb($0.bytes))" }.joined(separator: "; "),
            "unreadable=\(model.detection.unreadableCount)",
        ]
        print(lines.joined(separator: "\n"))
    }
}
#endif
