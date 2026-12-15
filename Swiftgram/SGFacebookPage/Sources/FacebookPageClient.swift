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
    /// Bình luận này đã private reply rồi: Meta chỉ cho một lần.
    case alreadyReplied
    /// Token hết hạn: Page cần kết nối lại, mọi gửi tự động đã dừng.
    case needsLogin
    case failed(reason: String)
    case unknown(reason: String)
}

/// Client logic cho một Page: chuẩn hoá webhook, theo dõi cửa sổ 24h theo khách,
/// gửi tin/private reply qua transport, chống trùng sự kiện.
public final class SGFacebookPageClient: @unchecked Sendable {
    public let page: SGFacebookPage
    private var windows: [String: SGFBMessageWindow] = [:]
    private var dedupe = SGDedupeRegistry()
    /// Bình luận đã private reply (kể cả kết quả không rõ) để không gửi lần hai.
    private var privateRepliedCommentIDs: Set<String> = []
    private var privateReplyInFlight: Set<String> = []
    /// Token hết hạn: dừng mọi gửi cho tới khi kết nối lại Page.
    /// Đọc từ khoá bền vững riêng nếu có (instance khác cùng DB đánh dấu
    /// hết hạn thì thấy ngay), không chỉ ảnh chụp lúc khởi tạo.
    public var needsLogin: Bool { isNeedsLogin }
    private var needsLoginLocal = false
    private let lock = NSLock()
    /// Nơi persist cửa sổ 24h/dedupe/private-replied/needsLogin.
    /// Tầng app truyền bản SQLite; nil thì chỉ giữ trong RAM như trước.
    private let safetyStore: (any SGSafetyStateStore)?

    private struct SafetySnapshot: Codable {
        var windows: [String: Date] = [:]
        var dedupeKeys: [String] = []
        var privateRepliedCommentIDs: [String] = []
        var needsLogin: Bool = false
    }

    private var safetyKey: String { "facebookPage.\(page.id).safety.v1" }

    public init(page: SGFacebookPage, safetyStore: (any SGSafetyStateStore)? = nil) {
        self.page = page
        self.safetyStore = safetyStore
        restoreSafetyState()
    }

    private func restoreSafetyState() {
        if let snapshot = safetyStore?.safetyValue(SafetySnapshot.self, forKey: safetyKey) {
            // Cửa sổ đã đóng quá 24 giờ không cần giữ nữa.
            let cutoff = Date().addingTimeInterval(-SGFBMessageWindow.windowLength)
            windows = snapshot.windows
                .filter { $0.value > cutoff }
                .mapValues { SGFBMessageWindow(lastUserMessageAt: $0) }
            dedupe.restore(SGDedupeSnapshot(keys: snapshot.dedupeKeys))
            privateRepliedCommentIDs = Set(snapshot.privateRepliedCommentIDs)
            needsLoginLocal = snapshot.needsLogin
        }
        // Khoá needsLogin riêng thắng snapshot khi đã từng ghi.
        if let stored = safetyStore?.safetyFacebookNeedsLogin(pageID: page.id) {
            needsLoginLocal = stored
        }
    }

    /// Chụp trạng thái dưới lock, ghi ra ngoài lock để không giữ lock
    /// trong lúc chờ SQLite.
    private func persistSafetyState() {
        guard let safetyStore else { return }
        lock.lock()
        let snapshot = SafetySnapshot(
            windows: windows.compactMapValues { $0.lastUserMessageAt },
            dedupeKeys: dedupe.snapshot().keys,
            privateRepliedCommentIDs: Array(privateRepliedCommentIDs),
            needsLogin: needsLoginLocal
        )
        lock.unlock()
        safetyStore.setSafetyValue(snapshot, forKey: safetyKey)
    }

    public func hasPrivateReplied(commentID: String) -> Bool {
        lock.lock()
        let local = privateRepliedCommentIDs.contains(commentID)
        lock.unlock()
        if local { return true }
        // Khoá claim bền vững của instance khác/restart cũng tính là đã khoá.
        return safetyStore?.hasSafetyPrivateReplyClaim(
            pageID: page.id, commentID: commentID) ?? false
    }

    /// Gọi sau khi OAuth/kết nối lại Page thành công để mở gửi trở lại.
    public func markReconnected() {
        lock.lock()
        needsLoginLocal = false
        lock.unlock()
        safetyStore?.setSafetyFacebookNeedsLogin(pageID: page.id, false)
        persistSafetyState()
    }

    private var isNeedsLogin: Bool {
        if let stored = safetyStore?.safetyFacebookNeedsLogin(pageID: page.id) {
            return stored
        }
        lock.lock(); defer { lock.unlock() }
        return needsLoginLocal
    }

