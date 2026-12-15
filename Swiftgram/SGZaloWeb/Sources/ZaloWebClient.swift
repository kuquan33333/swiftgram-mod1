import Foundation
import SGBusinessCore

/// Máy trạng thái đăng nhập Zalo Web bằng QR.
///
/// LƯU Ý ĐIỂM CHƯA NỐI THẬT: module này KHÔNG chứa endpoint/giao thức Zalo thật.
/// Giao thức thật (lấy mã QR, poll xác nhận, cookie phiên, WebSocket nghe tin,
/// gửi tin/media) phải được nối qua `SGZaloTransport` sau khi kiểm chứng giao
/// thức Zalo Web trên thiết bị thật. Không bịa endpoint ở đây.
public enum SGZaloQRState: Equatable, Sendable {
    case idle
    /// Đang chờ quét; `qrPayload` là nội dung để vẽ mã QR, `expiresAt` là hạn mã.
    case waitingScan(qrPayload: String, expiresAt: Date)
    /// Đã quét trên app Zalo gốc, chờ xác nhận đăng nhập.
    case scanned
    /// Đã xác nhận; phiên Web sẵn sàng. Cookie phiên lưu Keychain ở tầng app.
    case authorized(remoteAccountID: String)
    case expired
    case failed(reason: String)

    public var isAuthorized: Bool {
        if case .authorized = self { return true }
        return false
    }
}

public enum SGZaloQREvent: Equatable, Sendable {
    case qrIssued(payload: String, expiresAt: Date)
    case scanned
    case authorized(remoteAccountID: String)
    case expired
    case failed(reason: String)
    case reset
}

/// Tin thô từ transport, trước khi chuẩn hoá. Trường giữ tối thiểu, trung lập
/// với giao thức thật để không khoá cứng vào payload chưa kiểm chứng.
public struct SGZaloRawMessage: Sendable, Equatable {
    public var messageID: String
    public var conversationID: String
    public var senderID: String
    public var senderName: String
    public var text: String
    public var timestamp: Date
    public var isGroup: Bool
    public var isFromSelf: Bool
    public var unreadCount: Int

    public init(
        messageID: String,
        conversationID: String,
        senderID: String,
        senderName: String,
        text: String,
        timestamp: Date,
        isGroup: Bool = false,
        isFromSelf: Bool = false,
        unreadCount: Int = 0
    ) {
        self.messageID = messageID
        self.conversationID = conversationID
        self.senderID = senderID
        self.senderName = senderName
        self.text = text
        self.timestamp = timestamp
        self.isGroup = isGroup
        self.isFromSelf = isFromSelf
        self.unreadCount = unreadCount
    }
}

public enum SGZaloTransportError: Error, Equatable, Sendable {
    /// Lỗi rõ ràng, chắc chắn chưa gửi.
    case rejected(String)
    /// Không rõ đã gửi hay chưa (mất mạng giữa chừng). Tác vụ phải sang `unknown`,
    /// không tự gửi lại.
    case ambiguous(String)
    case sessionExpired
    case notConnected
}

/// Transport trừu tượng HTTP/WebSocket. Bản thật nối giao thức Zalo Web tại đây,
/// gắn proxy riêng của nick (URLSession/transport riêng, fail-closed qua SGProxyManager).
public protocol SGZaloTransport: Sendable {
    func requestQR() async throws -> (payload: String, expiresAt: Date)
    func pollQR() async throws -> SGZaloQREvent
    /// Trả về mã tin phía Zalo nếu gửi thành công.
    func sendText(conversationID: String, text: String) async throws -> String
}

/// Client logic cho một nick Zalo: trạng thái QR, chuẩn hoá tin đến,
/// hàng đợi gửi + giới hạn theo nick. Không chứa giao thức mạng thật.
public final class SGZaloWebClient: @unchecked Sendable {
    public let accountKey: SGAccountKey
    public private(set) var qrState: SGZaloQRState = .idle
    public private(set) var queue = SGJobQueue()
    public private(set) var rateLimiter: SGRateLimiter
    private var dedupe = SGDedupeRegistry()
    private var pendingTexts: [UUID: (conversationID: String, text: String)] = [:]
    private let lock = NSLock()

    public init(accountKey: SGAccountKey, rateLimiter: SGRateLimiter = SGRateLimiter()) {
        precondition(accountKey.platform == .zalo, "SGZaloWebClient chỉ dùng cho tài khoản Zalo")
        self.accountKey = accountKey
        self.rateLimiter = rateLimiter
    }

    // MARK: - QR login state machine

    /// Áp một sự kiện QR. Chuyển trạng thái sai thứ tự bị bỏ qua và trả về false.
    @discardableResult
    public func apply(_ event: SGZaloQREvent, now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        switch (qrState, event) {
        case (_, .reset):
            qrState = .idle
        case (.idle, .qrIssued(let payload, let expiresAt)),
             (.expired, .qrIssued(let payload, let expiresAt)),
             (.failed, .qrIssued(let payload, let expiresAt)):
            qrState = .waitingScan(qrPayload: payload, expiresAt: expiresAt)
        case (.waitingScan(_, let expiresAt), .scanned):
            if now > expiresAt {
                qrState = .expired
                return false
            }
            qrState = .scanned
        case (.waitingScan, .expired), (.scanned, .expired):
            qrState = .expired
        case (.scanned, .authorized(let remoteAccountID)),
             (.waitingScan, .authorized(let remoteAccountID)):
            qrState = .authorized(remoteAccountID: remoteAccountID)
        case (_, .failed(let reason)):
            qrState = .failed(reason: reason)
        default:
            return false
        }
        return true
    }

