import Foundation
import SGBusinessCore

/// Mô hình một Facebook Page kết nối qua Messenger Platform chính thức.
/// Token Page KHÔNG lưu ở đây: chỉ giữ `tokenRef` trỏ vào Keychain.
public struct SGFacebookPage: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var name: String
    /// Tài khoản nội bộ gắn với Page này (platform = .facebookPage).
    public var accountKey: SGAccountKey
    public var tokenRef: String?

    public init(id: String, name: String, accountKey: SGAccountKey, tokenRef: String? = nil) {
        precondition(accountKey.platform == .facebookPage, "SGFacebookPage cần accountKey facebookPage")
        self.id = id
        self.name = name
        self.accountKey = accountKey
        self.tokenRef = tokenRef
    }
}

/// Cửa sổ nhắn tin 24 giờ của Meta: chỉ trả lời tự do trong 24h kể từ tin
/// cuối của khách. Ngoài cửa sổ phải dùng private reply / mẫu được duyệt,
/// module này chặn gửi thường để không vi phạm chính sách.
public struct SGFBMessageWindow: Codable, Sendable, Equatable {
    public var lastUserMessageAt: Date?
    public static let windowLength: TimeInterval = 24 * 60 * 60

    public init(lastUserMessageAt: Date? = nil) {
        self.lastUserMessageAt = lastUserMessageAt
    }

    public func canReply(now: Date) -> Bool {
        guard let last = lastUserMessageAt else { return false }
        return now.timeIntervalSince(last) < Self.windowLength
    }

    public func remaining(now: Date) -> TimeInterval {
        guard let last = lastUserMessageAt else { return 0 }
        return max(0, Self.windowLength - now.timeIntervalSince(last))
    }

    public mutating func recordUserMessage(at date: Date) {
        if let last = lastUserMessageAt, last >= date { return }
        lastUserMessageAt = date
    }
}

public enum SGFBWebhookKind: String, Codable, Sendable {
    case message
    case postback
    /// Bình luận trên bài viết: trả lời bằng private reply.
    case comment
}

/// Sự kiện webhook đã bóc tối thiểu ở tầng relay/app trước khi đưa vào module.
/// Relay nhận webhook Meta thật, xác thực chữ ký, rồi chuyển sự kiện này về app.
public struct SGFBWebhookEvent: Sendable, Equatable {
    public var pageID: String
    /// PSID của khách trong phạm vi Page.
    public var senderPSID: String
    public var senderName: String
    public var messageID: String
    public var text: String
    public var timestamp: Date
    public var kind: SGFBWebhookKind
    /// Mã bình luận khi kind = .comment, dùng cho private reply.
    public var commentID: String?
    public var isFromPage: Bool

    public init(
        pageID: String,
        senderPSID: String,
        senderName: String = "",
        messageID: String,
        text: String,
        timestamp: Date,
        kind: SGFBWebhookKind = .message,
        commentID: String? = nil,
        isFromPage: Bool = false
    ) {
        self.pageID = pageID
        self.senderPSID = senderPSID
        self.senderName = senderName
        self.messageID = messageID
        self.text = text
        self.timestamp = timestamp
        self.kind = kind
        self.commentID = commentID
        self.isFromPage = isFromPage
    }
}

public enum SGFBTransportError: Error, Equatable, Sendable {
    case rejected(String)
    case ambiguous(String)
    case tokenExpired
}

/// Transport gửi tin chính thức (Graph API qua relay/app). Module không tự gọi
/// mạng và không chứa token thật.
public protocol SGFacebookPageTransport: Sendable {
    func sendMessage(pageID: String, recipientPSID: String, text: String) async throws -> String
    func sendPrivateReply(pageID: String, commentID: String, text: String) async throws -> String
}

public enum SGFBSendOutcome: Equatable, Sendable {
    case sent(messageID: String)
    /// Ngoài cửa sổ 24h: không gửi thường, cần private reply/mẫu được duyệt.
    case outsideWindow
    case failed(reason: String)
    case unknown(reason: String)
}

