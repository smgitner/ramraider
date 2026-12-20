import Foundation

/// A model reported by Ollama's `GET /api/ps`.
struct OllamaModel: Sendable, Equatable {
    var name: String
    var sizeBytes: Int
    var vramBytes: Int
    var expiresAt: Date?
}

/// A model reported by LM Studio's `GET /api/v0/models`. LM Studio does not report memory use.
struct LMStudioModel: Sendable, Equatable {
    var id: String
    var isLoaded: Bool
    var quantization: String?
}

enum LLMAPIParser {
    private struct OllamaPS: Decodable {
        struct Model: Decodable {
            var name: String
            var size: Int?
            var size_vram: Int?
            var expires_at: String?
        }
        var models: [Model]?
    }

    private struct LMStudioList: Decodable {
        struct Entry: Decodable {
            var id: String
            var state: String?
            var quantization: String?
        }
        var data: [Entry]?
    }

    static func parseOllama(_ data: Data) throws -> [OllamaModel] {
        let response = try JSONDecoder().decode(OllamaPS.self, from: data)
        return (response.models ?? []).map { model in
            OllamaModel(
                name: model.name,
                sizeBytes: model.size ?? 0,
                vramBytes: model.size_vram ?? 0,
                expiresAt: model.expires_at.flatMap(parseDate)
            )
        }
    }

    static func parseLMStudio(_ data: Data) throws -> [LMStudioModel] {
        let response = try JSONDecoder().decode(LMStudioList.self, from: data)
        return (response.data ?? []).map { entry in
            LMStudioModel(id: entry.id, isLoaded: entry.state == "loaded", quantization: entry.quantization)
        }
    }

    /// Ollama writes RFC 3339 with nanoseconds and a zone offset,
    /// e.g. `2024-06-04T14:38:31.83753-07:00`.
    static func parseDate(_ string: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: string) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: string) { return date }
        // ISO8601DateFormatter rejects more than 3 fractional digits on some systems; trim them.
        if let dot = string.firstIndex(of: "."),
           let zone = string[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) {
            let digits = string[string.index(after: dot)..<zone].prefix(3)
            return withFraction.date(from: String(string[..<dot]) + "." + digits + String(string[zone...]))
        }
        return nil
    }
}

/// Polls local LLM servers with short timeouts. A server that isn't running returns nil quickly
/// (connection refused) and is never reported as an error.
final class LLMAPIClient: Sendable {
    static let ollamaURL = URL(string: "http://127.0.0.1:11434/api/ps")!
    static let lmStudioURL = URL(string: "http://127.0.0.1:1234/api/v0/models")!

    private let session: URLSession

    init(timeout: TimeInterval = 0.5) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpMaximumConnectionsPerHost = 1
        #if RAMRAIDER_APP_STORE
        session = URLSession(configuration: configuration, delegate: LocalAPIDelegate(), delegateQueue: nil)
        #else
        session = URLSession(configuration: configuration)
        #endif
    }

    /// nil = Ollama not reachable; [] = reachable with nothing loaded.
    func fetchOllama() async -> [OllamaModel]? {
        guard let data = await get(Self.ollamaURL) else { return nil }
        return try? LLMAPIParser.parseOllama(data)
    }

    /// nil = LM Studio's server not reachable.
    func fetchLMStudio() async -> [LMStudioModel]? {
        guard let data = await get(Self.lmStudioURL) else { return nil }
        return try? LLMAPIParser.parseLMStudio(data)
    }

    private func get(_ url: URL) async -> Data? {
        do {
            let (data, response) = try await session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return data
        } catch {
            return nil
        }
    }
}

#if RAMRAIDER_APP_STORE
/// Keep model requests on the two configured loopback endpoints even if a server redirects.
private final class LocalAPIDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
#endif
