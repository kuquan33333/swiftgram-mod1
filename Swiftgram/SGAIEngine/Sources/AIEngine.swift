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
public struct SGShopCatalog: Codable, Sendable, Equatable {
    public var products: [SGProduct]
    public var knowledge: [SGKnowledgeItem]
    /// Phí ship cố định shop công bố (VND), được phép xuất hiện trong câu trả lời.
    public var knownFeesVND: [Int]
    /// Phần trăm giảm giá shop đã công bố; AI không được tự hứa mức khác.
    public var knownDiscountPercents: [Double]

    public init(
        products: [SGProduct] = [],
        knowledge: [SGKnowledgeItem] = [],
        knownFeesVND: [Int] = [],
        knownDiscountPercents: [Double] = []
    ) {
        self.products = products
        self.knowledge = knowledge
        self.knownFeesVND = knownFeesVND
        self.knownDiscountPercents = knownDiscountPercents
    }

    /// Sản phẩm khớp thật với câu hỏi, không fallback. Dùng để phát hiện
    /// thiếu dữ kiện thay vì đưa catalog bừa cho AI.
    public func matchedProducts(for query: String, limit: Int = 5) -> [SGProduct] {
        // Khớp không dấu: khách gõ "ao thun" phải khớp "Áo thun đen",
        // nếu không intent tưởng thiếu dữ kiện và chuyển người thật oan.
        // Tên/từ khoá rỗng không được khớp mọi câu hỏi.
        let normalized = SGAIIntentClassifier.normalize(query)
        let scored = products.map { product -> (SGProduct, Int) in
            var score = 0
            let name = SGAIIntentClassifier.normalize(product.name)
            if !name.isEmpty, normalized.contains(name) { score += 3 }
            for keyword in product.keywords {
                let key = SGAIIntentClassifier.normalize(keyword)
                if !key.isEmpty, normalized.contains(key) { score += 1 }
            }
            return (product, score)
        }
        let matched = scored.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.map { $0.0 }
        return Array(matched.prefix(limit))
    }

    public func relevantProducts(for query: String, limit: Int = 5) -> [SGProduct] {
        let matched = matchedProducts(for: query, limit: limit)
        // Không khớp gì thì đưa vài sản phẩm đầu để AI vẫn có dữ kiện thật,
        // thay vì tự bịa. Đường suggestReply đã chặn thiếu dữ kiện trước đó.
        return matched.isEmpty ? Array(products.prefix(limit)) : matched
    }

    public func matchedKnowledge(for query: String, limit: Int = 3) -> [SGKnowledgeItem] {
        let normalized = SGAIIntentClassifier.normalize(query)
        return Array(
            knowledge
                .filter { item in
                    let title = SGAIIntentClassifier.normalize(item.title)
                    if !title.isEmpty, normalized.contains(title) { return true }
                    return item.keywords.contains {
                        let key = SGAIIntentClassifier.normalize($0)
                        return !key.isEmpty && normalized.contains(key)
                    }
                }
                .prefix(limit)
        )
    }

