import Foundation
import Testing
@testable import RamRaider

@Suite("MCP setup guide")
struct MCPSetupGuideTests {
    private let installed = MCPSetupGuide(serverPath: "/Applications/RamRaider.app/Contents/MacOS/ramraider-mcp")
    private let spaced = MCPSetupGuide(serverPath: "/Users/test/My Apps/RamRaider's.app/Contents/MacOS/ramraider-mcp")

    @Test func everyClientHasLoadAndActivateSteps() {
        for client in MCPSetupGuide.Client.allCases {
            let section = installed.section(for: client)
            #expect(!section.load.isEmpty, "\(client.name) needs load steps")
            #expect(!section.activate.isEmpty, "\(client.name) needs activate steps")
            #expect(Set(section.load.map(\.id)).count == section.load.count)
            #expect(Set(section.activate.map(\.id)).count == section.activate.count)
        }
    }

    @Test func liveClientsOfferPromptsThatNameTheServer() {
        for client in [MCPSetupGuide.Client.claudeCode, .claudeDesktop, .codex] {
            let prompts = installed.section(for: client).prompts
            #expect(!prompts.isEmpty)
            #expect(prompts.allSatisfy { $0.contains("ramraider") })
        }
        #expect(installed.section(for: .chatGPT).prompts.isEmpty)
    }

    @Test func plainPathIsNotQuoted() {
        #expect(installed.claudeCodeCommand
            == "claude mcp add --scope user ramraider -- /Applications/RamRaider.app/Contents/MacOS/ramraider-mcp")
        #expect(installed.codexCommand == "codex mcp add ramraider -- /Applications/RamRaider.app/Contents/MacOS/ramraider-mcp")
        #expect(installed.isInstalledInApplications)
    }

    @Test func pathWithSpacesAndQuotesIsShellSafe() {
        #expect(MCPSetupGuide.shellQuoted("/a b/it's") == "'/a b/it'\\''s'")
        #expect(spaced.claudeCodeCommand.hasSuffix("-- '/Users/test/My Apps/RamRaider'\\''s.app/Contents/MacOS/ramraider-mcp'"))
        #expect(!spaced.isInstalledInApplications)
    }

    @Test func claudeDesktopJSONParsesToTheRealPath() throws {
        for guide in [installed, spaced] {
            let data = Data(guide.claudeDesktopJSON.utf8)
            let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let servers = try #require(object["mcpServers"] as? [String: Any])
            let entry = try #require(servers["ramraider"] as? [String: Any])
            #expect(entry["command"] as? String == guide.serverPath)
        }
        #expect(!installed.claudeDesktopJSON.contains("\\/"))   // slashes stay readable
    }

    @Test func codexTOMLEscapesQuotes() {
        #expect(installed.codexTOML == "[mcp_servers.ramraider]\ncommand = \"/Applications/RamRaider.app/Contents/MacOS/ramraider-mcp\"")
        let odd = MCPSetupGuide(serverPath: #"/x/"q"\y"#)
        #expect(odd.codexTOML.hasSuffix(#"command = "/x/\"q\"\\y""#))
    }

    @Test func chatGPTStepsUseTheDiagnoseFlag() {
        let copy = installed.section(for: .chatGPT).load.compactMap(\.copyText)
        #expect(copy == ["/Applications/RamRaider.app/Contents/MacOS/ramraider-mcp --diagnose | pbcopy"])
    }
}
