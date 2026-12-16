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
        let elapsed = now.timeIntervalSince(last)
        // Mốc ở tương lai (đồng hồ lệch/dữ liệu hỏng) không mở cửa sổ:
        // nếu không, cửa sổ kéo dài quá 24h chính sách Meta.
        return elapsed >= 0 && elapsed < Self.windowLength
    }

    public func remaining(now: Date) -> TimeInterval {
        guard let last = lastUserMessageAt else { return 0 }
        return min(Self.windowLength, max(0, Self.windowLength - now.timeIntervalSince(last)))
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
    /// Thời điểm phía Meta; nil khi payload thiếu timestamp. Thiếu thì
    /// KHÔNG mở cửa sổ 24h (không suy diễn khách vừa nhắn).
    public var timestamp: Date?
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
        timestamp: Date? = nil,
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
    /// Lỗi tạm chắc chắn chưa gửi (rate-limit 429/613...): retry backoff.
    case transient(String)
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
    /// Lỗi tạm: job đã xếp lại trong hàng đợi, sẽ tự gửi sau backoff.
    case retryLater(reason: String)
}

/// Client logic cho một Page: chuẩn hoá webhook, theo dõi cửa sổ 24h theo khách,
/// gửi tin/private reply qua transport, chống trùng sự kiện.
public final class SGFacebookPageClient: @unchecked Sendable {
    public let page: SGFacebookPage
    private var windows: [String: SGFBMessageWindow] = [:]
    private var dedupe = SGDedupeRegistry()
    /// Bình luận đã private reply (kể cả kết quả không rõ) để không gửi lần hai.
    private var privateRepliedCommentIDs: Set<String> = []
    /// Thời điểm tạo bình luận (từ webhook): private reply chỉ hợp lệ
    /// trong 7 ngày kể từ bình luận theo chính sách Meta.
    private var commentCreatedAt: [String: Date] = [:]
    public static let privateReplyWindow: TimeInterval = 7 * 24 * 60 * 60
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
    /// Hàng đợi job bền vững dùng chung (SQLite ở tầng app): mọi lần gửi
    /// đều qua đây để restart không mất tin, idempotency chống gửi trùng,
    /// lỗi tạm retry backoff, kết quả không rõ sang unknown.
    public let jobStore: any SGJobStore
    private let workerID = "facebook-\(UUID().uuidString)"
    private var sendInFlight = false

    private struct SafetySnapshot: Codable {
        var windows: [String: Date] = [:]
        var dedupeKeys: [String] = []
        var privateRepliedCommentIDs: [String] = []
        // Optional để snapshot bản cũ (chưa có trường này) vẫn decode được.
        var commentCreatedAt: [String: Date]?
        var needsLogin: Bool = false
    }

    private var safetyKey: String { "facebookPage.\(page.id).safety.v1" }

