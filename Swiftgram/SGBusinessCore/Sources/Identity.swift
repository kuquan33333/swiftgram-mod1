import Foundation

/// Nền tảng nhắn tin được Business Suite hỗ trợ.
/// Facebook cá nhân tách riêng khỏi Fanpage vì rủi ro và giao thức khác hẳn.
public enum SGPlatform: String, Codable, CaseIterable, Sendable {
    case telegram
    case zalo
    case facebookPage
    case facebookPersonal
}

/// Khoá tài khoản gửi. Mọi hội thoại, tác vụ và dữ liệu CRM đều phải gắn khoá này
/// để không bao giờ trả lời nhầm nick.
public struct SGAccountKey: Hashable, Codable, Sendable, CustomStringConvertible {
    public let platform: SGPlatform
    public let localAccountID: String

    public init(platform: SGPlatform, localAccountID: String) {
        self.platform = platform
        self.localAccountID = localAccountID
    }

    public var description: String { "\(platform.rawValue):\(localAccountID)" }
}

public struct SGConversationKey: Hashable, Codable, Sendable, CustomStringConvertible {
    public let account: SGAccountKey
    public let remoteConversationID: String

    public init(account: SGAccountKey, remoteConversationID: String) {
        self.account = account
        self.remoteConversationID = remoteConversationID
    }

    public var description: String { "\(account)/\(remoteConversationID)" }
}

public struct SGMessageKey: Hashable, Codable, Sendable {
    public let conversation: SGConversationKey
    public let remoteMessageID: String

    public init(conversation: SGConversationKey, remoteMessageID: String) {
        self.conversation = conversation
        self.remoteMessageID = remoteMessageID
    }
}

public enum SGAccountState: String, Codable, Sendable {
    case active
    case paused
    case needsLogin
    case proxyFailed
    case restricted
    case loggedOut
}

public struct SGBusinessAccount: Codable, Sendable, Equatable {
    public let key: SGAccountKey
    public var displayName: String
    public var state: SGAccountState
    public var proxyID: String?
    /// Người dùng chọn rõ không dùng proxy (chạy IP thật). Mặc định false:
    /// chưa chọn thì vẫn bắt buộc proxy, không tự suy diễn.
    public var allowsNoProxy: Bool
    public var dailySendLimit: Int

    public init(key: SGAccountKey, displayName: String, state: SGAccountState = .active, proxyID: String? = nil, allowsNoProxy: Bool = false, dailySendLimit: Int = 100) {
        self.key = key
        self.displayName = displayName
        self.state = state
        self.proxyID = proxyID
        self.allowsNoProxy = allowsNoProxy && proxyID == nil
        self.dailySendLimit = max(0, dailySendLimit)
    }

    private enum CodingKeys: String, CodingKey { case key, displayName, state, proxyID, allowsNoProxy, dailySendLimit }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(SGAccountKey.self, forKey: .key)
        displayName = try c.decode(String.self, forKey: .displayName)
        state = try c.decode(SGAccountState.self, forKey: .state)
        proxyID = try c.decodeIfPresent(String.self, forKey: .proxyID)
        allowsNoProxy = (try c.decodeIfPresent(Bool.self, forKey: .allowsNoProxy) ?? false) && proxyID == nil
        dailySendLimit = max(0, try c.decodeIfPresent(Int.self, forKey: .dailySendLimit) ?? 100)
    }

    /// Proxy lỗi hoặc bị hạn chế thì không được gửi, không fallback IP thật.
    public var canSend: Bool { state == .active }
}

public enum SGConversationKind: String, Codable, Sendable {
    case direct
    case group
    case channel
    case pageInbox
}

/// Tóm tắt hội thoại cho hộp thư chung. Không sao chép toàn bộ lịch sử chat.
public struct SGConversationSummary: Codable, Sendable, Equatable {
    public let key: SGConversationKey
    public var kind: SGConversationKind
    public var title: String
    public var avatarCacheKey: String?
    public var lastMessagePreview: String
    public var lastMessageAt: Date
    public var unreadCount: Int
    public var isPinned: Bool
    public var isMuted: Bool
    public var customerID: UUID?
    public var tags: [String]
    public var needsReply: Bool

