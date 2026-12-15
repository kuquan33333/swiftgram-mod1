import Foundation
import SGBusinessCore

/// Ảnh chụp tối thiểu của một dòng chat Telegram, do tầng TelegramUI/Postbox
/// trích xuất rồi đưa sang. Module này cố ý không import TelegramCore/ChatListUI:
/// điểm nối thật chỉ cần map peer/message/unread/pin/mute sang struct trung lập này,
/// nên logic hộp thư test được trên Linux và không khoá cứng vào API nội bộ upstream.
public struct SGTelegramConversationSnapshot: Equatable, Sendable {
    /// ID tài khoản Telegram cục bộ, ví dụ account record id đã string hoá.
    public var accountID: String
    /// Peer id gốc. Giữ nguyên dấu/không gian id khi string hoá để mở lại đúng chat.
    public var peerID: Int64
    public var kind: SGConversationKind
    public var title: String
    public var avatarCacheKey: String?
    public var lastMessagePreview: String
    public var lastMessageAt: Date
    public var unreadCount: Int
    public var isPinned: Bool
    public var isMuted: Bool
    /// Nil nghĩa là adapter tự suy ra: còn chưa đọc và không phải channel thì cần xử lý.
    public var needsReply: Bool?
    public var customerID: UUID?
    public var tags: [String]

    public init(
        accountID: String,
        peerID: Int64,
        kind: SGConversationKind = .direct,
        title: String,
        avatarCacheKey: String? = nil,
        lastMessagePreview: String = "",
        lastMessageAt: Date,
        unreadCount: Int = 0,
        isPinned: Bool = false,
        isMuted: Bool = false,
        needsReply: Bool? = nil,
        customerID: UUID? = nil,
        tags: [String] = []
    ) {
        self.accountID = accountID
        self.peerID = peerID
        self.kind = kind
        self.title = title
        self.avatarCacheKey = avatarCacheKey
        self.lastMessagePreview = lastMessagePreview
        self.lastMessageAt = lastMessageAt
        self.unreadCount = unreadCount
        self.isPinned = isPinned
        self.isMuted = isMuted
        self.needsReply = needsReply
        self.customerID = customerID
        self.tags = tags
    }
}

/// Adapter Telegram -> tóm tắt hộp thư chung.
///
/// Quy tắc an toàn:
/// - Không chèn hội thoại Zalo/Facebook vào Postbox/chat DB của Telegram.
/// - Không sao chép lịch sử tin nhắn; chỉ giữ preview ngắn cho dòng hộp thư.
/// - Snapshot lỗi định danh bị bỏ qua thay vì tạo khoá rỗng gây mở nhầm chat.
public enum SGTelegramInboxAdapter {
    public static let previewLimit = 160

    public static func accountKey(accountID: String) -> SGAccountKey? {
        let clean = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        return SGAccountKey(platform: .telegram, localAccountID: clean)
    }

    public static func conversationKey(accountID: String, peerID: Int64) -> SGConversationKey? {
        guard peerID != 0, let account = accountKey(accountID: accountID) else { return nil }
        return SGConversationKey(account: account, remoteConversationID: String(peerID))
    }

    public static func summary(from snapshot: SGTelegramConversationSnapshot) -> SGConversationSummary? {
        guard let key = conversationKey(accountID: snapshot.accountID, peerID: snapshot.peerID) else {
            return nil
        }
        let cleanTitle = snapshot.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPreview = snapshot.lastMessagePreview
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let unread = max(0, snapshot.unreadCount)
        return SGConversationSummary(
            key: key,
            kind: snapshot.kind,
            title: cleanTitle.isEmpty ? String(snapshot.peerID) : cleanTitle,
            avatarCacheKey: snapshot.avatarCacheKey,
            lastMessagePreview: String(cleanPreview.prefix(previewLimit)),
            lastMessageAt: snapshot.lastMessageAt,
            unreadCount: unread,
            isPinned: snapshot.isPinned,
            isMuted: snapshot.isMuted,
            customerID: snapshot.customerID,
            tags: snapshot.tags,
            needsReply: snapshot.needsReply ?? (unread > 0 && snapshot.kind != .channel)
        )
    }

    public static func summaries(from snapshots: [SGTelegramConversationSnapshot]) -> [SGConversationSummary] {
        snapshots.compactMap(summary(from:))
    }

    /// Thay đổi tăng dần từ một lô snapshot và danh sách peer bị xoá/lưu trữ khỏi root.
    public static func changes(
        from snapshots: [SGTelegramConversationSnapshot],
        removingPeerIDs: [(accountID: String, peerID: Int64)] = []
    ) -> [SGInboxChange] {
        var result = summaries(from: snapshots).map(SGInboxChange.upsert)
        for removal in removingPeerIDs {
            if let key = conversationKey(accountID: removal.accountID, peerID: removal.peerID) {
                result.append(.remove(key))
            }
        }
        return result
    }

    /// Diff hai ảnh chụp toàn phần của cùng một tài khoản. Chỉ phát thay đổi thật,
    /// tránh reload hộp thư mỗi lần Postbox bắn sự kiện không liên quan.
    public static func diffChanges(
        previous: [SGTelegramConversationSnapshot],
        current: [SGTelegramConversationSnapshot]
    ) -> [SGInboxChange] {
        let previousByKey = Dictionary(
            summaries(from: previous).map { ($0.key, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let currentSummaries = summaries(from: current)
        let currentKeys = Set(currentSummaries.map(\.key))

        var result: [SGInboxChange] = []
        for summary in currentSummaries where previousByKey[summary.key] != summary {
            result.append(.upsert(summary))
        }
        for key in previousByKey.keys where !currentKeys.contains(key) {
            result.append(.remove(key))
        }
        return result.sorted { $0.key.description < $1.key.description }
    }
}
