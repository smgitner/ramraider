import Foundation

/// A minimal Model Context Protocol server over stdio (newline-delimited JSON-RPC 2.0).
/// Implements `initialize`, `ping`, `tools/list` and `tools/call`; every tool is read-only.
/// Logs go to stderr only: stdout carries protocol messages exclusively.
final class MCPServer {
    static let serverVersion = "1.2.0"
    static let supportedProtocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    private let collector: DiagnosticsCollector
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        return encoder
    }()

    init(collector: DiagnosticsCollector = DiagnosticsCollector()) {
        self.collector = collector
    }

    // MARK: - Loop

    func run() async {
        log("ramraider-mcp \(Self.serverVersion) ready on stdio")
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if let response = await handle(line: trimmed) {
                send(response)
            }
        }
        log("stdin closed; exiting")
    }

    /// Handles one JSON-RPC message; returns nil for notifications.
    func handle(line: String) async -> [String: Any]? {
        guard let data = line.data(using: .utf8),
              let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return errorResponse(id: NSNull(), code: -32700, message: "Parse error")
        }
        guard let method = message["method"] as? String else {
            // A response from the client (we never send requests) — ignore.
            return nil
        }
        let id = message["id"]
        let params = message["params"] as? [String: Any] ?? [:]
        guard let id else { return nil }   // notification, e.g. notifications/initialized

        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String
            let version = requested.flatMap { Self.supportedProtocolVersions.contains($0) ? $0 : nil }
                ?? Self.supportedProtocolVersions[0]
            return result(id: id, [
                "protocolVersion": version,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "ramraider", "title": "RamRaider Mac Speed Diagnostics", "version": Self.serverVersion],
                "instructions": Self.instructions,
            ])
        case "ping":
            return result(id: id, [:])
        case "tools/list":
            return result(id: id, ["tools": Self.tools])
        case "tools/call":
            guard let name = params["name"] as? String else {
                return errorResponse(id: id, code: -32602, message: "Missing tool name")
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            return result(id: id, await callTool(name: name, arguments: arguments))
        default:
            return errorResponse(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    // MARK: - Tools

    private func callTool(name: String, arguments: [String: Any]) async -> [String: Any] {
        let seconds = (arguments["sample_seconds"] as? NSNumber)?.doubleValue ?? 2
        let limit = min(max((arguments["limit"] as? NSNumber)?.intValue ?? 10, 1), 25)
        log("tools/call \(name)")

        switch name {
        case "diagnose_mac_speed":
            let report = await collector.collect(sampleSeconds: seconds)
            return toolResult(summary: report.summary, payload: report)

        case "get_memory_status":
            let report = await collector.collect(sampleSeconds: 0.5)
            struct Payload: Encodable { var memory: MemorySection; var findings: [Finding]; var notes: [String] }
            let memoryFindings = report.findings.filter { $0.area == .memory }
            let m = report.memory
            return toolResult(
                summary: "Headroom \(m.headroomGb) GB of \(m.totalGb) GB; pressure \(m.pressure); swap \(m.swapUsedGb) GB.",
                payload: Payload(memory: m, findings: memoryFindings, notes: report.notes)
            )

        case "get_top_processes":
            let sortBy = (arguments["sort_by"] as? String) == "cpu" ? "cpu" : "memory"
            let report = await collector.collect(sampleSeconds: seconds, topLimit: limit)
            struct Payload: Encodable { var sortBy: String; var processes: [ProcessGroupUsage]; var cpu: CPUSection; var notes: [String] }
            let list = sortBy == "cpu" ? report.topByCpu : report.topByMemory
            let top = list.first.map { "\($0.name) (\(sortBy == "cpu" ? "\($0.cpuPercent)% CPU" : "\($0.memoryGb) GB"))" } ?? "none"
            return toolResult(
                summary: "Top \(list.count) apps by \(sortBy); largest: \(top). CPU \(report.cpu.busyPercent)% busy overall.",
                payload: Payload(sortBy: sortBy, processes: list, cpu: report.cpu, notes: report.notes)
            )

        case "get_ai_apps":
            let report = await collector.collect(sampleSeconds: seconds)
            struct Payload: Encodable { var aiApps: [AIAppUsage]; var findings: [Finding]; var memory: MemorySection; var notes: [String] }
            let related = report.findings.filter { $0.area == .aiApps || $0.severity == .ok }
            let names = report.aiApps.map { "\($0.name) \($0.memoryGb) GB / \($0.cpuPercent)% CPU" }
            return toolResult(
                summary: names.isEmpty ? "No AI apps running." : "AI apps: " + names.joined(separator: "; "),
                payload: Payload(aiApps: report.aiApps, findings: related, memory: report.memory, notes: report.notes)
            )

        case "get_local_llms":
            let report = await collector.collect(sampleSeconds: 0.5)
            struct Payload: Encodable { var localLlms: [LLMInfo]; var advice: [AdviceInfo]; var memory: MemorySection }
            let names = report.localLlms.map { "\($0.name) \($0.memoryGb) GB (\($0.source))" }
            return toolResult(
                summary: names.isEmpty ? "No local LLM loaded. Headroom \(report.memory.headroomGb) GB." : "Loaded: " + names.joined(separator: "; "),
                payload: Payload(localLlms: report.localLlms, advice: report.advice, memory: report.memory)
            )

        default:
            return ["isError": true, "content": [["type": "text", "text": "Unknown tool: \(name)"]]]
        }
    }

    private func toolResult(summary: String, payload: some Encodable) -> [String: Any] {
        guard let data = try? encoder.encode(payload),
              let json = String(data: data, encoding: .utf8) else {
            return ["isError": true, "content": [["type": "text", "text": "Failed to encode result"]]]
        }
        var result: [String: Any] = ["content": [["type": "text", "text": summary + "\n\n" + json]]]
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            result["structuredContent"] = object
        }
        return result
    }

    // MARK: - JSON-RPC plumbing

    private func result(id: Any, _ result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private func errorResponse(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    private func send(_ message: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]) else {
            log("failed to serialise response")
            return
        }
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }

    private func log(_ text: String) {
        FileHandle.standardError.write(Data("[ramraider-mcp] \(text)\n".utf8))
    }

    // MARK: - Tool catalogue

    static let instructions = """
    RamRaider diagnoses why a Mac (Apple Silicon) feels slow, especially while using Claude, ChatGPT or a local LLM. \
    Start with diagnose_mac_speed: it samples CPU for a couple of seconds and returns ranked findings with suggestions. \
    All tools are read-only and only report app names and numbers (no file paths or command lines). \
    If no local bottleneck is found, slowness in Claude/ChatGPT is likely network- or service-side.
    """

    nonisolated(unsafe) private static let readOnly: [String: Any] = [
        "readOnlyHint": true, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false,
    ]

    nonisolated(unsafe) private static let sampleSecondsSchema: [String: Any] = [
        "type": "number", "minimum": 0.5, "maximum": 10, "default": 2,
        "description": "How long to sample CPU usage, in seconds.",
    ]

    nonisolated(unsafe) static let tools: [[String: Any]] = [
        [
            "name": "diagnose_mac_speed",
            "title": "Diagnose Mac speed",
            "description": "Full check of why the Mac may be slow: memory pressure, headroom and swap growth, CPU load and the apps using it, thermal throttling, Low Power Mode, disk space, uptime, Claude/ChatGPT/Codex/Cursor app usage including their MCP-server child processes, and loaded local LLMs (Ollama, LM Studio, MLX, llama.cpp). Returns ranked findings with suggestions. Use this first.",
            "inputSchema": ["type": "object", "properties": ["sample_seconds": sampleSecondsSchema], "additionalProperties": false],
            "annotations": readOnly,
        ],
        [
            "name": "get_memory_status",
            "title": "Memory status",
            "description": "Memory headroom for apps (total − used − safety buffer), Activity Monitor-style breakdown (app, wired, compressed, cached), memory pressure, swap and the GPU wired-memory limit.",
            "inputSchema": ["type": "object", "properties": [:] as [String: Any], "additionalProperties": false],
            "annotations": readOnly,
        ],
        [
            "name": "get_top_processes",
            "title": "Top apps by memory or CPU",
            "description": "The biggest apps by memory footprint or CPU use, with helper processes grouped under their app (e.g. all Chrome helpers count as Google Chrome). CPU is % of one core.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "sort_by": ["type": "string", "enum": ["memory", "cpu"], "default": "memory"],
                    "limit": ["type": "integer", "minimum": 1, "maximum": 25, "default": 10],
                    "sample_seconds": sampleSecondsSchema,
                ],
                "additionalProperties": false,
            ],
            "annotations": readOnly,
        ],
        [
            "name": "get_ai_apps",
            "title": "AI app resource use",
            "description": "Memory and CPU of Claude, ChatGPT, Codex, Cursor, Windsurf, Perplexity, Copilot and Gemini apps/CLIs, plus the processes each one started (MCP servers, tools, shells), with findings if any of them are heavy.",
            "inputSchema": ["type": "object", "properties": ["sample_seconds": sampleSecondsSchema], "additionalProperties": false],
            "annotations": readOnly,
        ],
        [
            "name": "get_local_llms",
            "title": "Local LLMs",
            "description": "Loaded local models from the Ollama and LM Studio APIs (or detected runtime processes), their memory and GPU share, time until Ollama unloads them, and advice for running them efficiently.",
            "inputSchema": ["type": "object", "properties": [:] as [String: Any], "additionalProperties": false],
            "annotations": readOnly,
        ],
    ]
}
