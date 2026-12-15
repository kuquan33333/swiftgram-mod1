import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum SGAIHTTPError: Error, Equatable, Sendable {
    case missingAPIKey
    case invalidEndpoint(String)
    case httpStatus(Int, String)
    case emptyResponse
    case malformedResponse(String)
    case network(String)
}

/// Dựng request + parse response thuần, tách khỏi URLSession để test Linux.
public enum SGAIHTTPRequestBuilder {
    public static func endpointURL(config: SGAIConfig) throws -> URL {
        if let custom = config.endpoint, !custom.isEmpty {
            return try normalized(custom, provider: config.provider, model: config.model)
        }
        switch config.provider {
        case .openAI:
            return URL(string: "https://api.openai.com/v1/chat/completions")!
        case .openRouter:
            return URL(string: "https://openrouter.ai/api/v1/chat/completions")!
        case .deepSeek:
            return URL(string: "https://api.deepseek.com/chat/completions")!
        case .claude:
            // Anthropic OpenAI-compatible endpoint.
            return URL(string: "https://api.anthropic.com/v1/chat/completions")!
        case .custom:
            throw SGAIHTTPError.invalidEndpoint("custom endpoint is required")
        case .gemini:
            let model = config.model.hasPrefix("models/") ? String(config.model.dropFirst("models/".count)) : config.model
            guard !model.isEmpty, let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else {
                throw SGAIHTTPError.invalidEndpoint("gemini model is required")
            }
            return url
        }
    }

    private static func normalized(_ endpoint: String, provider: SGAIProviderKind, model: String) throws -> URL {
        var value = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        if provider == .gemini {
            if !value.contains(":generateContent") {
                let cleanModel = model.hasPrefix("models/") ? String(model.dropFirst("models/".count)) : model
                value += "/models/\(cleanModel):generateContent"
            }
        } else if !value.hasSuffix("/chat/completions") {
            value += "/chat/completions"
        }
        guard let url = URL(string: value), url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(url.host ?? "")) else {
            throw SGAIHTTPError.invalidEndpoint(endpoint)
        }
        return url
    }

    public static func makeRequest(config: SGAIConfig, prompt: String, apiKey: String, timeout: TimeInterval = 60) throws -> URLRequest {
        guard !apiKey.isEmpty else { throw SGAIHTTPError.missingAPIKey }
        var request = URLRequest(url: try endpointURL(config: config), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any]
        if config.provider == .gemini {
            request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            body = [
                "contents": [["role": "user", "parts": [["text": prompt]]]],
                "generationConfig": [
                    "temperature": config.temperature,
                    "maxOutputTokens": config.maxTokens,
                ],
            ]
        } else {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            if config.provider == .openRouter {
                request.setValue("Swiftgram Muse", forHTTPHeaderField: "X-Title")
            }
            body = [
                "model": config.model,
                "messages": [["role": "user", "content": prompt]],
                "temperature": config.temperature,
                "max_tokens": config.maxTokens,
                "stream": false,
            ]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    public static func parseResponse(provider: SGAIProviderKind, data: Data, statusCode: Int) throws -> String {
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        if !(200..<300).contains(statusCode) {
            throw SGAIHTTPError.httpStatus(statusCode, providerErrorMessage(json) ?? String(data: data.prefix(300), encoding: .utf8) ?? "")
        }
        guard let json else { throw SGAIHTTPError.malformedResponse("not-json") }
        let text: String?
        if provider == .gemini {
            let candidates = json["candidates"] as? [[String: Any]]
            let parts = (candidates?.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]]
            text = parts?.compactMap { $0["text"] as? String }.joined()
        } else {
            let choices = json["choices"] as? [[String: Any]]
            let message = choices?.first?["message"] as? [String: Any]
            if let content = message?["content"] as? String {
                text = content
            } else if let parts = message?["content"] as? [[String: Any]] {
                text = parts.compactMap { $0["text"] as? String }.joined()
            } else {
                text = choices?.first?["text"] as? String
            }
        }
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SGAIHTTPError.emptyResponse
        }
        return text
    }

    private static func providerErrorMessage(_ json: [String: Any]?) -> String? {
        guard let json else { return nil }
        if let error = json["error"] as? [String: Any], let message = error["message"] as? String {
            return String(message.prefix(300))
        }
        if let message = json["message"] as? String { return String(message.prefix(300)) }
        return nil
    }
}

/// Transport AI thật qua URLSession. API key lấy lúc chạy qua closure
/// (tầng app đọc Keychain), module không lưu key.
public struct SGAIHTTPTransport: SGAIChatTransport {
    public typealias APIKeyProvider = @Sendable (SGAIConfig) async -> String?

    private let session: URLSession
    private let apiKeyProvider: APIKeyProvider
    public var timeout: TimeInterval

    public init(session: URLSession = .shared, timeout: TimeInterval = 60, apiKeyProvider: @escaping APIKeyProvider) {
        self.session = session
        self.timeout = timeout
        self.apiKeyProvider = apiKeyProvider
    }

    public init(apiKey: String, session: URLSession = .shared, timeout: TimeInterval = 60) {
        self.init(session: session, timeout: timeout) { _ in apiKey }
    }

    public func complete(config: SGAIConfig, prompt: String) async throws -> String {
        guard let apiKey = await apiKeyProvider(config), !apiKey.isEmpty else {
            throw SGAIHTTPError.missingAPIKey
        }
        let request = try SGAIHTTPRequestBuilder.makeRequest(config: config, prompt: prompt, apiKey: apiKey, timeout: timeout)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw SGAIHTTPError.network(String(describing: error))
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return try SGAIHTTPRequestBuilder.parseResponse(provider: config.provider, data: data, statusCode: status)
    }
}