    /// Kiểm tra hết hạn mã QR theo thời gian; gọi định kỳ khi đang chờ quét.
    public func refreshExpiry(now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        if case .waitingScan(_, let expiresAt) = qrState, now > expiresAt {
            qrState = .expired
        }
    }

    public func beginQRLogin(transport: SGZaloTransport) async throws {
        if case .authorized = qrState { return }
        let issued = try await transport.requestQR()
        apply(.qrIssued(payload: issued.payload, expiresAt: issued.expiresAt))
    }

    public func pollQRLogin(transport: SGZaloTransport) async throws {
        let event = try await transport.pollQR()
        apply(event)
    }

    // MARK: - Chuẩn hoá tin đến

    /// Chuẩn hoá tin thô thành sự kiện chung + tóm tắt hội thoại cho hộp thư.
    /// Trả về nil nếu tin trùng (đã thấy MessageKey này).
    public func normalize(_ raw: SGZaloRawMessage) -> (event: SGInboundEvent, summary: SGConversationSummary)? {
        let conversationKey = SGConversationKey(account: accountKey, remoteConversationID: raw.conversationID)
        let messageKey = SGMessageKey(conversation: conversationKey, remoteMessageID: raw.messageID)
        lock.lock()
        let isNew = dedupe.register("\(conversationKey)/\(raw.messageID)")
        lock.unlock()
        guard isNew else { return nil }

        let event = SGInboundEvent(
            message: messageKey,
            senderID: raw.senderID,
            text: raw.text,
            receivedAt: raw.timestamp,
            isFromSelf: raw.isFromSelf
        )
        let summary = SGConversationSummary(
            key: conversationKey,
            kind: raw.isGroup ? .group : .direct,
            title: raw.senderName,
            lastMessagePreview: String(raw.text.prefix(120)),
            lastMessageAt: raw.timestamp,
            unreadCount: raw.isFromSelf ? 0 : max(0, raw.unreadCount),
            needsReply: !raw.isFromSelf
        )
        return (event, summary)
    }

    // MARK: - Hàng đợi gửi

    /// Đưa tin vào hàng đợi của nick. Chưa gửi ngay; `processNext` mới gửi thật.
    @discardableResult
    public func enqueueSend(
        conversationID: String,
        text: String,
        priority: SGJobPriority = .automation,
        idempotencyKey: String,
        now: Date = Date()
    ) -> SGJob? {
        lock.lock(); defer { lock.unlock() }
        var job = SGJob(
            idempotencyKey: idempotencyKey,
            account: accountKey,
            conversation: SGConversationKey(account: accountKey, remoteConversationID: conversationID),
            priority: priority,
            state: .draft,
            createdAt: now
        )
        guard job.transition(to: .validated), job.transition(to: .queued) else { return nil }
        guard queue.enqueue(job) else { return nil }
        pendingTexts[job.id] = (conversationID, text)
        return job
    }

    /// Gửi tác vụ sẵn sàng tiếp theo qua transport.
    /// Trả về tác vụ đã xử lý, hoặc nil nếu hàng đợi rỗng / chạm giới hạn / chưa đăng nhập.
    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    @discardableResult
    public func processNext(transport: SGZaloTransport, now: Date = Date()) async -> SGJob? {
        let claimed: (job: SGJob, conversationID: String, text: String)? = withLock {
            guard qrState.isAuthorized,
                  rateLimiter.canSend(account: accountKey, now: now),
                  var job = queue.nextReady(account: accountKey, now: now),
                  let pending = pendingTexts[job.id]
            else { return nil }
            _ = job.transition(to: .running)
            job.attempts += 1
            queue.update(job)
            return (job, pending.conversationID, pending.text)
        }
        guard let claimed else { return nil }
        var job = claimed.job

        do {
            _ = try await transport.sendText(conversationID: claimed.conversationID, text: claimed.text)
            withLock {
                _ = job.transition(to: .succeeded)
                rateLimiter.record(account: accountKey, now: now)
                pendingTexts.removeValue(forKey: job.id)
                queue.update(job)
            }
        } catch let error as SGZaloTransportError {
            withLock {
            switch error {
            case .ambiguous(let reason):
                // Không rõ đã gửi chưa: unknown, không tự retry.
                _ = job.transition(to: .unknown)
                job.lastError = reason
            case .rejected(let reason):
                _ = job.transition(to: .failed)
                job.lastError = reason
                pendingTexts.removeValue(forKey: job.id)
            case .sessionExpired:
                _ = job.transition(to: .failed)
                job.lastError = "session-expired"
                qrState = .failed(reason: "session-expired")
                pendingTexts.removeValue(forKey: job.id)
            case .notConnected:
                _ = job.transition(to: .failed)
                job.lastError = "not-connected"
                pendingTexts.removeValue(forKey: job.id)
            }
            queue.update(job)
            }
        } catch {
            withLock {
                _ = job.transition(to: .unknown)
                job.lastError = String(describing: error)
                queue.update(job)
            }
        }
        return job
    }
}