    public init(
        page: SGFacebookPage,
        safetyStore: (any SGSafetyStateStore)? = nil,
        jobStore: (any SGJobStore)? = nil
    ) {
        self.page = page
        self.safetyStore = safetyStore
        self.jobStore = jobStore ?? SGInMemoryJobStore()
        // Job running của phiên trước quá hạn lease -> unknown, không gửi lại.
        self.jobStore.recoverExpiredJobLeases(now: Date())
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
            let commentCutoff = Date().addingTimeInterval(-Self.privateReplyWindow)
            commentCreatedAt = (snapshot.commentCreatedAt ?? [:]).filter { $0.value > commentCutoff }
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
            commentCreatedAt: commentCreatedAt,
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
    /// - Dedupe TTL tính từ thời điểm NHẬN (`receivedAt`), không phải
    ///   timestamp sự kiện: tin cũ bị relay gửi lại muộn vẫn bị chặn trùng.
    /// - Timestamp tương lai bị kẹp về receivedAt (không kéo dài cửa sổ
    ///   quá chính sách Meta); timestamp cũ giữ nguyên tuổi thật để
    ///   cửa sổ 24h đóng đúng và private reply quá 7 ngày bị chặn,
    ///   không bị "làm mới" thành tin vừa tới.
    /// - Thiếu timestamp: không mở cửa sổ (không suy diễn khách vừa nhắn).
    public func normalize(
        _ raw: SGFBWebhookEvent, receivedAt: Date = Date()
    ) -> (event: SGInboundEvent, summary: SGConversationSummary)? {
        guard raw.pageID == page.id else { return nil }
        let isNew: Bool
        if let safetyStore {
            isNew = safetyStore.registerSafetyDedupeKey(
                "facebookPage.\(raw.pageID).\(raw.messageID)", now: receivedAt)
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
        let clampedTimestamp = raw.timestamp.map { min($0, receivedAt) }
        if isNew, !raw.isFromPage, raw.kind == .message || raw.kind == .postback,
           let eventAt = clampedTimestamp {
            lock.lock()
            var window = windows[raw.senderPSID] ?? SGFBMessageWindow()
            window.recordUserMessage(at: eventAt)
            windows[raw.senderPSID] = window
            lock.unlock()
            safetyStore?.recordSafetyFacebookWindow(
                pageID: page.id, psid: raw.senderPSID, at: eventAt)
        }
        if isNew, raw.kind == .comment, !raw.isFromPage,
           let commentID = raw.commentID, let eventAt = clampedTimestamp {
            lock.lock()
            if commentCreatedAt[commentID] == nil {
                commentCreatedAt[commentID] = eventAt
            }
            lock.unlock()
        }
        guard isNew else { return nil }
        persistSafetyState()

        let displayAt = clampedTimestamp ?? receivedAt
        let conversationKey = SGConversationKey(account: page.accountKey, remoteConversationID: raw.senderPSID)
        let event = SGInboundEvent(
            message: SGMessageKey(conversation: conversationKey, remoteMessageID: raw.messageID),
            senderID: raw.senderPSID,
            text: raw.text,
            receivedAt: displayAt,
            isFromSelf: raw.isFromPage
        )
        let summary = SGConversationSummary(
            key: conversationKey,
            kind: .pageInbox,
            title: raw.senderName.isEmpty ? raw.senderPSID : raw.senderName,
            lastMessagePreview: String(raw.text.prefix(120)),
            lastMessageAt: displayAt,
            unreadCount: raw.isFromPage ? 0 : 1,
            needsReply: !raw.isFromPage
        )
        return (event, summary)
    }

    // MARK: - Gửi qua hàng đợi job dùng chung

    /// Xếp tin thường vào hàng đợi bền vững. Nil nếu token hết hạn,
    /// ngoài cửa sổ 24h, nội dung/người nhận rỗng, hoặc idempotencyKey
    /// đã từng xếp (chống gửi trùng vĩnh viễn).
    @discardableResult
    public func enqueueSend(
        toPSID psid: String,
        text: String,
        idempotencyKey: String,
        priority: SGJobPriority = .automation,
        metadata: [String: String] = [:],
        now: Date = Date()
    ) -> SGJob? {
        guard !psid.isEmpty,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !isNeedsLogin,
              window(forPSID: psid).canReply(now: now) else { return nil }
        return enqueueJob(
            channel: .facebookMessage, recipientID: psid, text: text,
            idempotencyKey: idempotencyKey, priority: priority, metadata: metadata, now: now)
    }

    /// Xếp private reply vào hàng đợi. Quyền một-lần chỉ chiếm lúc gửi
    /// thật trong processNext, xếp hàng không đốt quyền.
    @discardableResult
    public func enqueuePrivateReply(
        commentID: String,
        text: String,
        idempotencyKey: String,
        priority: SGJobPriority = .automation,
        conversationID: String? = nil,
        metadata: [String: String] = [:],
        commentCreatedAt: Date? = nil,
        now: Date = Date()
    ) -> SGJob? {
        guard !commentID.isEmpty,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !isNeedsLogin else { return nil }
        let createdAt = commentCreatedAt ?? withLock { self.commentCreatedAt[commentID] }
        if let createdAt, now.timeIntervalSince(createdAt) >= Self.privateReplyWindow {
            return nil
        }
        var metadata = metadata
        if let createdAt {
            metadata["commentCreatedAt"] = String(createdAt.timeIntervalSince1970)
        }
        return enqueueJob(
            channel: .facebookPrivateReply, recipientID: commentID, text: text,
            idempotencyKey: idempotencyKey, priority: priority,
            conversationID: conversationID, metadata: metadata, now: now)
    }

    private func enqueueJob(
        channel: SGJobChannel, recipientID: String, text: String,
        idempotencyKey: String, priority: SGJobPriority,
        conversationID: String? = nil, metadata: [String: String] = [:], now: Date
    ) -> SGJob? {
        var job = SGJob(
            idempotencyKey: idempotencyKey,
            account: page.accountKey,
            conversation: SGConversationKey(
                account: page.accountKey, remoteConversationID: conversationID ?? recipientID),
            priority: priority,
            state: .draft,
            createdAt: now,
            payload: SGJobPayload(channel: channel, recipientID: recipientID, text: text, metadata: metadata)
        )
        guard job.transition(to: .validated), job.transition(to: .queued) else { return nil }
        guard jobStore.enqueueJob(job) else { return nil }
        return job
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    /// Gửi job Facebook tới hạn tiếp theo. Kiểm tra lại cửa sổ 24h /
    /// needsLogin / private-reply-once tại thời điểm gửi, không tin
    /// trạng thái lúc xếp hàng. Lỗi tạm (429/613) retry backoff qua
    /// sgApplyTransientFailure, hết lượt thì deadLetter; ambiguous sang
    /// unknown không tự gửi lại.
    @discardableResult
    public func processNext(
        transport: any SGFacebookPageTransport,
        now: Date = Date()
    ) async -> SGJob? {
        if isNeedsLogin { return nil }
        let acquired: Bool = withLock {
            if sendInFlight { return false }
            sendInFlight = true
            return true
        }
        guard acquired else { return nil }
        defer { withLock { sendInFlight = false } }
        // Chỉ claim khi có job tới hạn để không đốt attempts/lease.
        let hasReady = jobStore.jobs(account: page.accountKey, state: .queued)
            .contains {
                $0.notBefore <= now
                    && ($0.payload?.channel == .facebookMessage
                        || $0.payload?.channel == .facebookPrivateReply)
            }
        guard hasReady,
              var job = jobStore.claimNextJob(
                account: page.accountKey,
                channels: [.facebookMessage, .facebookPrivateReply],
                owner: workerID, now: now)
        else { return nil }

        func finish(_ mutate: (inout SGJob) -> Void) -> SGJob {
            mutate(&job)
            job.updatedAt = now
            jobStore.updateJob(job)
            return job
        }

        guard let payload = job.payload, let text = payload.text, !text.isEmpty,
              payload.channel == .facebookMessage || payload.channel == .facebookPrivateReply
        else {
            return finish {
                _ = $0.transition(to: .unknown)
                $0.lastError = "missing-or-foreign-payload"
            }
        }

        if payload.channel == .facebookMessage,
           !window(forPSID: payload.recipientID).canReply(now: now) {
            return finish {
                _ = $0.transition(to: .failed)
                $0.lastError = "outside-window"
            }
        }
        if payload.channel == .facebookPrivateReply {
            let createdAt = payload.metadata["commentCreatedAt"]
                .flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
                ?? withLock { commentCreatedAt[payload.recipientID] }
            if let createdAt, now.timeIntervalSince(createdAt) >= Self.privateReplyWindow {
                return finish {
                    _ = $0.transition(to: .failed)
                    $0.lastError = "private-reply-expired"
                }
            }
        }
        if payload.channel == .facebookPrivateReply,
           !claimPrivateReply(commentID: payload.recipientID) {
            return finish {
                _ = $0.transition(to: .failed)
                $0.lastError = isNeedsLogin ? "needs-login" : "already-replied"
            }
        }

        do {
            let messageID: String
            switch payload.channel {
            case .facebookPrivateReply:
                messageID = try await transport.sendPrivateReply(
                    pageID: page.id, commentID: payload.recipientID, text: text)
                finishPrivateReply(commentID: payload.recipientID, markReplied: true)
            default:
                messageID = try await transport.sendMessage(
                    pageID: page.id, recipientPSID: payload.recipientID, text: text)
            }
            return finish {
                _ = $0.transition(to: .succeeded)
                $0.lastError = nil
                $0.payload?.metadata["sentMessageID"] = messageID
            }
        } catch let error as SGFBTransportError {
            switch error {
            case .transient(let reason):
                // Chắc chắn chưa gửi: mở khoá private reply, retry backoff.
                if payload.channel == .facebookPrivateReply {
                    finishPrivateReply(commentID: payload.recipientID, markReplied: false)
                }
                return finish { sgApplyTransientFailure(&$0, error: reason, now: now) }
            case .rejected(let reason):
                if payload.channel == .facebookPrivateReply {
                    finishPrivateReply(commentID: payload.recipientID, markReplied: false)
                }
                return finish {
                    _ = $0.transition(to: .failed)
                    $0.lastError = reason
                }
            case .ambiguous(let reason):
                if payload.channel == .facebookPrivateReply {
                    finishPrivateReply(commentID: payload.recipientID, markReplied: true)
                }
                return finish {
                    _ = $0.transition(to: .unknown)
                    $0.lastError = reason
                }
            case .tokenExpired:
                if payload.channel == .facebookPrivateReply {
                    finishPrivateReply(commentID: payload.recipientID, markReplied: false)
                }
                markNeedsLogin()
                return finish {
                    _ = $0.transition(to: .failed)
                    $0.lastError = "needs-login"
                }
            }
        } catch {
            if payload.channel == .facebookPrivateReply {
                finishPrivateReply(commentID: payload.recipientID, markReplied: true)
            }
            return finish {
                _ = $0.transition(to: .unknown)
                $0.lastError = String(describing: error)
            }
        }
    }

    /// Chạy hàng đợi tới khi job của mình có kết quả hoặc phải chờ
    /// backoff; job cũ xếp trước được gửi trước đúng thứ tự hàng đợi.
    private func drainUntilSettled(
        jobID: UUID, transport: any SGFacebookPageTransport, now: Date
    ) async -> SGJob? {
        for _ in 0..<100 {
            guard let current = jobStore.job(id: jobID) else { return nil }
            if current.state != .queued || current.notBefore > now {
                return current
            }
            if await processNext(transport: transport, now: now) == nil {
                return jobStore.job(id: jobID)
            }
        }
        return jobStore.job(id: jobID)
    }

    private func outcome(for job: SGJob?) -> SGFBSendOutcome {
        guard let job else { return .unknown(reason: "job-missing") }
        switch job.state {
        case .succeeded:
            return .sent(messageID: job.payload?.metadata["sentMessageID"] ?? "")
        case .unknown:
            return .unknown(reason: job.lastError ?? "unknown")
        case .queued:
            return .retryLater(reason: job.lastError ?? "queued")
        case .deadLetter:
            return .failed(reason: job.lastError ?? "dead-letter")
        case .failed:
            switch job.lastError {
            case "outside-window": return .outsideWindow
            case "already-replied": return .alreadyReplied
            case "needs-login": return .needsLogin
            default: return .failed(reason: job.lastError ?? "failed")
            }
        default:
            return .unknown(reason: job.lastError ?? job.state.rawValue)
        }
    }

    /// Gửi tin thường qua hàng đợi job: chỉ khi còn trong cửa sổ 24h.
    public func sendMessage(
        toPSID psid: String,
        text: String,
        transport: any SGFacebookPageTransport,
        now: Date = Date()
    ) async -> SGFBSendOutcome {
        if isNeedsLogin { return .needsLogin }
        guard window(forPSID: psid).canReply(now: now) else {
            return .outsideWindow
        }
        guard let job = enqueueSend(
            toPSID: psid, text: text,
            idempotencyKey: "fb-send-\(UUID().uuidString)", now: now)
        else { return .failed(reason: "enqueue-rejected") }
        return outcome(for: await drainUntilSettled(jobID: job.id, transport: transport, now: now))
    }

    /// Private reply qua hàng đợi job: đường hợp lệ khi khách chưa mở
    /// cửa sổ chat, đúng một lần cho mỗi bình luận.
    public func sendPrivateReply(
        commentID: String,
        text: String,
        transport: any SGFacebookPageTransport,
        now: Date = Date()
    ) async -> SGFBSendOutcome {
        if isNeedsLogin { return .needsLogin }
        if hasPrivateReplied(commentID: commentID) { return .alreadyReplied }
        guard let job = enqueuePrivateReply(
            commentID: commentID, text: text,
            idempotencyKey: "fb-private-\(UUID().uuidString)", now: now)
        else { return .failed(reason: "enqueue-rejected") }
        return outcome(for: await drainUntilSettled(jobID: job.id, transport: transport, now: now))
    }
}
