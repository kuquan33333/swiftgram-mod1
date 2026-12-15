import Foundation

/// Model do nhà cung cấp trả về. Chỉ giữ dữ kiện cần để lọc model chat và
/// tự chọn model phù hợp; không chứa API key hay dữ liệu khách hàng.
public struct SGAIModelDescriptor: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var displayName: String
    public var provider: SGAIProviderKind
    public var inputModalities: [String]
    public var outputModalities: [String]
    public var supportedMethods: [String]
    public var contextLength: Int?
    /// Giá USD/token nếu hãng công bố (OpenRouter). Chỉ dùng để xếp hạng.
    public var promptPriceUSD: Double?
    public var completionPriceUSD: Double?

    public init(
        id: String,
        displayName: String? = nil,
        provider: SGAIProviderKind,
        inputModalities: [String] = [],
        outputModalities: [String] = [],
        supportedMethods: [String] = [],
        contextLength: Int? = nil,
        promptPriceUSD: Double? = nil,
        completionPriceUSD: Double? = nil
    ) {
        self.id = id
        self.displayName = displayName ?? id
        self.provider = provider
        self.inputModalities = inputModalities
        self.outputModalities = outputModalities
        self.supportedMethods = supportedMethods
        self.contextLength = contextLength
        self.promptPriceUSD = promptPriceUSD
        self.completionPriceUSD = completionPriceUSD
    }
}

public struct SGAIModelDiscoveryResult: Equatable, Sendable {
    public var chatModels: [SGAIModelDescriptor]
    public var selectedModel: String?

    public init(chatModels: [SGAIModelDescriptor], selectedModel: String?) {
        self.chatModels = chatModels
        self.selectedModel = selectedModel
    }
}

/// Kết quả kiểm tra kết nối để UI hiện ✅/❌ kèm lỗi thật của nhà cung cấp.
/// Không ném lỗi ra ngoài: mọi lỗi đều nằm trong `errorMessage`.
public struct SGAIConnectionTestResult: Equatable, Sendable {
    public var isSuccess: Bool
    public var provider: SGAIProviderKind
    public var selectedModel: String?
    public var availableChatModels: [String]
    public var responsePreview: String?
    public var latencyMs: Int
    public var errorMessage: String?

    public init(
        isSuccess: Bool,
        provider: SGAIProviderKind,
        selectedModel: String?,
        availableChatModels: [String],
        responsePreview: String?,
        latencyMs: Int,
        errorMessage: String?
    ) {
        self.isSuccess = isSuccess
        self.provider = provider
        self.selectedModel = selectedModel
        self.availableChatModels = availableChatModels
        self.responsePreview = responsePreview
        self.latencyMs = latencyMs
        self.errorMessage = errorMessage
    }
}

/// Lọc và xếp hạng model chat thuần logic, test được không cần mạng.
public enum SGAIModelCatalog {
    private static let excludedFragments = [
        "embedding", "embed", "tts", "text-to-speech", "speech-to-text",
        "whisper", "transcribe", "transcription", "audio", "voice",
        "dall-e", "image", "imagen", "video", "veo", "moderation",
        "rerank", "realtime", "computer-use", "robotics", "aqa",
        "guard", "safety", "code-search", "search-preview",
    ]

    public static func isChatModel(_ model: SGAIModelDescriptor) -> Bool {
        let id = model.id.lowercased()
        if id.isEmpty { return false }
        if excludedFragments.contains(where: { id.contains($0) }) { return false }

        if model.provider == .gemini {
            // Gemini công bố rõ phương thức; chỉ nhận model gọi được generateContent.
            if !model.supportedMethods.isEmpty {
                return model.supportedMethods.contains("generateContent")
            }
            return id.hasPrefix("gemini")
        }

        if !model.outputModalities.isEmpty {
            let outputs = Set(model.outputModalities.map { $0.lowercased() })
            if !outputs.contains("text") { return false }
        }
        if !model.inputModalities.isEmpty {
            let inputs = Set(model.inputModalities.map { $0.lowercased() })
            if !inputs.contains("text") { return false }
        }
        return true
    }

