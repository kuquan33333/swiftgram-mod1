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
    case noChatModels
}

/// Dựng request + parse response thuần, tách khỏi URLSession để test Linux.
public enum SGAIHTTPRequestBuilder {
    /// Host chính thức duy nhất được nhận API key của từng hãng. Endpoint
    /// khác host bắt buộc chọn nhà cung cấp Tuỳ chỉnh để người dùng biết
    /// rõ key sẽ gửi tới bên thứ ba, tránh cấu hình cũ/nhập nhầm làm rò key.
    public static func allowedHosts(for provider: SGAIProviderKind) -> Set<String> {
        switch provider {
        case .openAI: return ["api.openai.com"]
        case .gemini: return ["generativelanguage.googleapis.com"]
        case .openRouter: return ["openrouter.ai"]
        case .deepSeek: return ["api.deepseek.com"]
        case .claude: return ["api.anthropic.com"]
        case .custom: return []
        }
    }

    /// Cảnh báo hiển thị trước khi lưu/kiểm tra endpoint tuỳ chỉnh.
    public static func endpointWarning(config: SGAIConfig) -> String? {
        guard let raw = config.endpoint?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty, let url = URL(string: raw), let host = url.host?.lowercased() else {
            return config.provider == .custom ? "Nhập địa chỉ API tuỳ chỉnh dạng https://…" : nil
        }
        let isLocal = host == "localhost" || host == "127.0.0.1"
        if url.user != nil || url.password != nil || url.query != nil || url.fragment != nil
            || !(url.scheme == "https" || (url.scheme == "http" && isLocal)) {
            return "Địa chỉ API không hợp lệ: cần https://, không chứa tài khoản/mật khẩu, dấu ? hay #."
        }
        if config.provider != .custom, !allowedHosts(for: config.provider).contains(host) {
            return "Địa chỉ này không thuộc nhà cung cấp đã chọn. Hãy chọn Tuỳ chỉnh / 9Router nếu chủ động dùng gateway riêng; API key sẽ được gửi tới \(host)."
        }
        if config.provider == .custom, host != "localhost", host != "127.0.0.1" {
            return "API key và nội dung hội thoại sẽ được gửi tới máy chủ tuỳ chỉnh \(host). Chỉ tiếp tục nếu đây là gateway bạn tin tưởng."
        }
        return nil
    }

    private static func validate(_ url: URL, provider: SGAIProviderKind, original: String, allowPageSizeQuery: Bool = false) throws -> URL {
        let host = url.host?.lowercased() ?? ""
        let isLocal = host == "localhost" || host == "127.0.0.1"
        guard !host.isEmpty,
              url.scheme == "https" || (url.scheme == "http" && isLocal),
              url.user == nil, url.password == nil, url.fragment == nil,
              // Query trong endpoint nhập tay (vd ?key=...) làm bước
              // nối /chat/completions rơi vào query và key lọt vào URL/log.
              // Ngoại lệ duy nhất: ?pageSize=1000 do chính builder gắn
              // cho danh sách model Gemini.
              url.query == nil || (allowPageSizeQuery && url.query == "pageSize=1000") else {
            throw SGAIHTTPError.invalidEndpoint(original)
        }
        if provider != .custom {
            guard allowedHosts(for: provider).contains(host),
                  url.port == nil || url.port == 443 else {
                throw SGAIHTTPError.invalidEndpoint(
                    "endpoint host \(host) không thuộc nhà cung cấp đã chọn; hãy chọn Tuỳ chỉnh / 9Router nếu chủ động dùng gateway riêng")
            }
        }
        return url
    }

    public static func endpointURL(config: SGAIConfig) throws -> URL {
        if let custom = config.endpoint, !custom.isEmpty {
            return try validate(normalized(custom, provider: config.provider, model: config.model),
                                provider: config.provider, original: custom)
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
            guard isValidGeminiModel(model), let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else {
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
                guard isValidGeminiModel(cleanModel) else {
                    throw SGAIHTTPError.invalidEndpoint("gemini model is required")
                }
                value += "/models/\(cleanModel):generateContent"
            }
        } else if !value.hasSuffix("/chat/completions") {
            value += "/chat/completions"
        }
        guard let url = URL(string: value) else {
            throw SGAIHTTPError.invalidEndpoint(endpoint)
        }
        return url
    }

    /// Model Gemini đi thẳng vào path URL: chỉ nhận ký tự an toàn,
    /// chặn "../", "?", "#" làm lệch endpoint.
    static func isValidGeminiModel(_ model: String) -> Bool {
        !model.isEmpty && model.count <= 128 && model.allSatisfy {
            $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "."
        }
    }