    public func relevantKnowledge(for query: String, limit: Int = 3) -> [SGKnowledgeItem] {
        matchedKnowledge(for: query, limit: limit)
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
    /// Trích các số tiền VND: 250.000 / 250,000 / 250000 / 250k /
    /// 1,5 triệu / hai trăm năm mươi nghìn. Dấu phẩy/chấm theo nhóm 3 số
    /// là phân cách nghìn; một dấu với phần lẻ ngắn kèm đơn vị là thập phân.
    public static func extractAmountsVND(from text: String) -> [Int] {
        let normalized = text.lowercased()
        var amounts: [Int] = []
        var current = ""
        var index = normalized.startIndex

        func numericValue(_ token: String, suffix: String) -> Double? {
            let hasSuffix = !suffix.isEmpty
            // 250,000 / 1.500.000: mọi nhóm sau nhóm đầu đúng 3 chữ số.
            if token.range(of: #"^\d{1,3}([.,]\d{3})+$"#, options: .regularExpression) != nil {
                return Double(token.replacingOccurrences(of: ".", with: "")
                    .replacingOccurrences(of: ",", with: ""))
            }
            if hasSuffix {
                // 1,5 triệu / 250.5k / 1.500k (nhóm nghìn đã xử lý ở trên).
                return Double(token.replacingOccurrences(of: ",", with: "."))
            }
            if token.contains(".") || token.contains(",") {
                // Số thập phân không đơn vị tiền không tự thành tiền.
                return nil
            }
            return Double(token)
        }

        func flush(suffix: String) {
            guard !current.isEmpty else { return }
            let token = current.trimmingCharacters(in: CharacterSet(charactersIn: ".,"))
            if let value = numericValue(token, suffix: suffix) {
                switch suffix {
                case "k", "nghìn", "ngàn", "nghin", "ngan":
                    amounts.append(Int((value * 1_000).rounded()))
                case "triệu", "tr", "trieu":
                    amounts.append(Int((value * 1_000_000).rounded()))
                case "tỷ", "tỉ", "ty", "ti":
                    amounts.append(Int((value * 1_000_000_000).rounded()))
                case "đ", "đồng", "dong", "vnd", "vnđ":
                    // Đơn vị tiền rõ ràng: cả số nhỏ (5.000đ/9000 đồng)
                    // cũng là khẳng định giá phải đối chiếu catalog.
                    amounts.append(Int(value.rounded()))
                default:
                    if value >= 10_000
                        || token.range(of: #"^\d{1,3}([.,]\d{3})+$"#, options: .regularExpression) != nil {
                        amounts.append(Int(value.rounded()))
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
                // Hậu tố phải đứng độc lập: "250 kg"/"5 trang"/"250 km"
                // không phải 250k/5 triệu. Chữ cái ngay sau hậu tố
                // (kg, trang, km) thì không nhận.
                for candidate in ["triệu", "trieu", "nghìn", "nghin", "ngàn", "ngan",
                                  "đồng", "dong", "vnđ", "vnd", "tỷ", "tỉ", "ty", "ti",
                                  "tr", "k", "đ"] {
                    for prefix in ["", " "] {
                        let needle = prefix + candidate
                        guard rest.hasPrefix(needle) else { continue }
                        let after = rest.dropFirst(needle.count)
                        if after.first?.isLetter != true {
                            suffix = candidate
                        }
                        break
                    }
                    if !suffix.isEmpty { break }
                }
                flush(suffix: suffix)
            }
            index = normalized.index(after: index)
        }
        flush(suffix: "")
        amounts.append(contentsOf: vietnameseWordAmounts(in: normalized))
        return amounts
    }

    /// Số tiền viết chữ tiếng Việt có/không dấu, chỉ nhận khi có đơn vị
    /// nghìn/ngàn/triệu/tỷ hoặc chữ đồng để tránh bắt nhầm số lượng.
    private static func vietnameseWordAmounts(in text: String) -> [Int] {
        let words = SGAIIntentClassifier.normalize(text)
            .split(separator: " ").map(String.init)
        let units: [String: Int] = [
            "khong": 0, "mot": 1, "hai": 2, "ba": 3, "bon": 4, "tu": 4,
            "nam": 5, "lam": 5, "sau": 6, "bay": 7, "tam": 8, "chin": 9,
        ]
        let scales: [String: Int] = [
            "nghin": 1_000, "ngan": 1_000, "trieu": 1_000_000, "ty": 1_000_000_000, "ti": 1_000_000_000,
        ]
        let numberWords = Set(units.keys).union([
            "muoi", "tram", "le", "linh", "mot", "ruoi", "nghin", "ngan", "trieu", "ty", "ti",
        ])
        var result: [Int] = []
        var i = 0
        while i < words.count {
            guard units[words[i]] != nil || words[i] == "muoi" else { i += 1; continue }
            var j = i
            var phrase: [String] = []
            while j < words.count, numberWords.contains(words[j]) {
                phrase.append(words[j]); j += 1
            }
            let hasScale = phrase.contains { scales[$0] != nil }
            let hasDong = j < words.count && words[j] == "dong"
            if hasScale || hasDong, let value = parseVietnameseNumber(phrase, units: units, scales: scales),
               value >= 1_000 {
                result.append(value)
                i = hasDong ? j + 1 : j
            } else {
                i += 1
            }
        }
        return result
    }

    private static func parseVietnameseNumber(
        _ phrase: [String], units: [String: Int], scales: [String: Int]
    ) -> Int? {
        var total = 0
        var section = 0
        var lastScale = Int.max
        var i = 0
        var sawValue = false
        while i < phrase.count {
            let word = phrase[i]
            if let scale = scales[word] {
                guard scale < lastScale else { return nil }
                let base = section == 0 ? 1 : section
                total += base * scale
                section = 0
                lastScale = scale
                sawValue = true
                i += 1
                // "hai trăm rưỡi nghìn" đã gồm rưỡi trước scale; dạng
                // "một triệu rưỡi" = 1,5 triệu.
                if i < phrase.count, phrase[i] == "ruoi" {
                    total += scale / 2
                    i += 1
                }
                continue
            }
            if word == "ruoi" {
                // Chỉ hợp lệ ngay sau trăm/mươi hoặc scale (xử lý ở trên).
                return nil
            }
            if word == "le" || word == "linh" {
                guard i + 1 < phrase.count, let unit = units[phrase[i + 1]] else { return nil }
                section += unit
                sawValue = true
                i += 2
                continue
            }
            if word == "muoi" {
                section += 10
                sawValue = true
                i += 1
                if i < phrase.count, let unit = units[phrase[i]] {
                    section += unit; i += 1
                }
                continue
            }
            guard let unit = units[word] else { return nil }
            if i + 1 < phrase.count, phrase[i + 1] == "tram" {
                section += unit * 100
                i += 2
                if i < phrase.count, phrase[i] == "ruoi" {
                    section += 50; i += 1
                }
            } else if i + 1 < phrase.count, phrase[i + 1] == "muoi" {
                section += unit * 10
                i += 2
                if i < phrase.count, phrase[i] == "ruoi" {
                    section += 5; i += 1
                } else if i < phrase.count, let tail = units[phrase[i]] {
                    section += tail; i += 1
                }
            } else {
                section += unit
                i += 1
            }
            sawValue = true
        }
        return sawValue ? total + section : nil
    }

    public static func unknownAmounts(in reply: String, catalog: SGShopCatalog) -> [Int] {
        let allowed = catalog.allowedAmountsVND
        return extractAmountsVND(from: reply).filter { !allowed.contains($0) }
    }

    public enum IssueKind: String, Equatable, Sendable {
        case price
        case stock
        case availability
        case fee
        case freeShipping
        case discount
    }

    public struct Issue: Equatable, Sendable {
        public var kind: IssueKind
        public var detail: String

        public init(kind: IssueKind, detail: String) {
            self.kind = kind
            self.detail = detail
        }
    }

    /// Kiểm tra toàn diện cơ bản: giá, tồn kho, còn/hết hàng, phí ship,
    /// freeship và phần trăm giảm giá. Mọi khẳng định không có trong
    /// catalog/kiến thức đều thành issue để chuyển người thật.
    public static func validate(reply: String, catalog: SGShopCatalog) -> [Issue] {
        var issues: [Issue] = []
        for amount in unknownAmounts(in: reply, catalog: catalog) {
            issues.append(Issue(kind: .price, detail: "\(amount)"))
        }

        let normalized = SGAIIntentClassifier.normalize(reply)
        // Tồn kho phải khớp đúng sản phẩm được nhắc trong cùng mệnh đề;
        // số tồn của sản phẩm khác trong catalog không cứu được khẳng định.
        for clause in sentenceClauses(in: reply) {
            let mentioned = mentionedProducts(in: clause, catalog: catalog)
            for claim in stockClaims(in: clause) {
                let allowed: Set<Int>
                if !mentioned.isEmpty {
                    allowed = Set(mentioned.compactMap { $0.stock })
                } else if catalog.products.count == 1 {
                    allowed = Set(catalog.products.compactMap { $0.stock })
                } else {
                    allowed = []
                }
                if !allowed.contains(claim) {
                    let detail = mentioned.isEmpty ? "\(claim)" : "\(claim):\(mentioned.map { $0.id }.joined(separator: ","))"
                    issues.append(Issue(kind: .stock, detail: detail))
                }
            }
            // Giá trong mệnh đề nhắc sản phẩm phải là giá của chính sản
            // phẩm đó (hoặc phí đã công bố): lấy giá sản phẩm khác trong
            // catalog báo cho sản phẩm này là báo sai giá.
            if !mentioned.isEmpty {
                let allowedHere = Set(mentioned.map { $0.priceVND } + catalog.knownFeesVND)
                for amount in extractAmountsVND(from: clause)
                where !allowedHere.contains(amount)
                    && catalog.allowedAmountsVND.contains(amount) {
                    issues.append(Issue(
                        kind: .price,
                        detail: "\(amount):\(mentioned.map { $0.id }.joined(separator: ","))"))
                }
            }
            let clauseNormalized = SGAIIntentClassifier.normalize(clause)
            let scoped = mentioned.isEmpty ? catalog.products : mentioned
            // "không còn hàng" chứa "con hang" nhưng là phủ định.
            let affirmative = ["khong con hang", "khong co san", "chua co san",
                               "khong con san", "khong san hang"]
                .reduce(clauseNormalized) { $0.replacingOccurrences(of: $1, with: " ") }
            if containsAny(affirmative, ["con hang", "co san", "san hang", "con san"]),
               !scoped.contains(where: { ($0.stock ?? 0) > 0 }) {
                issues.append(Issue(kind: .availability, detail: "claimed-in-stock"))
            }
            if containsAny(clauseNormalized, ["het hang", "khong con hang", "tam het"]),
               scoped.isEmpty || !scoped.allSatisfy({ $0.stock == 0 }) {
                issues.append(Issue(kind: .availability, detail: "claimed-out-of-stock"))
            }
        }

        for clause in feeClauses(in: reply) {
            let clauseNormalized = SGAIIntentClassifier.normalize(clause)
            guard containsAny(clauseNormalized, ["ship", "phi giao", "phi van chuyen", "giao hang", "van chuyen"]) else {
                continue
            }
            for amount in extractAmountsVND(from: clause) where !catalog.knownFeesVND.contains(amount) {
                issues.append(Issue(kind: .fee, detail: "\(amount)"))
            }
        }
        // Bỏ các cụm phủ định trước khi xét: "không freeship" trong
        // câu trả lời không phải hứa freeship, và "không bao ship"
        // trong kiến thức không phải shop đã công bố freeship.
        func stripNegatedFreeShip(_ text: String) -> String {
            ["khong freeship", "khong free ship", "khong mien phi ship",
             "khong mien ship", "khong bao ship", "chua freeship"]
                .reduce(text) { $0.replacingOccurrences(of: $1, with: " ") }
        }
        if containsAny(stripNegatedFreeShip(normalized), ["freeship", "free ship", "mien phi ship", "mien ship", "bao ship", "khong mat phi ship"]) {
            let knowledgeText = stripNegatedFreeShip(
                catalog.knowledge.map { SGAIIntentClassifier.normalize($0.title + " " + $0.content) }.joined(separator: " "))
            let published = catalog.knownFeesVND.contains(0)
                || containsAny(knowledgeText, ["freeship", "free ship", "mien phi ship", "mien ship", "bao ship"])
            if !published {
                issues.append(Issue(kind: .freeShipping, detail: "not-published"))
            }
        }

        let knowledgeText = catalog.knowledge.map { $0.title + " " + $0.content }.joined(separator: " ")
        for percent in discountPercents(in: reply) {
            let inCatalog = catalog.knownDiscountPercents.contains { abs($0 - percent) < 0.001 }
            let formatted = percent == percent.rounded() ? String(Int(percent)) : String(percent)
            // Ranh giới số: kiến thức "15%" không công bố giảm "5%",
            // "100%" không công bố giảm "0%".
            let inKnowledge = [formatted, formatted.replacingOccurrences(of: ".", with: ",")]
                .contains { needle in
                    let pattern = "(?<![0-9])" + NSRegularExpression.escapedPattern(for: needle) + "\\s*%"
                    return knowledgeText.range(of: pattern, options: .regularExpression) != nil
                }
            if !inCatalog && !inKnowledge {
                issues.append(Issue(kind: .discount, detail: "\(formatted)%"))
            }
        }
        return issues
    }

    private static func mentionedProducts(in clause: String, catalog: SGShopCatalog) -> [SGProduct] {
        let normalizedClause = " " + SGAIIntentClassifier.normalize(clause) + " "
        return catalog.products.filter { product in
            let names = [product.name] + product.keywords
            return names.contains { name in
                let normalizedName = SGAIIntentClassifier.normalize(name)
                return normalizedName.count >= 3 && normalizedClause.contains(normalizedName)
            }
        }
    }

    public static func stockClaims(in reply: String) -> [Int] {
        let patterns = [
            #"(?i)(?:còn|con|sẵn|san)\s*(\d{1,7})\s*(?:chiếc|cái|sản phẩm|hộp|bộ|đôi|chai|gói|sp)\b"#,
            #"(?i)(?:tồn kho|ton kho|kho còn|kho con)\s*(?:là|la|:)?\s*(\d{1,7})\b"#,
            #"(?i)(\d{1,7})\s*(?:chiếc|cái|sản phẩm|hộp|bộ|đôi|chai|gói|sp)\s+(?:trong kho|còn lại|con lai)"#,
        ]
        var claims: [Int] = []
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(reply.startIndex..., in: reply)
            for match in regex.matches(in: reply, range: range) where match.numberOfRanges > 1 {
                if let valueRange = Range(match.range(at: 1), in: reply),
                   let value = Int(reply[valueRange]), !claims.contains(value) {
                    claims.append(value)
                }
            }
        }
        return claims
    }

    public static func discountPercents(in reply: String) -> [Double] {
        guard let regex = try? NSRegularExpression(pattern: #"(\d+(?:[.,]\d+)?)\s*%"#) else { return [] }
        let range = NSRange(reply.startIndex..., in: reply)
        return regex.matches(in: reply, range: range).compactMap { match in
            guard match.numberOfRanges > 1,
                  let valueRange = Range(match.range(at: 1), in: reply) else { return nil }
            return Double(reply[valueRange].replacingOccurrences(of: ",", with: "."))
        }
    }

    /// Tách câu cho tồn kho: giữ dấu phẩy để tên sản phẩm và số tồn
    /// trong cùng câu vẫn gắn với nhau.
    private static func sentenceClauses(in reply: String) -> [String] {
        var clauses: [String] = []
        var current = ""
        let characters = Array(reply)
        for (index, character) in characters.enumerated() {
            current.append(character)
            if ";\n".contains(character) {
                clauses.append(current); current = ""
            } else if ".!?".contains(character) {
                let next = index + 1 < characters.count ? characters[index + 1] : nil
                if next == nil || next?.isWhitespace == true {
                    clauses.append(current); current = ""
                }
            }
        }
        if !current.isEmpty { clauses.append(current) }
        return clauses
    }

    /// Tách mệnh đề mà không cắt số tiền dạng 250.000.
    private static func feeClauses(in reply: String) -> [String] {
        var clauses: [String] = []
        var current = ""
        let characters = Array(reply)
        for (index, character) in characters.enumerated() {
            // Dấu phẩy giữa hai chữ số là phân cách nghìn (30,000),
            // không phải ranh giới mệnh đề: cắt ở đó làm phí ship
            // 30,000 biến mất khỏi kiểm tra phí.
            let commaInNumber = character == ","
                && index > 0 && characters[index - 1].isNumber
                && index + 1 < characters.count && characters[index + 1].isNumber
            if (character == "," && !commaInNumber) || character == ";" || character.isNewline {
                clauses.append(current)
                current = ""
                continue
            }
            current.append(character)
            if ".!?".contains(character) {
                let next = index + 1 < characters.count ? characters[index + 1] : nil
                if next == nil || next?.isWhitespace == true {
                    clauses.append(current)
                    current = ""
                }
            }
        }
        if !current.isEmpty { clauses.append(current) }
        return clauses
    }

    private static func containsAny(_ text: String, _ signals: [String]) -> Bool {
        signals.contains { text.contains($0) }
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
        transport: any SGAIChatTransport
    ) async -> SGAIReplyOutcome {
        let classification = SGAIIntentClassifier.classify(message: customerMessage, catalog: catalog)
        if classification.shouldHandoff {
            return .needsHuman(reason: classification.reason, draft: "")
        }
        let prompt = buildPrompt(customerMessage: customerMessage, recentContext: recentContext)
        do {
            let raw = try await transport.complete(config: config, prompt: prompt)
            let reply = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if reply.isEmpty {
                return .needsHuman(reason: "empty-reply", draft: "")
            }
            let issues = SGAIReplyValidator.validate(reply: reply, catalog: catalog)
            if !issues.isEmpty {
                if issues.allSatisfy({ $0.kind == .price }) {
                    return .needsHuman(
                        reason: "price-outside-catalog:\(issues.map { $0.detail })",
                        draft: reply
                    )
                }
                let summary = issues.map { "\($0.kind.rawValue):\($0.detail)" }.joined(separator: ",")
                return .needsHuman(reason: "reply-validation:\(summary)", draft: reply)
            }
            return .ok(reply)
        } catch {
            return .needsHuman(reason: "ai-error:\(error)", draft: "")
        }
    }
}
