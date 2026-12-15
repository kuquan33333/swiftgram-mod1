import Foundation
import SGBusinessCore

public enum SGAIProviderKind: String, Codable, CaseIterable, Sendable {
    case openAI
    case gemini
    case openRouter
    case deepSeek
    case claude
    /// Endpoint tương thích OpenAI do người dùng tự nhập (vd 9Router/gateway riêng).
    case custom
}

/// Cấu hình nhà cung cấp AI. API key KHÔNG lưu ở đây: chỉ giữ `apiKeyRef`
/// trỏ vào Keychain, gắn riêng theo nhà cung cấp/tài khoản.
public struct SGAIConfig: Codable, Sendable, Equatable {
    public var provider: SGAIProviderKind
    public var model: String
    /// Chỉ dùng cho endpoint tuỳ chỉnh; nil nghĩa là endpoint mặc định của hãng
    /// do transport quyết định.
    public var endpoint: String?
    public var apiKeyRef: String?
    public var temperature: Double
    public var maxTokens: Int
    /// Tên nhân viên/shop để AI xưng hô tự nhiên, không để "[Tên của bạn]".
    public var personaName: String
    public var shopName: String

    public init(
        provider: SGAIProviderKind,
        model: String,
        endpoint: String? = nil,
        apiKeyRef: String? = nil,
        temperature: Double = 0.4,
        maxTokens: Int = 500,
        personaName: String = "",
        shopName: String = ""
    ) {
        self.provider = provider
        self.model = model
        self.endpoint = endpoint
        self.apiKeyRef = apiKeyRef
        self.temperature = min(2.0, max(0.0, temperature))
        self.maxTokens = max(1, maxTokens)
        self.personaName = personaName
        self.shopName = shopName
    }
}

public struct SGProduct: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var name: String
    /// Giá VND, số nguyên. Đây là nguồn sự thật duy nhất về giá cho AI.
    public var priceVND: Int
    public var stock: Int?
    public var variants: [String]
    public var keywords: [String]

    public init(id: String, name: String, priceVND: Int, stock: Int? = nil, variants: [String] = [], keywords: [String] = []) {
        self.id = id
        self.name = name
        self.priceVND = max(0, priceVND)
        self.stock = stock
        self.variants = variants
        self.keywords = keywords
    }
}

public struct SGKnowledgeItem: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var title: String
    public var content: String
    public var keywords: [String]

    public init(id: String = UUID().uuidString, title: String, content: String, keywords: [String] = []) {
        self.id = id
        self.title = title
        self.content = content
        self.keywords = keywords
    }
}

/// Catalog + kho kiến thức của shop. Tìm theo từ khoá đơn giản, không thư viện ngoài.
public struct SGShopCatalog: Sendable {
    public var products: [SGProduct]
    public var knowledge: [SGKnowledgeItem]
    /// Phí ship cố định shop công bố (VND), được phép xuất hiện trong câu trả lời.
    public var knownFeesVND: [Int]

    public init(products: [SGProduct] = [], knowledge: [SGKnowledgeItem] = [], knownFeesVND: [Int] = []) {
        self.products = products
        self.knowledge = knowledge
        self.knownFeesVND = knownFeesVND
    }

    public func relevantProducts(for query: String, limit: Int = 5) -> [SGProduct] {
        let normalized = query.lowercased()
        let scored = products.map { product -> (SGProduct, Int) in
            var score = 0
            if normalized.contains(product.name.lowercased()) { score += 3 }
            for keyword in product.keywords where normalized.contains(keyword.lowercased()) {
                score += 1
            }
            return (product, score)
        }
        let matched = scored.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.map { $0.0 }
        // Không khớp gì thì đưa vài sản phẩm đầu để AI vẫn có dữ kiện thật,
        // thay vì tự bịa.
        return Array((matched.isEmpty ? products : matched).prefix(limit))
    }

    public func relevantKnowledge(for query: String, limit: Int = 3) -> [SGKnowledgeItem] {
        let normalized = query.lowercased()
        return Array(
            knowledge
                .filter { item in
                    normalized.contains(item.title.lowercased())
                        || item.keywords.contains { normalized.contains($0.lowercased()) }
                }
                .prefix(limit)
        )
    }

    /// Tập mọi số tiền được phép nói ra: giá sản phẩm + phí đã công bố.
    public var allowedAmountsVND: Set<Int> {
        Set(products.map { $0.priceVND } + knownFeesVND)
    }
}

/// Transport gọi AI thật nối ở tầng app (URLSession + API key từ Keychain).
/// Module không tự gọi mạng, không chứa key thật.
public protocol SGAIChatTransport: Sendable {
    func complete(config: SGAIConfig, prompt: String) async throws -> String
}

public enum SGAIReplyOutcome: Equatable, Sendable {
    case ok(String)
    /// Câu trả lời chứa giá ngoài catalog hoặc rỗng: chuyển người thật,
    /// giữ bản nháp để nhân viên xem/sửa.
    case needsHuman(reason: String, draft: String)
}

