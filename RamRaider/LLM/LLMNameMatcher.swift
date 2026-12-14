import Foundation

/// Decides whether a process is a local LLM runtime, using a user-editable list of names.
///
/// A pattern matches a token (process name, app name, or for Python an argument's last path
/// component) when the token equals the pattern, or starts with the pattern followed by a
/// non-alphanumeric character. All comparisons ignore case. So `ollama` matches `ollama` and
/// `ollama_llama_server`, `mlx_lm` matches `mlx_lm.server`, but `lms` does not match `lmsd`.
struct LLMNameMatcher: Sendable, Equatable {
    static let defaultPatterns = [
        "ollama",
        "ollama_llama_server",
        "llama-server",
        "llama-cli",
        "LM Studio",
        "lms",
        "mlx_lm",
        "mlx",
        "Jan",
        "GPT4All",
        "koboldcpp",
    ]

    let patterns: [String]

    init(patterns: [String] = LLMNameMatcher.defaultPatterns) {
        self.patterns = patterns
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    /// Returns the matching pattern (lowercased), or nil.
    func match(_ process: ProcessSample) -> String? {
        var tokens = [process.name, process.groupName]
        if ProcessScanner.isInterpreter(process.name) || ProcessScanner.isInterpreter(process.groupName) {
            // `python -m mlx_lm.server` or `/…/bin/mlx_lm.server` run as a script.
            tokens += process.arguments.dropFirst().map { ($0 as NSString).lastPathComponent }
        }
        let lowered = tokens.map { $0.lowercased() }
        return patterns.first { pattern in
            lowered.contains { Self.token($0, matches: pattern) }
        }
    }

    static func token(_ token: String, matches pattern: String) -> Bool {
        guard !pattern.isEmpty, token.hasPrefix(pattern) else { return false }
        guard token.count > pattern.count else { return true }
        let next = token[token.index(token.startIndex, offsetBy: pattern.count)]
        return !(next.isLetter || next.isNumber)
    }
}
