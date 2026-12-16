import Foundation

public enum SGAIIntent: String, Codable, Sendable, Equatable {
    case greeting
    case price
    case product
    case stock
    case shipping
    case order
    case payment
    case complaint
    case bargaining
    case humanRequest
    case missingData
    case general
}

public struct SGAIIntentClassification: Equatable, Sendable {
    public var intent: SGAIIntent
    public var shouldHandoff: Bool
    public var reason: String
    public var matchedSignals: [String]

    public init(intent: SGAIIntent, shouldHandoff: Bool, reason: String, matchedSignals: [String] = []) {
        self.intent = intent
        self.shouldHandoff = shouldHandoff
        self.reason = reason
        self.matchedSignals = matchedSignals
    }
}

/// Phân loại ý định trước khi gọi AI. Khiếu nại, mặc cả, đòi người thật và
/// câu hỏi thiếu dữ kiện phải chuyển người thật, không để AI tự xử lý.
public enum SGAIIntentClassifier {
    public static func classify(message: String, catalog: SGShopCatalog? = nil) -> SGAIIntentClassification {
        let text = normalize(message)
        guard !text.isEmpty else {
            return SGAIIntentClassification(intent: .missingData, shouldHandoff: true, reason: "empty-message")
        }

        if let signals = matched(text, humanSignals) {
            return handoff(.humanRequest, signals)
        }
        if let signals = matched(text, complaintSignals) {
            return handoff(.complaint, signals)
        }
        if let signals = matched(text, bargainingSignals) {
            return handoff(.bargaining, signals)
        }
        // Khách tự đưa giá rồi hỏi "được không" là mặc cả, kể cả không nói
        // chữ "giảm giá". Chỉ áp dụng khi có số tiền rõ ràng.
        if text.contains("duoc khong") || text.contains("ok khong") || text.contains("chot gia") {
            if !SGAIReplyValidator.extractAmountsVND(from: message).isEmpty {
                return handoff(.bargaining, ["offer-price"])
            }
        }

        let asksPrice = containsAny(text, ["gia bao nhieu", "bao nhieu tien", "gia sao", "gia the nao", "xin gia", "bang gia"])
        let asksStock = containsAny(text, ["con hang", "con khong", "het hang", "ton kho", "co san", "con size", "con mau"])
        let asksShipping = containsAny(text, ["ship", "giao hang", "van chuyen", "phi giao", "bao lau nhan", "khi nao nhan"])
        let asksOrder = containsAny(text, ["dat hang", "len don", "chot don", "mua 1", "lay 1", "lay 2", "dat 1", "dat 2"])
        let asksPayment = containsAny(text, ["thanh toan", "chuyen khoan", "cod", "tra tien", "quet qr", "vietqr"])
        let asksPolicy = containsAny(text, [
            "bao hanh", "doi tra", "hoan tien", "dia chi shop", "shop o dau",
            "gio mo cua", "mo cua may gio", "xuat hoa don", "hoa don vat",
        ])
        let greeting = containsAny(text, ["xin chao", "chao shop", "hello", "hi shop", "alo shop"])

        if let catalog {
            let hasProduct = !catalog.matchedProducts(for: message).isEmpty
            let hasKnowledge = !catalog.matchedKnowledge(for: message).isEmpty
            if (asksPrice || asksStock) && !hasProduct {
                return SGAIIntentClassification(
                    intent: .missingData,
                    shouldHandoff: true,
                    reason: "missing-product-data",
                    matchedSignals: [asksPrice ? "price" : "stock"]
                )
            }
            if asksShipping && catalog.knownFeesVND.isEmpty && !hasKnowledge {
                return SGAIIntentClassification(
                    intent: .missingData,
                    shouldHandoff: true,
                    reason: "missing-shipping-data",
                    matchedSignals: ["shipping"]
                )
            }
            if asksPolicy && !hasKnowledge {
                return SGAIIntentClassification(
                    intent: .missingData,
                    shouldHandoff: true,
                    reason: "missing-policy-data",
                    matchedSignals: ["policy"]
                )
            }
            if asksStock, catalog.matchedProducts(for: message).allSatisfy({ $0.stock == nil }) {
                return SGAIIntentClassification(
                    intent: .missingData,
                    shouldHandoff: true,
                    reason: "missing-stock-data",
                    matchedSignals: ["stock"]
                )
            }
        }

        if asksPrice { return normal(.price) }
        if asksStock { return normal(.stock) }
        if asksShipping { return normal(.shipping) }
        if asksOrder { return normal(.order) }
        if asksPayment { return normal(.payment) }
        if greeting { return normal(.greeting) }
        if containsAny(text, ["san pham", "mau nao", "size nao", "chat lieu", "kich thuoc", "thong so"]) {
            return normal(.product)
        }
        return normal(.general)
    }

