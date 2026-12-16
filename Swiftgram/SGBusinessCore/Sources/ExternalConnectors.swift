import Foundation

// MARK: - Connector API ngân hàng / vận chuyển cấu hình được
//
// Đây là connector GENERIC theo hợp đồng JSON do chính app định nghĩa
// (xem docs/swiftgram-muse/27-external-connectors.md), KHÔNG phải API
// của một ngân hàng/hãng vận chuyển cụ thể nào — chưa hãng nào được
// xác minh/nối sẵn. Người dùng tự cấu hình địa chỉ máy chủ (dịch vụ
// trung gian/relay của họ, hoặc API hãng cấp nếu hãng cho phép và
// trả đúng dạng JSON này / qua relay chuyển đổi), đường dẫn, cách
// xác thực và ánh xạ tên trường. Khoá bí mật KHÔNG nằm trong cấu
// hình này: tầng app cất vào Keychain, chỉ truyền vào bộ nhớ lúc gọi.
//
// Hai cách nhận dữ liệu:
// - REST: app chủ động hỏi máy chủ (danh sách giao dịch ngân hàng,
//   tra cứu một mã vận đơn).
// - Hộp thư webhook: app iOS không có địa chỉ công khai để hãng gọi
//   webhook trực tiếp, nên relay của người dùng nhận webhook từ hãng,
//   xếp hàng sự kiện, app kéo về và kiểm chữ ký HMAC-SHA256 của từng
//   sự kiện trước khi xử lý.
//
// Dữ liệu kéo về đi qua đúng cổng hiện có: tiền ngân hàng vào hộp chờ
// đối soát (không tự gán đơn — gợi ý khớp mã DH…/số tiền như ghi tay),
// trạng thái vận đơn chỉ chuyển theo luật chuyển trạng thái sẵn có.

public enum SGConnectorKind: String, Codable, Sendable, CaseIterable {
    case bank, carrier

    public var title: String {
        switch self {
        case .bank: return "Ngân hàng / thanh toán"
        case .carrier: return "Hãng vận chuyển"
        }
    }
}

public enum SGConnectorMode: String, Codable, Sendable, CaseIterable {
    /// App chủ động gọi REST của máy chủ đã cấu hình.
    case restPoll
    /// Relay nhận webhook từ hãng, app kéo hộp thư sự kiện về.
    case webhookInbox

    public var title: String {
        switch self {
        case .restPoll: return "App chủ động hỏi máy chủ (REST)"
        case .webhookInbox: return "Relay nhận webhook, app kéo sự kiện về"
        }
    }
}

public enum SGConnectorAuthScheme: String, Codable, Sendable, CaseIterable {
    case none, bearer, apiKeyHeader, basic

    public var title: String {
        switch self {
        case .none: return "Không xác thực"
        case .bearer: return "Bearer token"
        case .apiKeyHeader: return "API key trong header riêng"
        case .basic: return "Tên đăng nhập + mật khẩu (Basic)"
        }
    }

    public var needsSecret: Bool { self != .none }
}

/// Ánh xạ tên trường JSON của máy chủ → trường app cần, dạng đường
/// dẫn chấm (vd "data.items", "transaction.amount"). Để trống nghĩa
/// là dùng mặc định của hợp đồng generic.
public struct SGConnectorFieldMapping: Codable, Sendable, Equatable {
    /// Đường dẫn tới mảng giao dịch/sự kiện trong JSON trả về.
    public var itemsPath: String
    /// Đường dẫn tới object vận đơn trong JSON trả về.
    public var itemPath: String
    public var transactionIDPath: String
    public var amountPath: String
    public var contentPath: String
    public var datePath: String
    public var trackingCodePath: String
    public var statusPath: String
    public var codAmountPath: String
    public var carrierFeePath: String

    public init(
        itemsPath: String = "data", itemPath: String = "data",
        transactionIDPath: String = "id", amountPath: String = "amount",
        contentPath: String = "content", datePath: String = "date",
        trackingCodePath: String = "trackingCode",
        statusPath: String = "status", codAmountPath: String = "codAmount",
        carrierFeePath: String = "carrierFee"
    ) {
        self.itemsPath = Self.cleaned(itemsPath)
        self.itemPath = Self.cleaned(itemPath)
        self.transactionIDPath = Self.cleaned(transactionIDPath)
        self.amountPath = Self.cleaned(amountPath)
        self.contentPath = Self.cleaned(contentPath)
        self.datePath = Self.cleaned(datePath)
        self.trackingCodePath = Self.cleaned(trackingCodePath)
        self.statusPath = Self.cleaned(statusPath)
        self.codAmountPath = Self.cleaned(codAmountPath)
        self.carrierFeePath = Self.cleaned(carrierFeePath)
    }