    public static func chatModels(from models: [SGAIModelDescriptor]) -> [SGAIModelDescriptor] {
        var seen = Set<String>()
        return models.filter { model in
            guard isChatModel(model), !seen.contains(model.id) else { return false }
            seen.insert(model.id)
            return true
        }
    }

    /// Xếp hạng model rẻ/nhanh nhưng đủ tốt cho bán hàng lên đầu.
    /// Model người dùng đã chọn và còn hoạt động luôn được giữ nguyên.
    public static func rankedChatModels(
        from models: [SGAIModelDescriptor],
        provider: SGAIProviderKind,
        preferredModel: String? = nil
    ) -> [SGAIModelDescriptor] {
        chatModels(from: models).sorted { lhs, rhs in
            let left = score(lhs, provider: provider, preferredModel: preferredModel)
            let right = score(rhs, provider: provider, preferredModel: preferredModel)
            if left != right { return left > right }
            return lhs.id < rhs.id
        }
    }

    public static func preferredModel(
        from models: [SGAIModelDescriptor],
        provider: SGAIProviderKind,
        currentModel: String? = nil
    ) -> String? {
        rankedChatModels(from: models, provider: provider, preferredModel: currentModel).first?.id
    }

    private static func score(
        _ model: SGAIModelDescriptor,
        provider: SGAIProviderKind,
        preferredModel: String?
    ) -> Double {
        let id = model.id.lowercased()
        var value = 0.0
        if let preferredModel, !preferredModel.isEmpty, model.id == preferredModel {
            value += 10_000
        }

        switch provider {
        case .openAI:
            if id.contains("gpt-5-mini") { value += 900 }
            if id.contains("gpt-4.1-mini") { value += 850 }
            if id.contains("gpt-4o-mini") { value += 800 }
            if id.contains("gpt-5-nano") { value += 650 }
            if id.contains("gpt-4.1-nano") { value += 600 }
            if id.hasPrefix("o4-mini") || id.contains("/o4-mini") { value += 550 }
            if id.contains("chatgpt-4o") { value += 500 }
        case .gemini:
            if id.contains("gemini-2.5-flash") && !id.contains("lite") { value += 900 }
            if id.contains("gemini-2.0-flash") { value += 800 }
            if id.contains("flash-lite") { value += 650 }
            if id.contains("gemini-1.5-flash") { value += 600 }
            if id.contains("pro") { value -= 250 }
        case .openRouter:
            if id.contains("gpt-4o-mini") || id.contains("gpt-4.1-mini") { value += 850 }
            if id.contains("gemini") && id.contains("flash") { value += 800 }
            if id.contains("claude") && id.contains("haiku") { value += 780 }
            if id.contains("deepseek") && id.contains("chat") { value += 700 }
            if id.contains(":free") { value += 120 }
        case .deepSeek:
            if id == "deepseek-chat" { value += 900 }
            if id.contains("chat") { value += 700 }
            if id.contains("reasoner") || id.contains("r1") { value -= 150 }
        case .claude:
            if id.contains("haiku") { value += 850 }
            if id.contains("sonnet") { value += 650 }
            if id.contains("opus") { value -= 300 }
        case .custom:
            break
        }

        for fragment in ["mini", "flash", "haiku", "lite", "small", "fast", "nano"] where id.contains(fragment) {
            value += 80
        }
        for fragment in ["opus", "max", "ultra", "large", "pro-preview"] where id.contains(fragment) {
            value -= 120
        }
        // Ưu tiên alias ổn định hơn snapshot gắn ngày, để cấu hình ít hỏng.
        if id.range(of: #"-\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil {
            value -= 60
        }
        if id.contains("preview") || id.contains("experimental") || id.hasSuffix("-exp") {
            value -= 90
        }
        if let context = model.contextLength, context >= 32_000 {
            value += 40
        }
        if let prompt = model.promptPriceUSD, let completion = model.completionPriceUSD {
            let total = prompt + completion
            if total == 0 {
                value += 80
            } else {
                // Giá theo token rất nhỏ; thang log tránh một model cực rẻ
                // nhưng yếu thắng mọi tiêu chí chất lượng.
                value += max(-150, min(150, -log10(total) * 12))
            }
        }
        return value
    }
}