    public static func normalize(_ text: String) -> String {
        let folded = text.lowercased()
            .replacingOccurrences(of: "đ", with: "d")
            .applyingTransform(.stripDiacritics, reverse: false) ?? text.lowercased()
        return folded
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static let humanSignals = [
        "gap nhan vien", "nhan vien dau", "nguoi that", "tu van vien",
        "gap quan ly", "chu shop", "noi chuyen voi nguoi", "khong muon bot",
        "khong muon ai", "bot dung tra loi", "ai dung tra loi",
    ]

    private static let complaintSignals = [
        "khieu nai", "phan nan", "that vong", "lua dao", "hang loi",
        "san pham loi", "bi hong", "giao sai", "gui sai", "sai hang",
        "thieu hang", "giao cham", "cho qua lau", "khong hai long",
        "buc xuc", "qua te", "dich vu te", "doi tra", "hoan tien",
        "tra hang", "bao hanh khong", "khong dung mo ta", "khac hinh",
    ]

    private static let bargainingSignals = [
        "giam gia", "bot gia", "re hon", "mac qua", "dat qua", "fix gia",
        "gia cuoi", "giam them", "bot them", "uu dai them", "co bot khong",
        "gia tot hon", "mua nhieu giam", "lay nhieu giam", "free ship duoc khong",
        "mien ship duoc khong", "bao ship duoc khong",
    ]

    private static func matched(_ text: String, _ signals: [String]) -> [String]? {
        let found = signals.filter { text.contains($0) }
        return found.isEmpty ? nil : found
    }

    private static func containsAny(_ text: String, _ signals: [String]) -> Bool {
        signals.contains { text.contains($0) }
    }

    private static func handoff(_ intent: SGAIIntent, _ signals: [String]) -> SGAIIntentClassification {
        SGAIIntentClassification(
            intent: intent,
            shouldHandoff: true,
            reason: "intent-\(intent.rawValue)",
            matchedSignals: signals
        )
    }

    private static func normal(_ intent: SGAIIntent) -> SGAIIntentClassification {
        SGAIIntentClassification(intent: intent, shouldHandoff: false, reason: "intent-\(intent.rawValue)")
    }
}

public struct SGAIReplyBubble: Equatable, Sendable {
    public var text: String
    /// Độ trễ giả lập gõ phím trước khi gửi bong bóng này.
    public var delaySeconds: Double

    public init(text: String, delaySeconds: Double) {
        self.text = text
        self.delaySeconds = delaySeconds
    }
}

/// Tách câu trả lời AI thành nhiều bong bóng ngắn, tự nhiên như người thật.
/// Không cắt giữa từ, không tách số thập phân, giới hạn số bong bóng.
public enum SGAIReplyBubbleSplitter {
    public static func split(
        _ reply: String,
        maxCharacters: Int = 240,
        maxBubbles: Int = 5
    ) -> [SGAIReplyBubble] {
        let limit = max(40, maxCharacters)
        let bubbleLimit = max(1, maxBubbles)
        let paragraphs = reply
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var pieces: [String] = []
        for paragraph in paragraphs {
            for sentence in sentences(in: paragraph) {
                pieces.append(contentsOf: wrap(sentence, limit: limit))
            }
        }
        pieces = mergeShort(pieces, limit: limit)
        while pieces.count > bubbleLimit {
            pieces = mergeSmallestAdjacent(pieces)
        }
        return pieces.enumerated().map { index, text in
            let typing = min(2.6, max(0.7, Double(text.count) / 55.0))
            return SGAIReplyBubble(text: text, delaySeconds: index == 0 ? min(1.2, typing) : typing)
        }
    }

    private static func sentences(in text: String) -> [String] {
        var result: [String] = []
        var current = ""
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            current.append(character)
            guard ".!?…".contains(character) else { continue }
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            // Không tách 250.000, 1.5 hay dấu chấm trong viết tắt liền chữ.
            if let next, !next.isWhitespace { continue }
            let sentence = current.trimmingCharacters(in: .whitespaces)
            if !sentence.isEmpty { result.append(sentence) }
            current = ""
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { result.append(tail) }
        return result
    }

    private static func wrap(_ text: String, limit: Int) -> [String] {
        guard text.count > limit else { return [text] }
        var result: [String] = []
        var current = ""
        for word in text.split(separator: " ").map(String.init) {
            if current.isEmpty {
                current = word
            } else if current.count + 1 + word.count <= limit {
                current += " " + word
            } else {
                result.append(current)
                current = word
            }
            while current.count > limit {
                let cut = current.index(current.startIndex, offsetBy: limit)
                result.append(String(current[..<cut]))
                current = String(current[cut...]).trimmingCharacters(in: .whitespaces)
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    private static func mergeShort(_ pieces: [String], limit: Int) -> [String] {
        var result: [String] = []
        for piece in pieces {
            if let last = result.last, last.count < 45, last.count + 1 + piece.count <= limit {
                result[result.count - 1] = last + " " + piece
            } else {
                result.append(piece)
            }
        }
        return result
    }

    private static func mergeSmallestAdjacent(_ pieces: [String]) -> [String] {
        guard pieces.count > 1 else { return pieces }
        var bestIndex = 0
        var bestLength = Int.max
        for index in 0..<(pieces.count - 1) {
            let length = pieces[index].count + pieces[index + 1].count
            if length < bestLength {
                bestLength = length
                bestIndex = index
            }
        }
        var result = pieces
        result[bestIndex] = pieces[bestIndex] + " " + pieces[bestIndex + 1]
        result.remove(at: bestIndex + 1)
        return result
    }
}

public extension SGAIReplyOutcome {
    /// Bong bóng sẵn sàng gửi; rỗng khi cần người thật xử lý.
    var bubbles: [SGAIReplyBubble] {
        guard case .ok(let reply) = self else { return [] }
        return SGAIReplyBubbleSplitter.split(reply)
    }
}
