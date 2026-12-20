import Foundation

/// The built-in "Connect AI Assistants" help: how to load `ramraider-mcp` into each AI app and
/// how to switch it on and use it afterwards. Pure: the commands are built from the server's
/// real path, so what the user copies works as-is. Unit-tested.
struct MCPSetupGuide: Sendable, Equatable {
    enum Client: String, CaseIterable, Identifiable, Sendable {
        case claudeCode, claudeDesktop, codex, chatGPT
        var id: String { rawValue }

        var name: String {
            switch self {
            case .claudeCode: "Claude Code"
            case .claudeDesktop: "Claude Desktop"
            case .codex: "Codex"
            case .chatGPT: "ChatGPT"
            }
        }
    }

    struct Step: Sendable, Equatable, Identifiable {
        var id: String { title }
        var title: String
        var detail: String
        /// Text to copy: a terminal command, a config snippet or a prompt.
        var copyText: String?
        var copyLabel: String = "Copy"
    }

    struct Section: Sendable, Equatable {
        /// "Load it": one-time setup that tells the AI app where the server is.
        var load: [Step]
        /// "Turn it on": restart and check that the app sees the server.
        var activate: [Step]
        /// Ready-to-paste things to ask once it's on.
        var prompts: [String]
        var note: String?
    }

    static let serverName = "ramraider"

    let serverPath: String

    /// Moving or renaming the app changes this path and breaks a saved setup.
    var isInstalledInApplications: Bool { serverPath.hasPrefix("/Applications/") }

    static let prompts = [
        "Why is my Mac slow right now? Use the ramraider tools.",
        "Use ramraider to check whether Claude, ChatGPT or their MCP servers are slowing my Mac down.",
        "Use ramraider: what's using the most memory and CPU, and what should I quit?",
        "Use ramraider to check if my local LLM is loaded well and fits on the GPU.",
    ]

    func section(for client: Client) -> Section {
        switch client {
        case .claudeCode:
            Section(
                load: [
                    Step(title: "Add the server",
                         detail: "Run this once in Terminal. It adds ramraider to Claude Code for all your projects.",
                         copyText: claudeCodeCommand, copyLabel: "Copy command"),
                ],
                activate: [
                    Step(title: "Start a new Claude Code session",
                         detail: "Claude Code loads MCP servers when a session starts, so sessions that were already open don't see it. Quit them and run claude again."),
                    Step(title: "Check that it's connected",
                         detail: "Type /mcp inside Claude Code, or run this in Terminal. ramraider should show ✔ Connected.",
                         copyText: "claude mcp get \(Self.serverName)", copyLabel: "Copy command"),
                    Step(title: "Ask about your Mac",
                         detail: "Say “use ramraider” the first time so Claude picks these tools. Allow the tool when Claude Code asks; it only reads."),
                ],
                prompts: Self.prompts,
                note: "To remove it later: claude mcp remove \(Self.serverName) -s user"
            )
        case .claudeDesktop:
            Section(
                load: [
                    Step(title: "Open the config file",
                         detail: "In Claude Desktop, open Settings › Developer › Edit Config. That opens claude_desktop_config.json."),
                    Step(title: "Add ramraider",
                         detail: "Paste this in. If the file already has an \"mcpServers\" section, add only the \"ramraider\" entry inside it, then save.",
                         copyText: claudeDesktopJSON, copyLabel: "Copy JSON"),
                ],
                activate: [
                    Step(title: "Quit and reopen Claude Desktop",
                         detail: "Use Claude › Quit (⌘Q); closing the window isn't enough. Claude reads the config only at launch."),
                    Step(title: "Check that it's running",
                         detail: "Settings › Developer should list ramraider as running. If it shows an error, check the path in the config matches the one at the top of this window."),
                    Step(title: "Ask about your Mac",
                         detail: "Start a new chat and ask one of the questions below. Approve the ramraider tool when Claude asks."),
                ],
                prompts: Self.prompts,
                note: nil
            )
        case .codex:
            Section(
                load: [
                    Step(title: "Add the server",
                         detail: "Run this once in Terminal.",
                         copyText: codexCommand, copyLabel: "Copy command"),
                    Step(title: "Or edit the config by hand",
                         detail: "Add this to ~/.codex/config.toml instead.",
                         copyText: codexTOML, copyLabel: "Copy TOML"),
                ],
                activate: [
                    Step(title: "Start a new Codex session",
                         detail: "Codex loads MCP servers when a session starts."),
                    Step(title: "Check that it's connected",
                         detail: "Type /mcp inside Codex; ramraider should be listed with its five tools."),
                    Step(title: "Ask about your Mac",
                         detail: "Ask one of the questions below and approve the tool call."),
                ],
                prompts: Self.prompts,
                note: nil
            )
        case .chatGPT:
            Section(
                load: [
                    Step(title: "ChatGPT can't load it directly",
                         detail: "ChatGPT connects only to MCP servers on the internet. ramraider runs on your Mac and opens no network port, so there's nothing for ChatGPT to load. That keeps your process list private."),
                    Step(title: "Copy a report instead",
                         detail: "Click Copy Diagnostic Report below (it takes a few seconds to sample CPU), or run this in Terminal.",
                         copyText: "\(Self.shellQuoted(serverPath)) --diagnose | pbcopy", copyLabel: "Copy command"),
                ],
                activate: [
                    Step(title: "Paste it into ChatGPT",
                         detail: "Start a chat, paste the report, and ask the question below.",
                         copyText: "Here's a diagnostic report from my Mac. Why is it slow, and what should I do first?",
                         copyLabel: "Copy question"),
                    Step(title: "Want live tools?",
                         detail: "Use Codex, OpenAI's agent: it can load ramraider like Claude does."),
                ],
                prompts: [],
                note: "The report contains app names and numbers only: no file paths, process IDs or your user name."
            )
        }
    }

    // MARK: - Commands and snippets

    var claudeCodeCommand: String {
        "claude mcp add --scope user \(Self.serverName) -- \(Self.shellQuoted(serverPath))"
    }

    var codexCommand: String {
        "codex mcp add \(Self.serverName) -- \(Self.shellQuoted(serverPath))"
    }

    var claudeDesktopJSON: String {
        let object: [String: Any] = ["mcpServers": [Self.serverName: ["command": serverPath]]]
        guard let data = try? JSONSerialization.data(withJSONObject: object,
                                                     options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }

    var codexTOML: String {
        let escaped = serverPath.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "[mcp_servers.\(Self.serverName)]\ncommand = \"\(escaped)\""
    }

    /// Single-quotes a path for zsh/bash when it has anything beyond safe characters.
    static func shellQuoted(_ value: String) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-+")
        if !value.isEmpty, value.unicodeScalars.allSatisfy(safe.contains) { return value }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

extension MCPSetupGuide {
    /// The server bundled next to the app's own executable.
    static var bundledServerURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/ramraider-mcp")
    }
}
