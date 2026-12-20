import AppKit
import SwiftUI

struct PopoverView: View {
    let model: HeadroomModel
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let snapshot = model.snapshot, let breakdown = model.breakdown {
                HeaderView(model: model, snapshot: snapshot, breakdown: breakdown)
                MemoryBarView(breakdown: breakdown)
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    if !model.advice.isEmpty {
                        AdviceSection(tips: model.advice)
                    }
                    QuickActions(model: model)
                }
                Divider()
                LLMSection(entries: model.llmEntries, hasScanned: model.hasScanned)
                Divider()
                #if !RAMRAIDER_APP_STORE
                TopAppsSection(apps: model.detection.topApps,
                               unreadable: model.detection.unreadableCount,
                               hasScanned: model.hasScanned)
                Divider()
                #endif
                FooterInfo(snapshot: snapshot)
            } else {
                ProgressView("Reading memory…")
                    .frame(maxWidth: .infinity)
            }
            footerButtons
        }
        .padding(16)
        .frame(width: 340)
    }

    private var footerButtons: some View {
        HStack {
            Button("Settings…") {
                NSApp.activate()
                openSettings()
            }
            .keyboardShortcut(",", modifiers: .command)
            #if !RAMRAIDER_APP_STORE
            Button("Connect AI…") {
                NSApp.activate()
                openWindow(id: MCPHelpView.windowID)
            }
            .help("How to load RamRaider's MCP server into Claude, Codex or ChatGPT")
            #endif
            Spacer()
            Button("Quit RamRaider") { NSApp.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
        }
        .controlSize(.small)
    }
}