    private static func cleaned(_ raw: String) -> String {
        String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(128))
    }

    private enum CodingKeys: String, CodingKey {
        case itemsPath, itemPath, transactionIDPath, amountPath, contentPath
        case datePath, trackingCodePath, statusPath, codAmountPath
        case carrierFeePath
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = SGConnectorFieldMapping()
        itemsPath = Self.cleaned(
            try c.decodeIfPresent(String.self, forKey: .itemsPath)
                ?? fallback.itemsPath)
        itemPath = Self.cleaned(
            try c.decodeIfPresent(String.self, forKey: .itemPath)
                ?? fallback.itemPath)
        transactionIDPath = Self.cleaned(
            try c.decodeIfPresent(String.self, forKey: .transactionIDPath)
                ?? fallback.transactionIDPath)
        amountPath = Self.cleaned(
            try c.decodeIfPresent(String.self, forKey: .amountPath)
                ?? fallback.amountPath)
        contentPath = Self.cleaned(
            try c.decodeIfPresent(String.self, forKey: .contentPath)
                ?? fallback.contentPath)
        datePath = Self.cleaned(
            try c.decodeIfPresent(String.self, forKey: .datePath)
                ?? fallback.datePath)
        trackingCodePath = Self.cleaned(
            try c.decodeIfPresent(String.self, forKey: .trackingCodePath)
                ?? fallback.trackingCodePath)
        statusPath = Self.cleaned(
            try c.decodeIfPresent(String.self, forKey: .statusPath)
                ?? fallback.statusPath)
        codAmountPath = Self.cleaned(
            try c.decodeIfPresent(String.self, forKey: .codAmountPath)
                ?? fallback.codAmountPath)
        carrierFeePath = Self.cleaned(
            try c.decodeIfPresent(String.self, forKey: .carrierFeePath)
                ?? fallback.carrierFeePath)
    }
}