    public static func makeRequest(config: SGAIConfig, prompt: String, apiKey: String, timeout: TimeInterval = 60) throws -> URLRequest {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SGAIHTTPError.missingAPIKey
        }
        guard !config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SGAIHTTPError.invalidEndpoint("model is required")
        }
        // Config decode từ JSON/mutated sau init có thể mang giá trị
        // ngoài khoảng (NaN, âm): kẹp lại trước khi gửi hãng.
        let temperature = config.temperature.isFinite
            ? min(2.0, max(0.0, config.temperature)) : 0.4
        let maxTokens = min(200_000, max(1, config.maxTokens))
        var request = URLRequest(url: try endpointURL(config: config), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any]
        if config.provider == .gemini {
            request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            body = [
                "contents": [["role": "user", "parts": [["text": prompt]]]],
                "generationConfig": [
                    "temperature": temperature,
                    "maxOutputTokens": maxTokens,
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
                "temperature": temperature,
                "max_tokens": maxTokens,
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
        // Một số gateway trả 200 kèm object error: không được coi là
        // câu trả lời rỗng/thành công.
        if json["error"] != nil {
            throw SGAIHTTPError.httpStatus(
                statusCode, providerErrorMessage(json) ?? "provider-error")
        }
        let text: String?
        if provider == .gemini {
            let candidates = json["candidates"] as? [[String: Any]]
            // Bị cắt vì hết token/bị chặn an toàn: text dở dang không
            // được gửi cho khách như câu hoàn chỉnh.
            if let finish = candidates?.first?["finishReason"] as? String,
               ["MAX_TOKENS", "SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT"].contains(finish) {
                throw SGAIHTTPError.malformedResponse("truncated-response:\(finish)")
            }
            let parts = (candidates?.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]]
            text = parts?.compactMap { $0["text"] as? String }.joined()
        } else {
            let choices = json["choices"] as? [[String: Any]]
            if let finish = choices?.first?["finish_reason"] as? String,
               ["length", "content_filter"].contains(finish) {
                throw SGAIHTTPError.malformedResponse("truncated-response:\(finish)")
            }
            let message = choices?.first?["message"] as? [String: Any]
            if let refusal = message?["refusal"] as? String, !refusal.isEmpty {
                throw SGAIHTTPError.malformedResponse("model-refusal")
            }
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

    // MARK: - Danh sách model

    public static func modelsEndpointURL(config: SGAIConfig) throws -> URL {
        if let custom = config.endpoint, !custom.isEmpty {
            return try validate(normalizedModelsEndpoint(custom, provider: config.provider),
                                provider: config.provider, original: custom,
                                allowPageSizeQuery: true)
        }
        switch config.provider {
        case .openAI:
            return URL(string: "https://api.openai.com/v1/models")!
        case .openRouter:
            return URL(string: "https://openrouter.ai/api/v1/models")!
        case .deepSeek:
            return URL(string: "https://api.deepseek.com/models")!
        case .claude:
            return URL(string: "https://api.anthropic.com/v1/models?limit=1000")!
        case .gemini:
            return URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000")!
        case .custom:
            throw SGAIHTTPError.invalidEndpoint("custom endpoint is required")
        }
    }

    private static func normalizedModelsEndpoint(_ endpoint: String, provider: SGAIProviderKind) throws -> URL {
        var value = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        if provider == .gemini {
            if let range = value.range(of: "/models/") {
                value = String(value[..<range.lowerBound]) + "/models?pageSize=1000"
            } else if value.hasSuffix("/models") {
                value += "?pageSize=1000"
            } else {
                value += "/models?pageSize=1000"
            }
        } else if value.hasSuffix("/chat/completions") {
            value = String(value.dropLast("/chat/completions".count)) + "/models"
        } else if value.hasSuffix("/models") {
            // Đã đúng endpoint danh sách model.
        } else {
            value += "/models"
        }
        guard let url = URL(string: value) else {
            throw SGAIHTTPError.invalidEndpoint(endpoint)
        }
        return url
    }

    public static func makeModelsRequest(config: SGAIConfig, apiKey: String, timeout: TimeInterval = 30) throws -> URLRequest {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SGAIHTTPError.missingAPIKey
        }
        var request = URLRequest(url: try modelsEndpointURL(config: config), timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        switch config.provider {
        case .gemini:
            request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        case .claude:
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case .openAI, .openRouter, .deepSeek, .custom:
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            if config.provider == .openRouter {
                request.setValue("Swiftgram Muse", forHTTPHeaderField: "X-Title")
            }
        }
        return request
    }

    public static func parseModels(provider: SGAIProviderKind, data: Data, statusCode: Int) throws -> [SGAIModelDescriptor] {
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        if !(200..<300).contains(statusCode) {
            throw SGAIHTTPError.httpStatus(statusCode, providerErrorMessage(json) ?? String(data: data.prefix(300), encoding: .utf8) ?? "")
        }
        guard let json else { throw SGAIHTTPError.malformedResponse("models-not-json") }

        if provider == .gemini {
            guard let models = json["models"] as? [[String: Any]] else {
                throw SGAIHTTPError.malformedResponse("models-missing")
            }
            return models.compactMap { item in
                guard let rawName = item["name"] as? String else { return nil }
                let id = rawName.hasPrefix("models/") ? String(rawName.dropFirst("models/".count)) : rawName
                return SGAIModelDescriptor(
                    id: id,
                    displayName: item["displayName"] as? String,
                    provider: provider,
                    supportedMethods: item["supportedGenerationMethods"] as? [String] ?? [],
                    contextLength: item["inputTokenLimit"] as? Int
                )
            }
        }

        guard let models = json["data"] as? [[String: Any]] else {
            throw SGAIHTTPError.malformedResponse("models-missing")
        }
        return models.compactMap { item in
            guard let id = item["id"] as? String else { return nil }
            let architecture = item["architecture"] as? [String: Any]
            var inputModalities = architecture?["input_modalities"] as? [String] ?? []
            var outputModalities = architecture?["output_modalities"] as? [String] ?? []
            if let modality = architecture?["modality"] as? String {
                let sides = modality.components(separatedBy: "->")
                if inputModalities.isEmpty, let first = sides.first {
                    inputModalities = first.components(separatedBy: "+")
                }
                if outputModalities.isEmpty, sides.count > 1 {
                    outputModalities = sides[1].components(separatedBy: "+")
                }
            }
            let pricing = item["pricing"] as? [String: Any]
            return SGAIModelDescriptor(
                id: id,
                displayName: (item["display_name"] as? String) ?? (item["name"] as? String),
                provider: provider,
                inputModalities: inputModalities,
                outputModalities: outputModalities,
                contextLength: (item["context_length"] as? Int) ?? (item["contextLength"] as? Int),
                promptPriceUSD: doubleValue(pricing?["prompt"]),
                completionPriceUSD: doubleValue(pricing?["completion"])
            )
        }
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string) }
        return nil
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

/// Redirect AI chỉ được ở cùng host và không hạ https xuống http
/// (ngoại lệ localhost http cho gateway local do người dùng chủ động chọn).
final class SGAIRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let originalHost = task.originalRequest?.url?.host?.lowercased(),
              let url = request.url,
              url.host?.lowercased() == originalHost,
              url.scheme == "https"
                || (url.scheme == "http"
                    && (originalHost == "localhost" || originalHost == "127.0.0.1")) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

/// Transport AI thật qua URLSession. API key lấy lúc chạy qua closure
/// (tầng app đọc Keychain), module không lưu key.
public struct SGAIHTTPTransport: SGAIChatTransport {
    public typealias APIKeyProvider = @Sendable (SGAIConfig) async -> String?

    /// Cho phép test bằng dữ liệu giả và tầng app gắn proxy riêng nếu cần.
    public typealias DataLoader = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private let session: URLSession
    private let apiKeyProvider: APIKeyProvider
    private let dataLoader: DataLoader?
    public var timeout: TimeInterval

    public init(
        session: URLSession? = nil,
        timeout: TimeInterval = 60,
        dataLoader: DataLoader? = nil,
        apiKeyProvider: @escaping APIKeyProvider
    ) {
        self.session = session ?? Self.makeSecureSession(timeout: timeout)
        self.timeout = timeout
        self.dataLoader = dataLoader
        self.apiKeyProvider = apiKeyProvider
    }

    public init(
        apiKey: String,
        session: URLSession? = nil,
        timeout: TimeInterval = 60,
        dataLoader: DataLoader? = nil
    ) {
        self.init(session: session, timeout: timeout, dataLoader: dataLoader) { _ in apiKey }
    }

    public func complete(config: SGAIConfig, prompt: String) async throws -> String {
        guard let apiKey = await apiKeyProvider(config), !apiKey.isEmpty else {
            throw SGAIHTTPError.missingAPIKey
        }
        let request = try SGAIHTTPRequestBuilder.makeRequest(config: config, prompt: prompt, apiKey: apiKey, timeout: timeout)
        let (data, response) = try await load(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return try SGAIHTTPRequestBuilder.parseResponse(provider: config.provider, data: data, statusCode: status)
    }

    /// Hỏi danh sách model thật của hãng rồi lọc model chat và xếp hạng.
    public func listModels(config: SGAIConfig) async throws -> [SGAIModelDescriptor] {
        guard let apiKey = await apiKeyProvider(config), !apiKey.isEmpty else {
            throw SGAIHTTPError.missingAPIKey
        }
        let request = try SGAIHTTPRequestBuilder.makeModelsRequest(
            config: config,
            apiKey: apiKey,
            timeout: min(timeout, 30)
        )
        let (data, response) = try await load(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let models = try SGAIHTTPRequestBuilder.parseModels(provider: config.provider, data: data, statusCode: status)
        return SGAIModelCatalog.rankedChatModels(
            from: models,
            provider: config.provider,
            preferredModel: config.model
        )
    }

    /// Nhập key là tự nhận model đang hoạt động và tự chọn model phù hợp.
    /// Model hiện tại còn dùng được thì giữ nguyên, không đổi bất ngờ.
    public func discoverModels(config: SGAIConfig) async throws -> SGAIModelDiscoveryResult {
        let models = try await listModels(config: config)
        guard let selected = models.first?.id else { throw SGAIHTTPError.noChatModels }
        return SGAIModelDiscoveryResult(chatModels: models, selectedModel: selected)
    }

    /// Kiểm tra kết nối thật: lấy model, tự chọn, gửi câu thử ngắn.
    /// Trả kết quả ✅/❌ kèm lỗi thật thay vì ném lỗi lên UI.
    public func testConnection(config: SGAIConfig) async -> SGAIConnectionTestResult {
        let started = Date()
        var selectedModel: String?
        var available: [String] = []
        do {
            let discovery = try await discoverModels(config: config)
            selectedModel = discovery.selectedModel
            available = discovery.chatModels.map { $0.id }
            guard let selectedModel else { throw SGAIHTTPError.noChatModels }
            var testConfig = config
            testConfig.model = selectedModel
            testConfig.temperature = 0
            testConfig.maxTokens = 32
            let reply = try await complete(
                config: testConfig,
                prompt: "Trả lời đúng một từ: OK"
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            return SGAIConnectionTestResult(
                isSuccess: true,
                provider: config.provider,
                selectedModel: selectedModel,
                availableChatModels: available,
                responsePreview: String(reply.prefix(80)),
                latencyMs: Int(Date().timeIntervalSince(started) * 1000),
                errorMessage: nil
            )
        } catch {
            return SGAIConnectionTestResult(
                isSuccess: false,
                provider: config.provider,
                selectedModel: selectedModel,
                availableChatModels: available,
                responsePreview: nil,
                latencyMs: Int(Date().timeIntervalSince(started) * 1000),
                errorMessage: Self.errorMessage(error)
            )
        }
    }

    private static func makeSecureSession(timeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = max(1, timeout)
        configuration.timeoutIntervalForResource = max(60, timeout)
        return URLSession(
            configuration: configuration,
            delegate: SGAIRedirectDelegate(),
            delegateQueue: nil)
    }

    private func load(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            let result: (Data, URLResponse)
            if let dataLoader {
                result = try await dataLoader(request)
            } else {
                result = try await session.data(for: request)
            }
            guard result.0.count <= 5 * 1024 * 1024 else {
                throw SGAIHTTPError.malformedResponse("response-too-large")
            }
            return result
        } catch let error as SGAIHTTPError {
            throw error
        } catch {
            throw SGAIHTTPError.network(String(describing: error))
        }
    }

    private static func errorMessage(_ error: Error) -> String {
        guard let aiError = error as? SGAIHTTPError else {
            return String(describing: error)
        }
        switch aiError {
        case .missingAPIKey:
            return "Chưa nhập API key"
        case .invalidEndpoint(let value):
            return "Địa chỉ API không hợp lệ: \(value)"
        case .httpStatus(let status, let message):
            return message.isEmpty ? "Nhà cung cấp trả lỗi HTTP \(status)" : "HTTP \(status): \(message)"
        case .emptyResponse:
            return "Nhà cung cấp trả câu trả lời rỗng"
        case .malformedResponse(let detail):
            return "Dữ liệu nhà cung cấp không đúng định dạng: \(detail)"
        case .network(let detail):
            return "Lỗi mạng: \(detail)"
        case .noChatModels:
            return "API key không có model chat đang hoạt động"
        }
    }
}
