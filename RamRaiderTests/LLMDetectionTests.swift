import Foundation
import Testing
@testable import RamRaider

private let GiB = ByteFormat.gibibyte

private func process(
    _ name: String,
    path: String? = nil,
    footprint: Int = 1 * ByteFormat.gibibyte,
    arguments: [String] = [],
    pid: Int32 = 100
) -> ProcessSample {
    let path = path ?? "/usr/local/bin/\(name)"
    let bundle = ProcessScanner.outermostAppBundle(in: path)
    return ProcessSample(
        pid: pid,
        name: name,
        path: path,
        groupName: bundle?.name ?? name,
        bundlePath: bundle?.path,
        footprint: footprint,
        arguments: arguments
    )
}

@Suite("LLM name matcher")
struct LLMNameMatcherTests {
    let matcher = LLMNameMatcher()

    @Test(arguments: [
        ("ollama", "ollama"),
        ("ollama_llama_server", "ollama"),
        ("llama-server", "llama-server"),
        ("llama-cli", "llama-cli"),
        ("lms", "lms"),
        ("koboldcpp-mac-arm64", "koboldcpp"),
        ("KoboldCpp", "koboldcpp"),
    ])
    func matchesRuntimeExecutables(name: String, expected: String) {
        #expect(matcher.match(process(name)) == expected)
    }

    @Test func matchesAppBundlesByAppName() {
        let lmStudioHelper = process("LM Studio Helper",
                                     path: "/Applications/LM Studio.app/Contents/Frameworks/LM Studio Helper.app/Contents/MacOS/LM Studio Helper")
        #expect(matcher.match(lmStudioHelper) == "lm studio")
        #expect(matcher.match(process("Jan", path: "/Applications/Jan.app/Contents/MacOS/Jan")) == "jan")
        #expect(matcher.match(process("gpt4all", path: "/Applications/gpt4all/bin/gpt4all.app/Contents/MacOS/gpt4all")) == "gpt4all")
    }

    @Test func matchesPythonRunningMLX() {
        let viaModule = process("Python", arguments: ["python3", "-m", "mlx_lm.server", "--model", "x"])
        let viaScript = process("python3.12", arguments: ["python3.12", "/opt/homebrew/bin/mlx_lm.generate", "--prompt", "hi"])
        #expect(matcher.match(viaModule) == "mlx_lm")
        #expect(matcher.match(viaScript) == "mlx_lm")
    }

    @Test func ignoresUnrelatedProcesses() {
        for name in ["Safari", "llamas", "lmsd", "janitor", "Python", "ollamaish", "WindowServer", "mlxtool"] {
            #expect(matcher.match(process(name, arguments: ["python3", "manage.py", "runserver"])) == nil, "\(name)")
        }
    }

    @Test func argumentsAreOnlyCheckedForInterpreters() {
        // A non-Python process mentioning mlx_lm in its arguments is not an LLM.
        #expect(matcher.match(process("grep", arguments: ["grep", "mlx_lm.server"])) == nil)
    }

    @Test func userPatternsAreTrimmedAndCaseInsensitive() {
        let custom = LLMNameMatcher(patterns: ["  MyRunner ", "", "\n"])
        #expect(custom.patterns == ["myrunner"])
        #expect(custom.match(process("myrunner-gpu")) == "myrunner")
        #expect(custom.match(process("ollama")) == nil)
    }

    @Test func tokenBoundaryRule() {
        #expect(LLMNameMatcher.token("mlx_lm.server", matches: "mlx_lm"))
        #expect(LLMNameMatcher.token("mlx_lm.server", matches: "mlx"))
        #expect(!LLMNameMatcher.token("mlxtool", matches: "mlx"))
        #expect(LLMNameMatcher.token("lm studio", matches: "lm studio"))
    }
}

@Suite("Process grouping")
struct ProcessGroupingTests {
    @Test func chromeHelpersGroupUnderChrome() {
        let path = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/1/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"
        let bundle = ProcessScanner.outermostAppBundle(in: path)
        #expect(bundle?.name == "Google Chrome")
        #expect(bundle?.path == "/Applications/Google Chrome.app")
    }

    @Test func plainExecutablesHaveNoBundle() {
        #expect(ProcessScanner.outermostAppBundle(in: "/opt/homebrew/bin/ollama") == nil)
    }