/// Cấu hình một kết nối ngoài. Không chứa bí mật: khoá API/token/mật
/// khẩu và khoá kiểm chữ ký webhook nằm trong Keychain ở tầng app,
/// tra theo `id` của cấu hình này.
public struct SGExternalConnectorConfig: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var kind: SGConnectorKind
    public var mode: SGConnectorMode
    public var displayName: String
    /// Địa chỉ gốc máy chủ, bắt buộc https (vd https://relay.example.com/api).
    public var baseURLString: String
    public var authScheme: SGConnectorAuthScheme
    /// Tên header khi `authScheme == .apiKeyHeader` (vd "X-Api-Key").
    public var authHeaderName: String
    /// Tên đăng nhập khi `authScheme == .basic` (mật khẩu ở Keychain).
    public var username: String
    /// Chỉ với kết nối vận chuyển: giới hạn đồng bộ cho một hãng;
    /// nil = mọi kiện đang giao có mã vận đơn.
    public var carrier: SGCarrier?
    /// Đường dẫn danh sách giao dịch (ngân hàng, REST).
    public var transactionsPath: String
    /// Đường dẫn tra vận đơn, chứa `{trackingCode}` (vận chuyển, REST).
    public var trackingPath: String
    /// Đường dẫn hộp thư sự kiện webhook trên relay.
    public var eventsPath: String
    public var fieldMapping: SGConnectorFieldMapping
    /// Ánh xạ trạng thái thô của máy chủ (không phân biệt hoa/thường)
    /// → `SGShipmentStatus.rawValue`. Người dùng sửa theo hãng của họ.
    public var statusMapping: [String: String]
    public var isEnabled: Bool
    public var lastSyncAt: Date?
    /// Kết quả lần đồng bộ gần nhất để hiện trên giao diện; không
    /// chứa bí mật hay nội dung giao dịch.
    public var lastSyncMessage: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(), kind: SGConnectorKind = .bank,
        mode: SGConnectorMode = .restPoll, displayName: String = "",
        baseURLString: String = "",
        authScheme: SGConnectorAuthScheme = .bearer,
        authHeaderName: String = "X-Api-Key", username: String = "",
        carrier: SGCarrier? = nil,
        transactionsPath: String = "transactions",
        trackingPath: String = "shipments/{trackingCode}",
        eventsPath: String = "events",
        fieldMapping: SGConnectorFieldMapping = SGConnectorFieldMapping(),
        statusMapping: [String: String] = SGExternalConnectorConfig.defaultStatusMapping,
        isEnabled: Bool = true, lastSyncAt: Date? = nil,
        lastSyncMessage: String? = nil,
        createdAt: Date = Date(), updatedAt: Date? = nil
    ) {
        self.id = id
        self.kind = kind
        self.mode = mode
        self.displayName = String(
            displayName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        self.baseURLString = baseURLString
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.authScheme = authScheme
        self.authHeaderName = authHeaderName
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.username = String(
            username.trimmingCharacters(in: .whitespacesAndNewlines).prefix(128))
        self.carrier = carrier
        self.transactionsPath = Self.cleanedPath(transactionsPath)
        self.trackingPath = Self.cleanedPath(trackingPath)
        self.eventsPath = Self.cleanedPath(eventsPath)
        self.fieldMapping = fieldMapping
        self.statusMapping = Self.normalizedStatusMapping(statusMapping)
        self.isEnabled = isEnabled
        self.lastSyncAt = lastSyncAt
        self.lastSyncMessage = lastSyncMessage.map {
            String($0.prefix(300))
        }
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    private static func cleanedPath(_ raw: String) -> String {
        String(raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .prefix(256))
    }

    public static func normalizedStatusMapping(
        _ raw: [String: String]
    ) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in raw {
            let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let cleanValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanKey.isEmpty,
                  SGShipmentStatus(rawValue: cleanValue) != nil else { continue }
            result[String(cleanKey.prefix(64))] = cleanValue
        }
        return result
    }

    /// Ánh xạ mặc định cho các mã trạng thái tiếng Anh thông dụng của
    /// hợp đồng generic — không phải mã của hãng cụ thể nào; người
    /// dùng sửa lại theo máy chủ/hãng của họ.
    public static var defaultStatusMapping: [String: String] {
        [
            "preparing": "preparing", "pending": "preparing",
            "handed_over": "handedOver", "picked_up": "handedOver",
            "in_transit": "inTransit", "shipping": "inTransit",
            "out_for_delivery": "outForDelivery",
            "delivering": "outForDelivery",
            "delivered": "delivered", "success": "delivered",
            "delivery_failed": "deliveryFailed", "failed": "deliveryFailed",
            "returned": "returned", "return": "returned",
            "cancelled": "cancelled", "canceled": "cancelled",
        ]
    }

    /// Đọc ánh xạ trạng thái từ văn bản nhiều dòng "mã_máy_chủ=delivered"
    /// để giao diện sửa đơn giản; dòng sai bị bỏ, báo số dòng bỏ qua.
    public static func parseStatusMappingText(
        _ text: String
    ) -> (mapping: [String: String], skippedLines: Int) {
        var raw: [String: String] = [:]
        var skipped = 0
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let parts = trimmed.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { skipped += 1; continue }
            raw[String(parts[0])] = String(parts[1])
        }
        let mapping = normalizedStatusMapping(raw)
        skipped += raw.count - mapping.count
        return (mapping, skipped)
    }

    public var statusMappingText: String {
        statusMapping.keys.sorted()
            .map { "\($0)=\(statusMapping[$0] ?? "")" }
            .joined(separator: "\n")
    }

    public var baseURL: URL? {
        guard let url = URL(string: baseURLString),
              url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    public var validationError: String? {
        if displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Đặt tên cho kết nối để phân biệt, vd “Relay ngân hàng của shop”."
        }
        guard let url = URL(string: baseURLString), url.host != nil else {
            return "Địa chỉ máy chủ chưa đúng dạng, vd https://relay.example.com/api."
        }
        if url.scheme?.lowercased() != "https" {
            return "Địa chỉ máy chủ phải dùng https để khoá và dữ liệu tiền không đi qua đường không mã hoá."
        }
        if url.user != nil || url.password != nil {
            return "Không ghi tên đăng nhập/mật khẩu trong địa chỉ máy chủ. Nhập ở ô xác thực để cất vào Keychain."
        }
        if authScheme == .apiKeyHeader, !Self.isValidHeaderName(authHeaderName) {
            return "Tên header API key chưa đúng dạng, vd X-Api-Key."
        }
        if authScheme == .basic, username.isEmpty {
            return "Nhập tên đăng nhập cho cách xác thực Basic."
        }
        switch (kind, mode) {
        case (.bank, .restPoll) where transactionsPath.isEmpty:
            return "Nhập đường dẫn danh sách giao dịch, vd transactions."
        case (.carrier, .restPoll):
            if trackingPath.isEmpty || !trackingPath.contains("{trackingCode}") {
                return "Đường dẫn tra vận đơn phải chứa {trackingCode}, vd shipments/{trackingCode}."
            }
        case (_, .webhookInbox) where eventsPath.isEmpty:
            return "Nhập đường dẫn hộp thư sự kiện trên relay, vd events."
        default:
            break
        }
        if kind == .carrier, statusMapping.isEmpty {
            return "Ánh xạ trạng thái đang trống nên app không hiểu trạng thái hãng trả về. Thêm ít nhất một dòng, vd delivered=delivered."
        }
        return nil
    }

    static func isValidHeaderName(_ name: String) -> Bool {
        let forbidden: Set<String> = [
            "host", "content-length", "content-type", "connection",
            "cookie", "set-cookie",
        ]
        guard !name.isEmpty, name.count <= 64,
              !forbidden.contains(name.lowercased()) else { return false }
        return name.allSatisfy {
            $0.isLetter || $0.isNumber || "!#$%&'*+-.^_`|~".contains($0)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, mode, displayName, baseURLString, authScheme
        case authHeaderName, username, carrier, transactionsPath
        case trackingPath, eventsPath, fieldMapping, statusMapping
        case isEnabled, lastSyncAt, lastSyncMessage, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = SGExternalConnectorConfig()
        id = try c.decode(UUID.self, forKey: .id)
        kind = SGConnectorKind(
            rawValue: try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        ) ?? .bank
        mode = SGConnectorMode(
            rawValue: try c.decodeIfPresent(String.self, forKey: .mode) ?? ""
        ) ?? .restPoll
        displayName = String(
            (try c.decodeIfPresent(String.self, forKey: .displayName) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        baseURLString = (try c.decodeIfPresent(String.self, forKey: .baseURLString) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        authScheme = SGConnectorAuthScheme(
            rawValue: try c.decodeIfPresent(String.self, forKey: .authScheme) ?? ""
        ) ?? .bearer
        authHeaderName = (try c.decodeIfPresent(String.self, forKey: .authHeaderName)
            ?? fallback.authHeaderName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        username = String(
            (try c.decodeIfPresent(String.self, forKey: .username) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).prefix(128))
        carrier = (try c.decodeIfPresent(String.self, forKey: .carrier))
            .flatMap { SGCarrier(rawValue: $0) }
        transactionsPath = Self.cleanedPath(
            try c.decodeIfPresent(String.self, forKey: .transactionsPath)
                ?? fallback.transactionsPath)
        trackingPath = Self.cleanedPath(
            try c.decodeIfPresent(String.self, forKey: .trackingPath)
                ?? fallback.trackingPath)
        eventsPath = Self.cleanedPath(
            try c.decodeIfPresent(String.self, forKey: .eventsPath)
                ?? fallback.eventsPath)
        fieldMapping = try c.decodeIfPresent(
            SGConnectorFieldMapping.self, forKey: .fieldMapping)
            ?? SGConnectorFieldMapping()
        statusMapping = Self.normalizedStatusMapping(
            try c.decodeIfPresent([String: String].self, forKey: .statusMapping)
                ?? Self.defaultStatusMapping)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        lastSyncAt = try c.decodeIfPresent(Date.self, forKey: .lastSyncAt)
        lastSyncMessage = (try c.decodeIfPresent(String.self, forKey: .lastSyncMessage))
            .map { String($0.prefix(300)) }
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }
}

/// Tóm tắt kết nối cho giao diện: cấu hình + có khoá trong Keychain
/// hay chưa. Không bao giờ chứa giá trị khoá.
public struct SGConnectorSummary: Sendable, Equatable, Identifiable {
    public var config: SGExternalConnectorConfig
    public var hasSecret: Bool
    public var hasWebhookSecret: Bool
    public var id: UUID { config.id }

    public init(
        config: SGExternalConnectorConfig, hasSecret: Bool = false,
        hasWebhookSecret: Bool = false
    ) {
        self.config = config
        self.hasSecret = hasSecret
        self.hasWebhookSecret = hasWebhookSecret
    }

    public var readinessMessage: String? {
        if let error = config.validationError { return error }
        if config.authScheme.needsSecret, !hasSecret {
            return "Chưa nhập khoá xác thực (cất trong Keychain của máy)."
        }
        if config.mode == .webhookInbox, !hasWebhookSecret {
            return "Chưa nhập khoá kiểm chữ ký webhook của relay."
        }
        if !config.isEnabled { return "Kết nối đang tắt." }
        return nil
    }
}

// MARK: - Lỗi & vận chuyển HTTP trừu tượng

public enum SGConnectorError: Error, Equatable, Sendable {
    case invalidConfiguration(String)
    case missingSecret
    case missingWebhookSecret
    case httpStatus(Int)
    case responseTooLarge
    case invalidJSON
    case unexpectedShape(String)
    case transport(String)

    public var userMessage: String {
        switch self {
        case .invalidConfiguration(let message):
            return message
        case .missingSecret:
            return "Chưa có khoá xác thực trong Keychain. Mở cấu hình kết nối và nhập khoá."
        case .missingWebhookSecret:
            return "Chưa có khoá kiểm chữ ký webhook trong Keychain nên không xử lý sự kiện nào."
        case .httpStatus(let status):
            switch status {
            case 401, 403:
                return "Máy chủ từ chối khoá xác thực (HTTP \(status)). Kiểm tra khoá và quyền của tài khoản/API key ở phía hãng/dịch vụ trung gian."
            case 404:
                return "Máy chủ không có đường dẫn này (HTTP 404). Kiểm tra địa chỉ máy chủ và đường dẫn đã cấu hình."
            case 429:
                return "Máy chủ giới hạn tần suất gọi (HTTP 429). Chờ một lúc rồi đồng bộ lại."
            case 500...599:
                return "Máy chủ đang lỗi (HTTP \(status)). Thử lại sau; dữ liệu hiện có không bị đổi."
            default:
                return "Máy chủ trả HTTP \(status). Kiểm tra cấu hình kết nối."
            }
        case .responseTooLarge:
            return "Máy chủ trả dữ liệu quá lớn nên app dừng để tránh treo máy. Thu hẹp khoảng thời gian đồng bộ ở phía relay/máy chủ."
        case .invalidJSON:
            return "Máy chủ trả dữ liệu không phải JSON đúng dạng. Kiểm tra địa chỉ/đường dẫn có trỏ đúng API không."
        case .unexpectedShape(let detail):
            return "JSON máy chủ trả về không đúng dạng đã cấu hình: \(detail)"
        case .transport(let detail):
            return "Không gọi được máy chủ: \(detail)"
        }
    }
}

/// Yêu cầu HTTP đã dựng xong (header có thể chứa khoá trong bộ nhớ —
/// tầng vận chuyển không được ghi log yêu cầu này).
public struct SGConnectorHTTPRequest: Sendable, Equatable {
    public var method: String
    public var url: URL
    public var headers: [String: String]
}

public struct SGConnectorHTTPResponse: Sendable, Equatable {
    public var statusCode: Int
    public var data: Data

    public init(statusCode: Int, data: Data) {
        self.statusCode = statusCode
        self.data = data
    }
}

/// Lớp mạng do tầng app cấp (URLSession thật). Lõi không tự mở mạng
/// để test bằng mock và để tầng app quyết định timeout/proxy.
public protocol SGConnectorTransport: Sendable {
    func perform(_ request: SGConnectorHTTPRequest) async throws
        -> SGConnectorHTTPResponse
}

// MARK: - Dữ liệu đã chuẩn hoá từ máy chủ

/// Một giao dịch ngân hàng máy chủ báo. `amountVND` có dấu: dương là
/// tiền vào, âm là tiền ra/hoàn.
public struct SGExternalBankTransaction: Sendable, Equatable {
    public var externalID: String
    public var signedAmountVND: Int
    public var content: String
    public var occurredAt: Date

    public init(
        externalID: String, signedAmountVND: Int, content: String,
        occurredAt: Date
    ) {
        self.externalID = String(externalID.prefix(128))
        self.signedAmountVND = signedAmountVND
        self.content = String(content.prefix(500))
        self.occurredAt = occurredAt
    }
}

/// Trạng thái vận đơn máy chủ báo cho một mã vận đơn.
public struct SGExternalShipmentUpdate: Sendable, Equatable {
    public var trackingCode: String
    public var rawStatus: String
    public var codAmountVND: Int?
    public var carrierFeeVND: Int?

    public init(
        trackingCode: String, rawStatus: String,
        codAmountVND: Int? = nil, carrierFeeVND: Int? = nil
    ) {
        self.trackingCode = SGShipment.normalizedTrackingCode(trackingCode)
        self.rawStatus = String(rawStatus.prefix(64))
        self.codAmountVND = codAmountVND.map { max(0, $0) }
        self.carrierFeeVND = carrierFeeVND.map { max(0, $0) }
    }
}

public struct SGConnectorSyncSummary: Sendable, Equatable {
    public var importedPayments: Int = 0
    public var updatedShipments: Int = 0
    public var skippedDuplicates: Int = 0
    public var skippedUnchanged: Int = 0
    public var skippedInvalid: Int = 0
    public var failed: Int = 0
    public var message: String = ""
    public var isError: Bool = false

    public init() {}
}

// MARK: - Client generic

public struct SGConnectorClient: Sendable {
    public var transport: any SGConnectorTransport
    /// Trần dung lượng một phản hồi; quá là dừng, không nuốt cả file.
    public var maxResponseBytes: Int

    public init(
        transport: any SGConnectorTransport,
        maxResponseBytes: Int = 2_000_000
    ) {
        self.transport = transport
        self.maxResponseBytes = max(1_024, maxResponseBytes)
    }

    // MARK: Dựng yêu cầu

    public func makeRequest(
        config: SGExternalConnectorConfig, path: String,
        query: [URLQueryItem] = [], secret: String?
    ) throws -> SGConnectorHTTPRequest {
        if let error = config.validationError {
            throw SGConnectorError.invalidConfiguration(error)
        }
        guard let base = config.baseURL else {
            throw SGConnectorError.invalidConfiguration(
                "Địa chỉ máy chủ chưa đúng dạng https.")
        }
        var url = base
        for segment in path.split(separator: "/") where !segment.isEmpty {
            url.appendPathComponent(String(segment))
        }
        if !query.isEmpty {
            guard var components = URLComponents(
                url: url, resolvingAgainstBaseURL: false) else {
                throw SGConnectorError.invalidConfiguration(
                    "Không dựng được địa chỉ gọi máy chủ.")
            }
            components.queryItems = (components.queryItems ?? []) + query
            guard let withQuery = components.url else {
                throw SGConnectorError.invalidConfiguration(
                    "Không dựng được địa chỉ gọi máy chủ.")
            }
            url = withQuery
        }
        var headers = ["Accept": "application/json"]
        switch config.authScheme {
        case .none:
            break
        case .bearer, .apiKeyHeader, .basic:
            guard let secret, !secret.isEmpty else {
                throw SGConnectorError.missingSecret
            }
            switch config.authScheme {
            case .bearer:
                headers["Authorization"] = "Bearer \(secret)"
            case .apiKeyHeader:
                headers[config.authHeaderName] = secret
            case .basic:
                let raw = "\(config.username):\(secret)"
                headers["Authorization"] =
                    "Basic \(Data(raw.utf8).base64EncodedString())"
            case .none:
                break
            }
        }
        return SGConnectorHTTPRequest(method: "GET", url: url, headers: headers)
    }

    private func fetchJSON(
        config: SGExternalConnectorConfig, path: String,
        query: [URLQueryItem] = [], secret: String?
    ) async throws -> Any {
        let request = try makeRequest(
            config: config, path: path, query: query, secret: secret)
        let response: SGConnectorHTTPResponse
        do {
            response = try await transport.perform(request)
        } catch let error as SGConnectorError {
            throw error
        } catch {
            throw SGConnectorError.transport(error.localizedDescription)
        }
        guard (200...299).contains(response.statusCode) else {
            throw SGConnectorError.httpStatus(response.statusCode)
        }
        guard response.data.count <= maxResponseBytes else {
            throw SGConnectorError.responseTooLarge
        }
        do {
            return try JSONSerialization.jsonObject(with: response.data)
        } catch {
            throw SGConnectorError.invalidJSON
        }
    }

    private static func sinceQuery(_ since: Date?) -> [URLQueryItem] {
        guard let since else { return [] }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return [URLQueryItem(
            name: "since", value: formatter.string(from: since))]
    }

    // MARK: Ngân hàng (REST)

    public func fetchBankTransactions(
        config: SGExternalConnectorConfig, secret: String?,
        since: Date?
    ) async throws -> [SGExternalBankTransaction] {
        let json = try await fetchJSON(
            config: config, path: config.transactionsPath,
            query: Self.sinceQuery(since), secret: secret)
        return try Self.parseBankTransactions(json: json, config: config)
    }

    // MARK: Vận chuyển (REST)

    public func fetchShipmentUpdate(
        config: SGExternalConnectorConfig, secret: String?,
        trackingCode: String
    ) async throws -> SGExternalShipmentUpdate {
        let code = SGShipment.normalizedTrackingCode(trackingCode)
        let path = config.trackingPath.replacingOccurrences(
            of: "{trackingCode}", with: code)
        let json = try await fetchJSON(
            config: config, path: path, secret: secret)
        return try Self.parseShipmentUpdate(
            json: json, config: config, fallbackTrackingCode: code)
    }

    // MARK: Hộp thư webhook qua relay

    public struct WebhookFetchResult: Sendable, Equatable {
        public var bankTransactions: [SGExternalBankTransaction] = []
        public var shipmentUpdates: [SGExternalShipmentUpdate] = []
        /// Sự kiện sai chữ ký/thiếu khoá kiểm: bỏ, không xử lý.
        public var rejectedSignatures: Int = 0
        /// Sự kiện đúng chữ ký nhưng nội dung không đọc được.
        public var invalidEvents: Int = 0
    }

    /// Kéo sự kiện từ relay và kiểm chữ ký từng sự kiện:
    /// `signature` = HMAC-SHA256 hex của chuỗi `payload` (JSON gốc)
    /// bằng khoá webhook. Sự kiện sai chữ ký không bao giờ vào đối
    /// soát/vận đơn.
    public func fetchWebhookEvents(
        config: SGExternalConnectorConfig, secret: String?,
        webhookSecret: String?, since: Date?
    ) async throws -> WebhookFetchResult {
        guard let webhookSecret, !webhookSecret.isEmpty else {
            throw SGConnectorError.missingWebhookSecret
        }
        let json = try await fetchJSON(
            config: config, path: config.eventsPath,
            query: Self.sinceQuery(since), secret: secret)
        return try Self.parseWebhookEvents(
            json: json, config: config, webhookSecret: webhookSecret)
    }

    // MARK: Phân tích JSON theo ánh xạ trường

    public static func parseBankTransactions(
        json: Any, config: SGExternalConnectorConfig
    ) throws -> [SGExternalBankTransaction] {
        let items = try itemArray(json: json, mapping: config.fieldMapping)
        return items.compactMap {
            parseBankTransaction(item: $0, mapping: config.fieldMapping)
        }
    }

    public static func parseShipmentUpdate(
        json: Any, config: SGExternalConnectorConfig,
        fallbackTrackingCode: String
    ) throws -> SGExternalShipmentUpdate {
        let mapping = config.fieldMapping
        let object = itemObject(json: json, mapping: mapping) ?? json
        guard let update = parseShipmentUpdate(
            item: object, mapping: mapping,
            fallbackTrackingCode: fallbackTrackingCode) else {
            throw SGConnectorError.unexpectedShape(
                "không thấy trường trạng thái “\(mapping.statusPath)”. Kiểm tra ánh xạ trường.")
        }
        return update
    }

    public static func parseWebhookEvents(
        json: Any, config: SGExternalConnectorConfig,
        webhookSecret: String
    ) throws -> WebhookFetchResult {
        let items = try itemArray(json: json, mapping: config.fieldMapping)
        var result = WebhookFetchResult()
        for item in items {
            guard let event = item as? [String: Any],
                  let type = stringValue(event["type"]),
                  let payload = stringValue(event["payload"]),
                  let signature = stringValue(event["signature"]) else {
                result.invalidEvents += 1
                continue
            }
            guard verifyWebhookSignature(
                payload: payload, signatureHex: signature,
                secret: webhookSecret) else {
                result.rejectedSignatures += 1
                continue
            }
            guard let payloadJSON = try? JSONSerialization.jsonObject(
                with: Data(payload.utf8)) else {
                result.invalidEvents += 1
                continue
            }
            switch type {
            case "bank.transaction":
                if let transaction = parseBankTransaction(
                    item: payloadJSON, mapping: config.fieldMapping) {
                    result.bankTransactions.append(transaction)
                } else {
                    result.invalidEvents += 1
                }
            case "carrier.status":
                if let update = parseShipmentUpdate(
                    item: payloadJSON, mapping: config.fieldMapping,
                    fallbackTrackingCode: "") {
                    result.shipmentUpdates.append(update)
                } else {
                    result.invalidEvents += 1
                }
            default:
                result.invalidEvents += 1
            }
        }
        return result
    }

    /// Kiểm chữ ký webhook so sánh hằng-thời-gian trên byte đã giải mã.
    public static func verifyWebhookSignature(
        payload: String, signatureHex: String, secret: String
    ) -> Bool {
        guard let provided = hexDecode(signatureHex) else { return false }
        let expected = SGBackupCrypto.hmacSHA256(
            key: Data(secret.utf8), message: Data(payload.utf8))
        guard provided.count == expected.count else { return false }
        var diff: UInt8 = 0
        for index in 0..<provided.count {
            diff |= provided[provided.startIndex + index]
                ^ expected[expected.startIndex + index]
        }
        return diff == 0
    }

    static func hexDecode(_ hex: String) -> Data? {
        let clean = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard clean.count % 2 == 0, !clean.isEmpty else { return nil }
        var data = Data()
        data.reserveCapacity(clean.count / 2)
        var index = clean.startIndex
        while index < clean.endIndex {
            let next = clean.index(index, offsetBy: 2)
            guard let byte = UInt8(clean[index..<next], radix: 16) else {
                return nil
            }
            data.append(byte)
            index = next
        }
        return data
    }

    // MARK: Đọc trường JSON

    static func value(at path: String, in json: Any) -> Any? {
        if path.isEmpty { return json }
        var current: Any = json
        for segment in path.split(separator: ".") {
            let key = String(segment)
            if let dict = current as? [String: Any], let next = dict[key] {
                current = next
            } else if let array = current as? [Any],
                      let index = Int(key), array.indices.contains(index) {
                current = array[index]
            } else {
                return nil
            }
        }
        return current
    }

    static func itemArray(
        json: Any, mapping: SGConnectorFieldMapping
    ) throws -> [Any] {
        if let array = value(at: mapping.itemsPath, in: json) as? [Any] {
            return array
        }
        if let array = json as? [Any] { return array }
        throw SGConnectorError.unexpectedShape(
            "không thấy mảng tại “\(mapping.itemsPath)”. Kiểm tra ánh xạ trường danh sách.")
    }

    static func itemObject(
        json: Any, mapping: SGConnectorFieldMapping
    ) -> Any? {
        if let object = value(at: mapping.itemPath, in: json),
           object is [String: Any] {
            return object
        }
        return nil
    }

    static func stringValue(_ raw: Any?) -> String? {
        switch raw {
        case let text as String:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case let number as NSNumber:
            return number.stringValue
        default:
            return nil
        }
    }

    /// Số tiền VND từ số hoặc chuỗi ("1.500.000", "1,500,000đ",
    /// "-200000", 1500000.0). Trả nil khi không đọc được/chưa chắc.
    static func amountValue(_ raw: Any?) -> Int? {
        if let number = raw as? NSNumber {
            let value = number.doubleValue
            guard value.isFinite, abs(value) <= 9_000_000_000_000_000 else {
                return nil
            }
            return Int(value.rounded())
        }
        guard var text = stringValue(raw) else { return nil }
        text = text.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: "")
        for suffix in ["VND", "vnd", "VNĐ", "vnđ", "đ", "₫"] {
            if text.hasSuffix(suffix) {
                text = String(text.dropLast(suffix.count))
            }
        }
        var sign = 1
        if text.hasPrefix("-") {
            sign = -1
            text = String(text.dropFirst())
        } else if text.hasPrefix("+") {
            text = String(text.dropFirst())
        }
        guard !text.isEmpty,
              text.allSatisfy({ $0.isNumber || $0 == "." || $0 == "," })
        else { return nil }
        // Dạng nhóm nghìn 1.500.000 / 1,500,000: bỏ dấu phân cách.
        let groups = text.split(whereSeparator: { $0 == "." || $0 == "," })
        if groups.count > 1,
           groups.dropFirst().allSatisfy({ $0.count == 3 }) {
            text = groups.joined()
        } else if let separator = text.lastIndex(where: { $0 == "." || $0 == "," }) {
            // Phần thập phân (vd 1500000.00): VND nguyên, làm tròn.
            let integerPart = text[..<separator]
                .filter { $0.isNumber }
            let fractionPart = text[text.index(after: separator)...]
            guard let whole = Int(integerPart) else { return nil }
            let fraction = Double("0." + fractionPart) ?? 0
            return sign * (whole + (fraction >= 0.5 ? 1 : 0))
        }
        guard let value = Int(text) else { return nil }
        return sign * value
    }

    /// Ngày từ ISO8601, epoch giây/mili-giây, hoặc
    /// "yyyy-MM-dd HH:mm:ss" / "dd/MM/yyyy HH:mm:ss" theo giờ máy.
    static func dateValue(_ raw: Any?) -> Date? {
        if let number = raw as? NSNumber {
            return epochDate(number.doubleValue)
        }
        guard let text = stringValue(raw) else { return nil }
        if let epoch = Double(text), text.allSatisfy({
            $0.isNumber || $0 == "." || $0 == "-"
        }) {
            return epochDate(epoch)
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: text) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: text) { return date }
        for format in [
            "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss",
            "dd/MM/yyyy HH:mm:ss", "dd/MM/yyyy HH:mm", "yyyy-MM-dd",
        ] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone.current
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    private static func epochDate(_ value: Double) -> Date? {
        guard value.isFinite, value > 0 else { return nil }
        // Trên 10^11 coi là mili-giây.
        let seconds = value > 100_000_000_000 ? value / 1_000 : value
        guard seconds < 4_102_444_800 else { return nil } // trước 2100
        return Date(timeIntervalSince1970: seconds)
    }

    static func parseBankTransaction(
        item: Any, mapping: SGConnectorFieldMapping
    ) -> SGExternalBankTransaction? {
        guard item is [String: Any],
              let amount = amountValue(value(at: mapping.amountPath, in: item)),
              amount != 0,
              let date = dateValue(value(at: mapping.datePath, in: item))
        else { return nil }
        let externalID = stringValue(
            value(at: mapping.transactionIDPath, in: item)) ?? ""
        let content = stringValue(
            value(at: mapping.contentPath, in: item)) ?? ""
        guard !externalID.isEmpty || !content.isEmpty else { return nil }
        return SGExternalBankTransaction(
            externalID: externalID, signedAmountVND: amount,
            content: content, occurredAt: date)
    }

    static func parseShipmentUpdate(
        item: Any, mapping: SGConnectorFieldMapping,
        fallbackTrackingCode: String
    ) -> SGExternalShipmentUpdate? {
        guard item is [String: Any],
              let rawStatus = stringValue(
                value(at: mapping.statusPath, in: item)) else { return nil }
        let trackingCode = stringValue(
            value(at: mapping.trackingCodePath, in: item))
            ?? fallbackTrackingCode
        return SGExternalShipmentUpdate(
            trackingCode: trackingCode, rawStatus: rawStatus,
            codAmountVND: amountValue(
                value(at: mapping.codAmountPath, in: item)),
            carrierFeeVND: amountValue(
                value(at: mapping.carrierFeePath, in: item)))
    }
}

// MARK: - Lập kế hoạch áp dụng vào đối soát / vận chuyển hiện có

public enum SGConnectorSyncPlanner {
    public struct BankImportPlan: Sendable, Equatable {
        public var paymentsToImport: [SGPaymentRecord] = []
        public var skippedDuplicates: Int = 0
        public var skippedInvalid: Int = 0
    }

    /// Biến giao dịch máy chủ báo thành bản ghi tiền CHƯA gán đơn để
    /// vào hộp chờ đối soát (gợi ý khớp mã DH…/số tiền và người bán
    /// xác nhận như ghi tay — không tự gán). Trùng mã giao dịch + số
    /// tiền + chiều tiền với bản ghi đã có (kể cả ghi tay trước đó)
    /// thì bỏ qua, không ghi tiền hai lần.
    public static func planBankImport(
        transactions: [SGExternalBankTransaction],
        existingPayments: [SGPaymentRecord],
        connectorName: String, now: Date = Date()
    ) -> BankImportPlan {
        var plan = BankImportPlan()
        var known = existingPayments
        for transaction in transactions {
            guard transaction.signedAmountVND != 0,
                  transaction.occurredAt
                    <= now.addingTimeInterval(24 * 60 * 60) else {
                plan.skippedInvalid += 1
                continue
            }
            let direction: SGPaymentDirection =
                transaction.signedAmountVND >= 0 ? .received : .refund
            // Mã giao dịch của máy chủ là khoá chống trùng; nội dung
            // chuyển khoản (chứa mã đơn DH…) nằm ở ghi chú, vẫn được
            // gợi ý khớp đơn tìm thấy.
            let reference = transaction.externalID.isEmpty
                ? transaction.content : transaction.externalID
            var noteParts: [String] = []
            if !transaction.content.isEmpty,
               transaction.content != reference {
                noteParts.append(transaction.content)
            }
            noteParts.append("Tự động từ kết nối \(connectorName)")
            let payment = SGPaymentRecord(
                orderID: nil,
                amountVND: abs(transaction.signedAmountVND),
                method: .bankTransfer, direction: direction,
                reference: reference,
                note: noteParts.joined(separator: " · "),
                receivedAt: transaction.occurredAt, createdAt: now)
            if known.contains(where: { $0.isDuplicate(of: payment) }) {
                plan.skippedDuplicates += 1
                continue
            }
            plan.paymentsToImport.append(payment)
            known.append(payment)
        }
        return plan
    }

    public enum CarrierUpdateOutcome: Sendable, Equatable {
        case updated(SGShipment)
        case unchanged
        /// Máy chủ báo trạng thái chưa có trong ánh xạ: không đoán.
        case unmappedStatus(String)
        /// Chuyển trạng thái không hợp lệ theo luật hiện có (vd kiện
        /// đã hoàn/huỷ mà máy chủ báo đang giao): giữ nguyên, báo rõ.
        case invalidTransition(from: SGShipmentStatus, to: SGShipmentStatus)
    }

    /// Áp trạng thái/COD/phí máy chủ báo vào một kiện, tôn trọng luật
    /// chuyển trạng thái sẵn có. COD/phí chỉ cập nhật khi máy chủ báo
    /// số dương khác hiện tại — không xoá số người bán đã ghi bằng 0.
    public static func planCarrierUpdate(
        shipment: SGShipment, update: SGExternalShipmentUpdate,
        statusMapping: [String: String], now: Date = Date()
    ) -> CarrierUpdateOutcome {
        let key = update.rawStatus
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let mapped = statusMapping[key],
              let next = SGShipmentStatus(rawValue: mapped) else {
            return .unmappedStatus(update.rawStatus)
        }
        guard shipment.status.canTransition(to: next) else {
            return .invalidTransition(from: shipment.status, to: next)
        }
        var updated = shipment
        updated.status = next
        if let cod = update.codAmountVND, cod > 0 {
            updated.codAmountVND = cod
        }
        if let fee = update.carrierFeeVND, fee > 0 {
            updated.carrierFeeVND = fee
        }
        guard updated != shipment else { return .unchanged }
        updated.updatedAt = now
        return .updated(updated)
    }

    /// Kiện cần hỏi trạng thái: đang đi/giao lỗi, có mã vận đơn, đúng
    /// hãng nếu kết nối giới hạn hãng. Trần số kiện một lần đồng bộ
    /// để không gọi máy chủ hàng trăm lần một lúc.
    public static func shipmentsToSync(
        shipments: [SGShipment], config: SGExternalConnectorConfig,
        limit: Int = 50
    ) -> [SGShipment] {
        shipments
            .filter {
                $0.status.isActive && !$0.trackingCode.isEmpty
                    && (config.carrier == nil || $0.carrier == config.carrier)
            }
            .sorted { $0.updatedAt < $1.updatedAt }
            .prefix(max(0, limit))
            .map { $0 }
    }
}