    private func claimPrivateReply(commentID: String) -> Bool {
        if isNeedsLogin { return false }
        lock.lock()
        if privateRepliedCommentIDs.contains(commentID) || privateReplyInFlight.contains(commentID) {
            lock.unlock()
            return false
        }
        privateReplyInFlight.insert(commentID)
        // Khoá comment ngay từ lúc chiếm quyền và persist trước khi gửi:
        // app chết giữa chừng thì kết quả coi như không rõ, không gửi lần hai.
        // Chỉ khi transport báo rejected chắc chắn chưa gửi mới mở khoá lại.
        privateRepliedCommentIDs.insert(commentID)
        lock.unlock()
        // Claim nguyên tử theo khoá riêng trong DB: client instance khác
        // (snapshot cũ) cùng bấm cũng chỉ một bên gửi được.
        if let safetyStore,
           !safetyStore.claimSafetyPrivateReply(pageID: page.id, commentID: commentID) {
            lock.lock()
            privateReplyInFlight.remove(commentID)
            lock.unlock()
            persistSafetyState()
            return false
        }
        persistSafetyState()
        return true
    }

    private func finishPrivateReply(commentID: String, markReplied: Bool) {
        lock.lock()
        privateReplyInFlight.remove(commentID)
        if !markReplied { privateRepliedCommentIDs.remove(commentID) }
        lock.unlock()
        if !markReplied {
            safetyStore?.releaseSafetyPrivateReply(pageID: page.id, commentID: commentID)
        }
        persistSafetyState()
    }

    private func markNeedsLogin() {
        lock.lock()
        needsLoginLocal = true
        lock.unlock()
        safetyStore?.setSafetyFacebookNeedsLogin(pageID: page.id, true)
        persistSafetyState()
    }

    public func window(forPSID psid: String) -> SGFBMessageWindow {
        lock.lock()
        let local = windows[psid]?.lastUserMessageAt
        lock.unlock()
        // Mốc cửa sổ theo khoá riêng từng khách: instance khác ghi vào
        // (hoặc restart) vẫn thấy, lấy mốc mới nhất.
        let stored = safetyStore?.safetyFacebookWindowDate(pageID: page.id, psid: psid)
        switch (local, stored) {
        case let (local?, stored?): return SGFBMessageWindow(lastUserMessageAt: max(local, stored))
        case let (local?, nil): return SGFBMessageWindow(lastUserMessageAt: local)
        case let (nil, stored?): return SGFBMessageWindow(lastUserMessageAt: stored)
        case (nil, nil): return SGFBMessageWindow()
        }
    }

    /// Chuẩn hoá sự kiện webhook. Trả về nil nếu sự kiện của Page khác hoặc trùng.
    /// Tin của khách sẽ mở/gia hạn cửa sổ 24h.
    public func normalize(_ raw: SGFBWebhookEvent) -> (event: SGInboundEvent, summary: SGConversationSummary)? {
        guard raw.pageID == page.id else { return nil }
        let isNew: Bool
        if let safetyStore {
            // Claim dedupe nguyên tử có TTL trước; registry RAM chỉ là
            // ảnh chụp phụ để tương thích snapshot cũ.
            isNew = safetyStore.registerSafetyDedupeKey(
                "facebookPage.\(raw.pageID).\(raw.messageID)", now: raw.timestamp)
            if isNew {
                lock.lock()
                _ = dedupe.register("\(raw.pageID)/\(raw.messageID)")
                lock.unlock()
            }
        } else {
            lock.lock()
            isNew = dedupe.register("\(raw.pageID)/\(raw.messageID)")
            lock.unlock()
        }
        if isNew && !raw.isFromPage && (raw.kind == .message || raw.kind == .postback) {
            lock.lock()
            var window = windows[raw.senderPSID] ?? SGFBMessageWindow()
            window.recordUserMessage(at: raw.timestamp)
            windows[raw.senderPSID] = window
            lock.unlock()
            // Mốc cửa sổ khoá riêng từng khách, tự hết hạn sau 24 giờ.
            safetyStore?.recordSafetyFacebookWindow(
                pageID: page.id, psid: raw.senderPSID, at: raw.timestamp)
        }
        guard isNew else { return nil }
        // Cửa sổ 24h + dedupe phải sống qua restart: mất cửa sổ là chặn
        // nhầm khách còn hạn, mất dedupe là trả lời trùng sự kiện cũ.
        persistSafetyState()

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
        if isNeedsLogin { return .needsLogin }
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
            case .tokenExpired: markNeedsLogin(); return .needsLogin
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
        // Chiếm quyền gửi nguyên tử: hai luồng cùng bấm cũng chỉ một lần đi.
        guard claimPrivateReply(commentID: commentID) else {
            return isNeedsLogin ? .needsLogin : .alreadyReplied
        }
        do {
            let messageID = try await transport.sendPrivateReply(pageID: page.id, commentID: commentID, text: text)
            finishPrivateReply(commentID: commentID, markReplied: true)
            return .sent(messageID: messageID)
        } catch let error as SGFBTransportError {
            switch error {
            case .rejected(let reason):
                // Chắc chắn chưa gửi: cho phép thử lại sau khi sửa nguyên nhân.
                finishPrivateReply(commentID: commentID, markReplied: false)
                return .failed(reason: reason)
            case .ambiguous(let reason):
                // Có thể đã gửi: khoá comment này, không private reply lần hai.
                finishPrivateReply(commentID: commentID, markReplied: true)
                return .unknown(reason: reason)
            case .tokenExpired:
                finishPrivateReply(commentID: commentID, markReplied: false)
                markNeedsLogin()
                return .needsLogin
            }
        } catch {
            finishPrivateReply(commentID: commentID, markReplied: true)
            return .unknown(reason: String(describing: error))
        }
    }
}
