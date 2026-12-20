import AppKit
import SwiftUI

/// "Connect AI Assistants" window: how to load the bundled MCP server into Claude Code,
/// Claude Desktop, Codex or ChatGPT, then how to turn it on and what to ask.
struct MCPHelpView: View {
    static let windowID = "mcp-help"

    private let guide: MCPSetupGuide
    private let serverExists: Bool
    @State private var client: MCPSetupGuide.Client
    @State private var testResult: String?
    @State private var testing = false
    @State private var reportStatus: String?
    @State private var copyingReport = false

    init(serverURL: URL = MCPSetupGuide.bundledServerURL, client: MCPSetupGuide.Client = .claudeCode) {
        guide = MCPSetupGuide(serverPath: serverURL.path)
        serverExists = FileManager.default.isExecutableFile(atPath: serverURL.path)
        _client = State(initialValue: client)
    }

    var body: some View {
        ScrollView {
            content.padding(20)
        }
        .frame(width: 560, height: 680)
    }

    /// The scrollable body, also rendered on its own by `--render-snapshot`.
    var content: some View {
        VStack(alignment: .leading, spacing: 18) {
            intro
            serverBox
            Picker("AI app", selection: $client) {
                ForEach(MCPSetupGuide.Client.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)

            let section = guide.section(for: client)
            StepGroup(number: 1, title: "Load it",
                      subtitle: client == .chatGPT ? "ChatGPT works differently: it gets a copied report."
                                                   : "One-time setup: tell \(client.name) where the server is.",
                      steps: section.load)
            if client == .chatGPT { reportButton }
            StepGroup(number: 2, title: client == .chatGPT ? "Use it" : "Turn it on",
                      subtitle: client == .chatGPT ? "Hand the report to ChatGPT." : "Restart, then check \(client.name) sees it.",
                      steps: section.activate)
            if !section.prompts.isEmpty {
                PromptGroup(prompts: section.prompts)
            }
            if let note = section.note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .frame(width: 520, alignment: .leading)
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Connect AI Assistants")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text("RamRaider includes an MCP server, ramraider-mcp. Once it's loaded, Claude or Codex can look at your Mac's memory, CPU, heat, disk, AI apps and local LLMs, and tell you why it's slow and what to do. It only reads; it never changes anything.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var serverBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(serverExists ? "Server found" : "Server missing",
                  systemImage: serverExists ? "checkmark.circle.fill" : "xmark.octagon.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(serverExists ? .green : .red)
            CopyableText(text: guide.serverPath, label: "Copy path")
            if !serverExists {
                Text("This copy of RamRaider doesn't contain ramraider-mcp. Rebuild the app with the RamRaider scheme.")
                    .font(.caption).foregroundStyle(.red)
            } else if !guide.isInstalledInApplications {
                Text("RamRaider isn't in /Applications. If you move it later, this path changes and you'll need to load the server again with the new path.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(testing ? "Testing…" : "Test Server") { Task { await testServer() } }
                    .disabled(!serverExists || testing)
                if let testResult {
                    Text(testResult).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    private var reportButton: some View {
        HStack {
            Button(copyingReport ? "Sampling…" : "Copy Diagnostic Report") { Task { await copyReport() } }
                .disabled(!serverExists || copyingReport)
                .buttonStyle(.borderedProminent)
            if let reportStatus {
                Text(reportStatus).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func testServer() async {
        testing = true
        defer { testing = false }
        let result = await ServerRunner.run(guide.serverPath, arguments: ["--version"])
        testResult = result.succeeded
            ? "Works: \(result.output.trimmingCharacters(in: .whitespacesAndNewlines))"
            : "Didn't run: \(result.output.isEmpty ? "exit \(result.status)" : result.output)"
    }

    private func copyReport() async {
        copyingReport = true
        defer { copyingReport = false }
        let result = await ServerRunner.run(guide.serverPath, arguments: ["--diagnose"])
        guard result.succeeded, !result.output.isEmpty else {
            reportStatus = "Couldn't make the report (exit \(result.status))."
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(result.output, forType: .string)
        reportStatus = "Copied. Paste it into ChatGPT."
    }
}

// MARK: - Pieces

private struct StepGroup: View {
    let number: Int
    let title: String
    let subtitle: String
    let steps: [MCPSetupGuide.Step]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GroupHeader(number: number, title: title, subtitle: subtitle)
            ForEach(steps) { step in
                VStack(alignment: .leading, spacing: 4) {
                    Text(step.title).font(.subheadline.weight(.semibold))
                    Text(step.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let text = step.copyText {
                        CopyableText(text: text, label: step.copyLabel)
                    }
                }
                .padding(.leading, 30)
            }
        }
    }
}

private struct PromptGroup: View {
    let prompts: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GroupHeader(number: 3, title: "What to ask", subtitle: "Paste one of these into a new chat.")
            ForEach(prompts, id: \.self) { prompt in
                CopyableText(text: prompt, label: "Copy question", monospaced: false)
                    .padding(.leading, 30)
            }
        }
    }
}

private struct GroupHeader: View {
    let number: Int
    let title: String
    let subtitle: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.callout.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.accentColor))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(number): \(title). \(subtitle)")
        .accessibilityAddTraits(.isHeader)
    }
}

/// Selectable text with a copy button; multi-line snippets stay readable.
private struct CopyableText: View {
    let text: String
    let label: String
    var monospaced = true
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(text)
                .font(monospaced ? .system(.callout, design: .monospaced) : .callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = true
                Task { try? await Task.sleep(for: .seconds(2)); copied = false }
            } label: {
                Label(copied ? "Copied" : label, systemImage: copied ? "checkmark" : "doc.on.doc")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help(label)
            .accessibilityLabel(copied ? "Copied" : label)
        }
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// Runs the bundled server once (for --version / --diagnose) off the main thread.
enum ServerRunner {
    struct Result: Sendable {
        var status: Int32
        var output: String
        var succeeded: Bool { status == 0 }
    }

    static func run(_ path: String, arguments: [String]) async -> Result {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            let stdout = Pipe()
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                return Result(status: -1, output: error.localizedDescription)
            }
            // Read before waiting so a large report can't fill the pipe and stall the child.
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return Result(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
        }.value
    }
}