/// Big, labeled Terminal and Purge buttons, right under the "What to do" commands
/// so you can copy a command, open Terminal and paste it.
private struct QuickActions: View {
    let model: HeadroomModel
    @State private var confirmingPurge = false
    @State private var isPurging = false
    @State private var purgeStatus: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    SystemActions.openTerminal()
                } label: {
                    Label("Open Terminal", systemImage: "terminal")
                        .frame(maxWidth: .infinity)
                }
                .help("Open Terminal to paste a copied command (⌘V, then Return)")
                #if !RAMRAIDER_APP_STORE
                Button {
                    NSApp.activate()
                    confirmingPurge = true
                } label: {
                    Group {
                        if isPurging {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Purging…")
                            }
                        } else {
                            Label("Purge Memory", systemImage: "wind")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(isPurging)
                .help("Empty the disk cache so that memory counts as free (asks for your Mac password)")
                .confirmationDialog("Purge memory?", isPresented: $confirmingPurge) {
                    Button("Purge") { runPurge() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Runs macOS's purge command, which empties the disk cache so that memory counts as free. It does not close apps or shrink a loaded model. Your Mac asks for an administrator password, and things may feel slower for a minute while the cache refills.")
                }
                #endif
            }
            .controlSize(.large)
            if let purgeStatus {
                Text(purgeStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    #if !RAMRAIDER_APP_STORE
    private func runPurge() {
        isPurging = true
        purgeStatus = nil
        let before = model.snapshot?.freeBytes
        Task {
            let result = await SystemActions.purgeMemory()
            model.sampleNow(allowAlert: false)
            isPurging = false
            switch result {
            case .success:
                if let before, let after = model.snapshot?.freeBytes, after > before {
                    purgeStatus = "Purged. Free memory went up by \(ByteFormat.gigabytes(after - before))."
                } else {
                    purgeStatus = "Purged. The disk cache was already small, so little changed."
                }
            case .cancelled:
                purgeStatus = nil
            case .failed(let message):
                purgeStatus = "Purge failed: \(message)"
            }
        }
    }
    #endif
}

private extension HeadroomModel {
    var llmEntries: [LLMEntry] { detection.llmEntries }
}

// MARK: - Header

private struct HeaderView: View {
    let model: HeadroomModel
    let snapshot: MemorySnapshot
    let breakdown: MemoryBreakdown

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Headroom for apps")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle()
                    .fill(model.status.color)
                    .frame(width: 12, height: 12)
                    .accessibilityHidden(true)
                Text(ByteFormat.gigabytes(breakdown.displayedHeadroom))
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text("of \(ByteFormat.gigabytes(breakdown.total, decimals: 0))")
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(ByteFormat.gigabytes(breakdown.displayedHeadroom)) headroom of \(ByteFormat.gigabytes(breakdown.total, decimals: 0)), \(model.status.accessibilityName)")

            Text(statusLine)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var statusLine: String {
        var parts = ["Memory pressure: \(snapshot.pressure.label)"]
        if model.swapGrowing { parts.append("swap is growing") }
        parts.append("\(ByteFormat.gigabytes(breakdown.safetyBuffer)) buffer held back")
        return parts.joined(separator: " · ")
    }
}

// MARK: - What to do

private struct AdviceSection: View {
    let tips: [AdviceTip]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What to do").font(.headline)
            ForEach(tips) { tip in
                AdviceRow(tip: tip)
            }
        }
    }
}

private struct AdviceRow: View {
    let tip: AdviceTip
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .frame(width: 16)
                .accessibilityLabel(severityName)
            VStack(alignment: .leading, spacing: 3) {
                Text(tip.title)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(tip.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let command = tip.command {
                    HStack(spacing: 6) {
                        Text(command)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(command, forType: .string)
                            copied = true
                        } label: {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .help("Copy command")
                        .accessibilityLabel(copied ? "Copied" : "Copy command \(command)")
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 4))
                    if copied {
                        Text("Copied. Click Open Terminal below, paste with ⌘V, then press Return.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var symbol: String {
        switch tip.severity {
        case .urgent: "exclamationmark.triangle.fill"
        case .suggestion: "lightbulb.fill"
        case .info: "info.circle.fill"
        case .ok: "checkmark.circle.fill"
        }
    }

    private var color: Color {
        switch tip.severity {
        case .urgent: .red
        case .suggestion: .yellow
        case .info: .blue
        case .ok: .green
        }
    }

    private var severityName: String {
        switch tip.severity {
        case .urgent: "Urgent"
        case .suggestion: "Suggestion"
        case .info: "Info"
        case .ok: "All clear"
        }
    }
}

// MARK: - Local LLMs

private struct LLMSection: View {
    let entries: [LLMEntry]
    let hasScanned: Bool

    #if RAMRAIDER_APP_STORE
    private static let emptyMessage = "No loaded models reported by Ollama or LM Studio. Start a local server and load a model to see it here."
    #else
    private static let emptyMessage = "No local LLM detected. Checked the Ollama and LM Studio APIs and the process names in Settings."
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Local LLMs").font(.headline)
            if !hasScanned {
                Text("Scanning…").font(.caption).foregroundStyle(.secondary)
            } else if entries.isEmpty {
                Text(Self.emptyMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(entries) { entry in
                    LLMRow(entry: entry)
                }
            }
        }
    }
}

private struct LLMRow: View {
    let entry: LLMEntry

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(secondaryLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if let expiresAt = entry.expiresAt {
                    UnloadText(expiresAt: expiresAt)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(entry.memoryKnown ? ByteFormat.adaptive(entry.bytes) : "size unknown")
                .monospacedDigit()
                .foregroundStyle(entry.memoryKnown ? .primary : .secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var secondaryLine: String {
        [entry.sourceLabel, entry.detail].compactMap { $0 }.joined(separator: " · ")
    }
}

/// "Unloads in 4 min, 12 sec" — refreshes itself every second.
private struct UnloadText: View {
    let expiresAt: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = expiresAt.timeIntervalSince(context.date)
            if remaining > 365 * 24 * 3600 {
                Text("Stays loaded (keep_alive)")
            } else if remaining <= 0 {
                Text("Unloading")
            } else {
                Text("Unloads in \(Duration.seconds(remaining.rounded()).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated)))")
            }
        }
    }
}

// MARK: - Top apps

private struct TopAppsSection: View {
    let apps: [AppGroup]
    let unreadable: Int
    let hasScanned: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Top apps").font(.headline)
            if !hasScanned {
                Text("Scanning…").font(.caption).foregroundStyle(.secondary)
            } else if apps.isEmpty {
                Text("No readable processes.").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(apps) { app in
                    HStack(spacing: 6) {
                        AppIcon(bundlePath: app.bundlePath)
                        Text(app.name).lineLimit(1).truncationMode(.tail)
                        if app.processCount > 1 {
                            Text("\(app.processCount)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("\(app.processCount) processes")
                        }
                        Spacer()
                        Text(ByteFormat.adaptive(app.bytes)).monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                }
                if unreadable > 0 {
                    Text("\(unreadable) system processes can't be read without root and aren't listed.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct AppIcon: View {
    let bundlePath: String?

    var body: some View {
        Group {
            if let bundlePath {
                Image(nsImage: AppIconCache.shared.icon(for: bundlePath))
                    .resizable()
            } else {
                Image(systemName: "gearshape")
                    .resizable()
                    .foregroundStyle(.secondary)
                    .padding(1)
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

@MainActor
final class AppIconCache {
    static let shared = AppIconCache()
    private var cache: [String: NSImage] = [:]

    func icon(for bundlePath: String) -> NSImage {
        if let icon = cache[bundlePath] { return icon }
        let icon = NSWorkspace.shared.icon(forFile: bundlePath)
        cache[bundlePath] = icon
        return icon
    }
}

// MARK: - Footer

private struct FooterInfo: View {
    let snapshot: MemorySnapshot

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 3) {
            GridRow {
                Text("Swap used").foregroundStyle(.secondary)
                Text(swapText).monospacedDigit()
            }
            GridRow {
                Text("GPU memory cap").foregroundStyle(.secondary)
                Text(gpuCapText).monospacedDigit()
            }
        }
        .font(.caption)
    }

    private var swapText: String {
        snapshot.swapTotalBytes == 0
            ? "None"
            : "\(ByteFormat.gigabytes(snapshot.swapUsedBytes, decimals: 2)) of \(ByteFormat.gigabytes(snapshot.swapTotalBytes))"
    }

    private var gpuCapText: String {
        switch snapshot.gpuWiredLimitMB {
        case nil: "Not available"
        case 0?: "default (~75% of RAM)"
        case let mb?: "\(ByteFormat.gigabytes(mb * ByteFormat.mebibyte)) (iogpu.wired_limit_mb)"
        }
    }
}