/// Kiểm tra câu trả lời AI không bịa giá ngoài catalog.
public enum SGAIReplyValidator {
    /// Trích các số tiền VND trong văn bản: 250.000 / 250000 / 250k / 1,5 triệu.
    public static func extractAmountsVND(from text: String) -> [Int] {
        let normalized = text.lowercased()
        var amounts: [Int] = []
        var current = ""
        var index = normalized.startIndex

        func flush(suffix: String) {
            guard !current.isEmpty else { return }
            let cleaned = current.replacingOccurrences(of: ".", with: "")
                .replacingOccurrences(of: ",", with: ".")
            if let value = Double(cleaned) {
                switch suffix {
                case "k", "nghìn", "ngàn":
                    amounts.append(Int(value * 1_000))
                case "triệu", "tr":
                    amounts.append(Int(value * 1_000_000))
                default:
                    // Chỉ coi là tiền khi đủ lớn hoặc có dấu phân cách nghìn,
                    // tránh bắt nhầm số lượng/size.
                    if value >= 10_000 || current.contains(".") {
                        amounts.append(Int(value))
                    }
                }
            }
            current = ""
        }

        while index < normalized.endIndex {
            let ch = normalized[index]
            if ch.isNumber || ((ch == "." || ch == ",") && !current.isEmpty) {
                current.append(ch)
                index = normalized.index(after: index)
                continue
            }
            if !current.isEmpty {
                let rest = String(normalized[index...])
                var suffix = ""
                for candidate in ["triệu", "nghìn", "ngàn", "tr", "k"] {
                    if rest.hasPrefix(candidate) || rest.hasPrefix(" " + candidate) {
                        suffix = candidate
                        break
                    }
                }
                flush(suffix: suffix)
            }
            index = normalized.index(after: index)
        }
        flush(suffix: "")
        return amounts
    }

    public static func unknownAmounts(in reply: String, catalog: SGShopCatalog) -> [Int] {
        let allowed = catalog.allowedAmountsVND
        return extractAmountsVND(from: reply).filter { !allowed.contains($0) }
    }
}

/// Dựng prompt tối thiểu + gọi AI + kiểm tra kết quả.
public struct SGAIEngine: Sendable {
    public var config: SGAIConfig
    public var catalog: SGShopCatalog

    public init(config: SGAIConfig, catalog: SGShopCatalog) {
        self.config = config
        self.catalog = catalog
    }

    /// Prompt chỉ chứa: vai trò, sản phẩm/giá liên quan, kiến thức liên quan,
    /// tin khách. Không chứa cookie, mật khẩu, API key hay toàn bộ CRM.
    public func buildPrompt(customerMessage: String, recentContext: [String] = []) -> String {
        let products = catalog.relevantProducts(for: customerMessage)
        let knowledge = catalog.relevantKnowledge(for: customerMessage)
        var lines: [String] = []
        let persona = config.personaName.isEmpty ? "nhân viên tư vấn" : config.personaName
        let shop = config.shopName.isEmpty ? "shop" : config.shopName
        lines.append("Bạn là \(persona) của \(shop). Trả lời ngắn gọn, tự nhiên như người thật, không văn mẫu robot.")
        lines.append("Chỉ dùng giá/tồn kho/chính sách trong dữ kiện dưới đây. Không bịa giá, không hứa ngoài dữ kiện. Thiếu dữ kiện thì nói sẽ kiểm tra và báo lại.")
        if !products.isEmpty {
            lines.append("Sản phẩm liên quan:")
            for product in products {
                var line = "- \(product.name): \(product.priceVND) VND"
                if let stock = product.stock { line += ", còn \(stock)" }
                if !product.variants.isEmpty { line += ", lựa chọn: \(product.variants.joined(separator: ", "))" }
                lines.append(line)
            }
        }
        if !catalog.knownFeesVND.isEmpty {
            lines.append("Phí đã công bố (VND): \(catalog.knownFeesVND.map(String.init).joined(separator: ", "))")
        }
        for item in knowledge {
            lines.append("Kiến thức — \(item.title): \(item.content)")
        }
        for context in recentContext.suffix(4) {
            lines.append("Ngữ cảnh gần: \(context)")
        }
        lines.append("Khách nhắn: \(customerMessage)")
        lines.append("Trả lời khách:")
        return lines.joined(separator: "\n")
    }

    public func suggestReply(
        customerMessage: String,
        recentContext: [String] = [],
        transport: SGAIChatTransport
    ) async -> SGAIReplyOutcome {
        let prompt = buildPrompt(customerMessage: customerMessage, recentContext: recentContext)
        do {
            let raw = try await transport.complete(config: config, prompt: prompt)
            let reply = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if reply.isEmpty {
                return .needsHuman(reason: "empty-reply", draft: "")
            }
            let unknown = SGAIReplyValidator.unknownAmounts(in: reply, catalog: catalog)
            if !unknown.isEmpty {
                return .needsHuman(reason: "price-outside-catalog:\(unknown)", draft: reply)
            }
            return .ok(reply)
        } catch {
            return .needsHuman(reason: "ai-error:\(error)", draft: "")
        }
    }
}
