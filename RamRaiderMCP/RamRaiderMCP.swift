import Foundation

/// Entry point for `ramraider-mcp`.
///
///     ramraider-mcp              Run as an MCP server on stdio (what MCP clients launch).
///     ramraider-mcp --diagnose   Print one diagnostic report as JSON and exit (for humans).
///     ramraider-mcp --version    Print the version.
@main
struct RamRaiderMCP {
    static func main() async {
        let arguments = CommandLine.arguments.dropFirst()
        if arguments.contains("--version") {
            print("ramraider-mcp \(MCPServer.serverVersion)")
            return
        }
        if arguments.contains("--diagnose") {
            let report = await DiagnosticsCollector().collect()
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            if let data = try? encoder.encode(report), let json = String(data: data, encoding: .utf8) {
                print(json)
            }
            return
        }
        await MCPServer().run()
    }
}