    public init(
        key: SGConversationKey,
        kind: SGConversationKind = .direct,
        title: String,
        avatarCacheKey: String? = nil,
        lastMessagePreview: String = "",
        lastMessageAt: Date,
        unreadCount: Int = 0,
        isPinned: Bool = false,
        isMuted: Bool = false,
        customerID: UUID? = nil,
        tags: [String] = [],
        needsReply: Bool = false
    ) {
        self.key = key
        self.kind = kind
        self.title = title
        self.avatarCacheKey = avatarCacheKey
        self.lastMessagePreview = lastMessagePreview
        self.lastMessageAt = lastMessageAt
        self.unreadCount = max(0, unreadCount)
        self.isPinned = isPinned
        self.isMuted = isMuted
        self.customerID = customerID
        self.tags = tags
        self.needsReply = needsReply
    }
}

public enum SGCrmStage: String, Codable, CaseIterable, Sendable {
    case new
    case potential
    case consulting
    case closing
    case purchased
    case vip
    case dormant
}

public struct SGCustomerIdentity: Hashable, Codable, Sendable {
    public let platform: SGPlatform
    public let remoteUserID: String
    public let account: SGAccountKey

    public init(platform: SGPlatform, remoteUserID: String, account: SGAccountKey) {
        // Nền tảng suy từ nick gửi (tránh identity lệch platform/account
        // không bao giờ khớp khi lập campaign/xoá nick) và ID bỏ khoảng
        // trắng thừa để địa chỉ người nhận không bị lệch.
        self.platform = account.platform
        self.remoteUserID = remoteUserID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.account = account
    }

    private enum CodingKeys: String, CodingKey { case platform, remoteUserID, account }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        account = try c.decode(SGAccountKey.self, forKey: .account)
        platform = account.platform
        remoteUserID = try c.decode(String.self, forKey: .remoteUserID)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct SGCustomer: Codable, Sendable, Equatable {
    public let id: UUID
    public var displayName: String
    public var phone: String?
    public var stage: SGCrmStage
    public var score: Int
    public var tags: [String]
    public var identities: [SGCustomerIdentity]
    public var optedOut: Bool
    public var nextFollowUpAt: Date?

    public init(
        id: UUID = UUID(),
        displayName: String,
        phone: String? = nil,
        stage: SGCrmStage = .new,
        score: Int = 0,
        tags: [String] = [],
        identities: [SGCustomerIdentity] = [],
        optedOut: Bool = false,
        nextFollowUpAt: Date? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.phone = phone
        self.stage = stage
        self.score = min(100, max(0, score))
        self.tags = tags
        self.identities = Self.deduped(identities)
        self.optedOut = optedOut
        self.nextFollowUpAt = nextFollowUpAt
    }

    static func deduped(_ identities: [SGCustomerIdentity]) -> [SGCustomerIdentity] {
        var seen = Set<SGCustomerIdentity>()
        return identities.filter { seen.insert($0).inserted }
    }

    private enum CodingKeys: String, CodingKey {
        case id, displayName, phone, stage, score, tags, identities, optedOut, nextFollowUpAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        displayName = try c.decode(String.self, forKey: .displayName)
        phone = try c.decodeIfPresent(String.self, forKey: .phone)
        stage = try c.decode(SGCrmStage.self, forKey: .stage)
        // Decode không qua init thường (vd backup): kẹp điểm và dedupe.
        score = min(100, max(0, try c.decodeIfPresent(Int.self, forKey: .score) ?? 0))
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        identities = Self.deduped(
            try c.decodeIfPresent([SGCustomerIdentity].self, forKey: .identities) ?? [])
        optedOut = try c.decodeIfPresent(Bool.self, forKey: .optedOut) ?? false
        nextFollowUpAt = try c.decodeIfPresent(Date.self, forKey: .nextFollowUpAt)
    }
}