/// Client logic cho một Page: chuẩn hoá webhook, theo dõi cửa sổ 24h theo khách,
/// gửi tin/private reply qua transport, chống trùng sự kiện.
public final class SGFacebookPageClient: @unchecked Sendable {
    public let page: SGFacebookPage
    private var windows: [String: SGFBMessageWindow] = [:]
    private var dedupe = SGDedupeRegistry()
    private let lock = NSLock()

    public init(page: SGFacebookPage) {
        self.page = page
    }

    public func window(forPSID psid: String) -> SGFBMessageWindow {
        lock.lock(); defer { lock.unlock() }
        return windows[psid] ?? SGFBMessageWindow()
    }

    /// Chuẩn hoá sự kiện webhook. Trả về nil nếu sự kiện của Page khác hoặc trùng.
    /// Tin của khách sẽ mở/gia hạn cửa sổ 24h.
    public func normalize(_ raw: SGFBWebhookEvent) -> (event: SGInboundEvent, summary: SGConversationSummary)? {
        guard raw.pageID == page.id else { return nil }
        lock.lock()
        let isNew = dedupe.register("\(raw.pageID)/\(raw.messageID)")
        if isNew && !raw.isFromPage && (raw.kind == .message || raw.kind == .postback) {
            var window = windows[raw.senderPSID] ?? SGFBMessageWindow()
            window.recordUserMessage(at: raw.timestamp)
            windows[raw.senderPSID] = window
        }
        lock.unlock()
        guard isNew else { return nil }

        let conversationKey = SGConversationKey(account: page.accountKey, remoteConversationID: raw.senderPSID)
        let event = SGInboundEvent(
            message: SGMessageKey(conversation: conversationKey, remoteMessageID: raw.messageID),
            senderID: raw.senderPSID,
            text: raw.text,
            receivedAt: raw.timestamp,
            isFromSelf: raw.isFromPage
        )
        let summary = SGConversationSummary(
            key: conversationKey,
            kind: .pageInbox,
            title: raw.senderName.isEmpty ? raw.senderPSID : raw.senderName,
            lastMessagePreview: String(raw.text.prefix(120)),
            lastMessageAt: raw.timestamp,
            unreadCount: raw.isFromPage ? 0 : 1,
            needsReply: !raw.isFromPage
        )
        return (event, summary)
    }

    /// Gửi tin thường: chỉ khi còn trong cửa sổ 24h.
    public func sendMessage(
        toPSID psid: String,
        text: String,
        transport: SGFacebookPageTransport,
        now: Date = Date()
    ) async -> SGFBSendOutcome {
        guard window(forPSID: psid).canReply(now: now) else {
            return .outsideWindow
        }
        do {
            let messageID = try await transport.sendMessage(pageID: page.id, recipientPSID: psid, text: text)
            return .sent(messageID: messageID)
        } catch let error as SGFBTransportError {
            switch error {
            case .rejected(let reason): return .failed(reason: reason)
            case .ambiguous(let reason): return .unknown(reason: reason)
            case .tokenExpired: return .failed(reason: "token-expired")
            }
        } catch {
            return .unknown(reason: String(describing: error))
        }
    }

    /// Private reply cho bình luận: đường hợp lệ khi khách chưa mở cửa sổ chat.
    public func sendPrivateReply(
        commentID: String,
        text: String,
        transport: SGFacebookPageTransport
    ) async -> SGFBSendOutcome {
        do {
            let messageID = try await transport.sendPrivateReply(pageID: page.id, commentID: commentID, text: text)
            return .sent(messageID: messageID)
        } catch let error as SGFBTransportError {
            switch error {
            case .rejected(let reason): return .failed(reason: reason)
            case .ambiguous(let reason): return .unknown(reason: reason)
            case .tokenExpired: return .failed(reason: "token-expired")
            }
        } catch {
            return .unknown(reason: String(describing: error))
        }
    }
}