    @Test func groupSumsFootprints() {
        let samples = [
            process("Google Chrome", path: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", footprint: 1 * GiB, pid: 1),
            process("Google Chrome Helper", path: "/Applications/Google Chrome.app/Contents/Frameworks/X.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper", footprint: 2 * GiB, pid: 2),
            process("Finder", path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", footprint: GiB / 2, pid: 3),
        ]
        let groups = AppGroup.group(samples)
        #expect(groups.map(\.name) == ["Google Chrome", "Finder"])
        #expect(groups[0].bytes == 3 * GiB)
        #expect(groups[0].processCount == 2)
    }
}

@Suite("LLM detector")
struct LLMDetectorTests {
    let matcher = LLMNameMatcher()

    @Test func ollamaAPIReplacesOllamaProcesses() {
        let scan = ScanResult(samples: [
            process("ollama", footprint: GiB / 4, pid: 1),
            process("ollama_llama_server", footprint: 1 * GiB, pid: 2),   // under-reports mmap'd weights
            process("Safari", path: "/Applications/Safari.app/Contents/MacOS/Safari", footprint: 2 * GiB, pid: 3),
        ], unreadableCount: 7)
        let models = [OllamaModel(name: "llama3.2:latest", sizeBytes: 3 * GiB, vramBytes: 3 * GiB, expiresAt: nil)]

        let result = LLMDetector.detect(scan: scan, matcher: matcher, ollama: models, lmStudio: nil)
        #expect(result.llmEntries.count == 1)
        #expect(result.llmEntries[0].source == .ollamaAPI)
        #expect(result.llmUsage == LLMUsage(totalBytes: 3 * GiB, gpuBytes: 3 * GiB))
        // LLM processes never show up in "Top apps".
        #expect(result.topApps.map(\.name) == ["Safari"])
        #expect(result.unreadableCount == 7)
    }

    @Test func fallsBackToProcessFootprintWithoutAPI() {
        let scan = ScanResult(samples: [
            process("llama-server", footprint: 5 * GiB, pid: 1),
            process("Python", footprint: 6 * GiB, arguments: ["python", "-m", "mlx_lm.server"], pid: 2),
        ], unreadableCount: 0)
        let result = LLMDetector.detect(scan: scan, matcher: matcher, ollama: nil, lmStudio: nil)
        #expect(result.llmEntries.map(\.name) == ["Python", "llama-server"])
        #expect(result.llmEntries.allSatisfy { $0.source == .process })
        #expect(result.llmUsage == LLMUsage(totalBytes: 11 * GiB, gpuBytes: 0))
    }

    @Test func lmStudioAPIEnrichesTheLMStudioProcessGroup() {
        let base = "/Applications/LM Studio.app/Contents"
        let scan = ScanResult(samples: [
            process("LM Studio", path: "\(base)/MacOS/LM Studio", footprint: 1 * GiB, pid: 1),
            process("LM Studio Helper", path: "\(base)/Frameworks/LM Studio Helper.app/Contents/MacOS/LM Studio Helper", footprint: 7 * GiB, pid: 2),
        ], unreadableCount: 0)
        let lms = [LMStudioModel(id: "qwen2.5-7b-instruct", isLoaded: true, quantization: "Q4_K_M"),
                   LMStudioModel(id: "not-loaded-model", isLoaded: false, quantization: nil)]

        let result = LLMDetector.detect(scan: scan, matcher: matcher, ollama: nil, lmStudio: lms)
        #expect(result.llmEntries.count == 1)
        #expect(result.llmEntries[0].bytes == 8 * GiB)
        #expect(result.llmEntries[0].source == .lmStudioAPI)
        #expect(result.llmEntries[0].detail == "Loaded: qwen2.5-7b-instruct")
    }

    @Test func lmStudioModelsWithoutProcessShowUnknownSize() {
        let lms = [LMStudioModel(id: "phi-4", isLoaded: true, quantization: "Q8_0")]
        let result = LLMDetector.detect(scan: ScanResult(samples: [], unreadableCount: 0), matcher: matcher, ollama: nil, lmStudio: lms)
        #expect(result.llmEntries.count == 1)
        #expect(result.llmEntries[0].memoryKnown == false)
        #expect(result.llmUsage.totalBytes == 0)
    }
}

@Suite("API parsing")
struct APIParsingTests {
    @Test func parsesOllamaPS() throws {
        let json = """
        {"models":[{"name":"llama3.2:latest","model":"llama3.2:latest","size":3361251328,
          "digest":"abc","details":{"family":"llama"},"expires_at":"2024-06-04T14:38:31.83753-07:00",
          "size_vram":3361251328}]}
        """
        let models = try LLMAPIParser.parseOllama(Data(json.utf8))
        #expect(models.count == 1)
        #expect(models[0].name == "llama3.2:latest")
        #expect(models[0].sizeBytes == 3_361_251_328)
        #expect(models[0].vramBytes == 3_361_251_328)
        let expected = Date(timeIntervalSince1970: 1_717_537_111.837)
        #expect(abs((models[0].expiresAt ?? .distantPast).timeIntervalSince(expected)) < 0.01)
    }

    @Test func parsesEmptyOllamaPS() throws {
        #expect(try LLMAPIParser.parseOllama(Data(#"{"models":[]}"#.utf8)).isEmpty)
    }

    @Test func parsesUTCDates() {
        #expect(LLMAPIParser.parseDate("2024-06-04T21:38:31Z") == Date(timeIntervalSince1970: 1_717_537_111))
    }

    @Test func parsesLMStudioModels() throws {
        let json = """
        {"object":"list","data":[
          {"id":"qwen2.5-7b-instruct","object":"model","type":"llm","quantization":"Q4_K_M","state":"loaded"},
          {"id":"text-embedding-nomic","object":"model","type":"embeddings","state":"not-loaded"}]}
        """
        let models = try LLMAPIParser.parseLMStudio(Data(json.utf8))
        #expect(models.map(\.isLoaded) == [true, false])
        #expect(models[0].quantization == "Q4_K_M")
    }
}
