import Foundation
import SGBusinessCore

/// Máy trạng thái đăng nhập Zalo Web bằng QR.
///
/// Giao thức Zalo Web thật nằm ở các transport trong module này và vẫn
/// phải được kiểm chứng bằng nick thật trên iPhone; client này giữ máy
/// trạng thái QR, chuẩn hoá tin và hàng đợi gửi fail-closed.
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
    /// Long-poll chưa có kết quả (error_code 8): giữ nguyên trạng thái.
    case waiting
    case authorized(remoteAccountID: String)
    case expired
    /// Lỗi tạm thời (mạng/poll): KHÔNG giết phiên đã authorized.
    case failed(reason: String)
    /// Lỗi xác thực rõ ràng: phiên không còn dùng được, phải đăng nhập lại.
    case authFailed(reason: String)
    case reset
}

/// Tin thô từ transport, trước khi chuẩn hoá. Trường giữ tối thiểu, trung lập
/// với giao thức thật để không khoá cứng vào payload chưa kiểm chứng.
public struct SGZaloRawMessage: Sendable, Equatable {
    public var messageID: String
    public var conversationID: String
    public var senderID: String
    public var senderName: String
    /// Tên hội thoại (tên nhóm); nil thì dùng senderName cho 1-1.
    public var conversationTitle: String?
    public var text: String
    public var timestamp: Date
    public var isGroup: Bool
    public var isFromSelf: Bool
    public var unreadCount: Int
    /// Trường giao thức gốc để gửi seen/delivered (sendSeenEvent.js
    /// đọc cliMsgId/msgType/st/at/cmd/ts từ object tin). Nil nếu
    /// nguồn tin không có — không bịa giá trị.
    public var cliMessageID: String?
    public var msgType: String?
    public var receiptST: Int?
    public var receiptAT: Int?
    public var receiptCMD: Int?
    public var rawTimestampMs: Int64?
    /// Media/file/link đến đã chuẩn hoá (URL https an toàn) để màn
    /// chat hiện thumbnail/nhãn. `text` vẫn giữ placeholder dạng
    /// "[image]" cho automation không trả lời dựa trên nội dung
    /// chưa xem; chú thích thật nằm ở `caption`.
    public var attachments: [SGIncomingMediaAttachment]
    public var caption: String

    public init(
        messageID: String,
        conversationID: String,
        senderID: String,
        senderName: String,
        conversationTitle: String? = nil,
        text: String,
        timestamp: Date,
        isGroup: Bool = false,
        isFromSelf: Bool = false,
        unreadCount: Int = 0,
        cliMessageID: String? = nil,
        msgType: String? = nil,
        receiptST: Int? = nil,
        receiptAT: Int? = nil,
        receiptCMD: Int? = nil,
        rawTimestampMs: Int64? = nil,
        attachments: [SGIncomingMediaAttachment] = [],
        caption: String = ""
    ) {
        self.messageID = messageID
        self.conversationID = conversationID
        self.senderID = senderID
        self.senderName = senderName
        self.conversationTitle = conversationTitle
        self.text = text
        self.timestamp = timestamp
        self.isGroup = isGroup
        self.isFromSelf = isFromSelf
        self.unreadCount = unreadCount
        self.cliMessageID = cliMessageID
        self.msgType = msgType
        self.receiptST = receiptST
        self.receiptAT = receiptAT
        self.receiptCMD = receiptCMD
        self.rawTimestampMs = rawTimestampMs
        self.attachments = SGIncomingMediaAttachment.normalized(attachments)
        self.caption = caption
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
    func sendText(conversationID: String, isGroup: Bool, text: String) async throws -> String
}

public extension SGZaloTransport {
    func sendText(conversationID: String, text: String) async throws -> String {
        try await sendText(conversationID: conversationID, isGroup: false, text: text)
    }
}

/// Đường gửi media thật do tầng app cấp cho hàng đợi job (thường là
/// `SGZaloMediaTransport.sendMedia` của đúng nick, chung cổng proxy).
/// Trả mã tin từng đính kèm; lỗi theo cùng hợp đồng
/// `SGZaloTransportError`: rejected = chắc chắn chưa gửi,
/// ambiguous = không rõ đã gửi hay chưa, không tự gửi lại.
public typealias SGZaloMediaSender = @Sendable (
    _ conversationID: String, _ isGroup: Bool, _ caption: String,
    _ attachments: [SGZaloMediaAttachment]
) async throws -> [String]

/// Client logic cho một nick Zalo: trạng thái QR, chuẩn hoá tin đến,
/// hàng đợi gửi + giới hạn theo nick. Không chứa giao thức mạng thật.
public final class SGZaloWebClient: @unchecked Sendable {
    public let accountKey: SGAccountKey
    public private(set) var qrState: SGZaloQRState = .idle
    public private(set) var rateLimiter: SGRateLimiter
    private var dedupe = SGDedupeRegistry()
    /// Hàng đợi job bền vững (payload nằm trong job). Tầng app truyền bản
    /// SQLite; nil thì bản bộ nhớ. Restart không mất tin đang xếp.
    public let jobStore: any SGJobStore
    /// File staged của job media; job chỉ giữ ref trỏ vào đây.
    public let mediaOutbox: SGZaloMediaOutbox
    private let workerID = "zalo-\(UUID().uuidString)"
    private let lock = NSLock()
    /// Circuit breaker: 3 lỗi gửi liên tiếp thì dừng nick 30 phút.
    public private(set) var consecutiveSendFailures = 0
    public private(set) var circuitOpenUntil: Date?
    /// Giãn cách như người thật: thời điểm sớm nhất được gửi tin tiếp theo.
    public private(set) var nextAllowedSendAt: Date?
    /// Lỗi tạm thời gần nhất khi phiên vẫn authorized (degraded, chưa chết).
    public private(set) var degradedReason: String?
    /// Một lần gửi tại một thời điểm cho mỗi nick: hai processNext song
    /// song không được cùng qua cổng spacing/trần rồi bắn dồn dập.
    private var sendInFlight = false
    private var qrRequestInFlight = false

    public static let circuitFailureThreshold = 3
    public static let circuitOpenDuration: TimeInterval = 30 * 60

    public func isCircuitOpen(now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let until = circuitOpenUntil else { return false }
        return now < until
    }

    /// Giãn cách gửi automation: gõ phím theo độ dài + jitter, tổng 8–25 giây.
    /// `jitterUnit` 0...1 để test xác định; mặc định ngẫu nhiên thật.
    public static func spacingDelay(textLength: Int, jitterUnit: Double) -> TimeInterval {
        let typing = min(12, max(3, 2 + Double(max(0, textLength)) * 0.08))
        let jitter = 5 + min(1, max(0, jitterUnit)) * 8
        return min(25, max(8, typing + jitter))
    }

    /// Nơi persist rate-limit/dedupe/circuit/spacing. Tầng app truyền bản
    /// SQLite; nil thì chỉ giữ trong RAM như trước.
    private let safetyStore: (any SGSafetyStateStore)?

    private struct SafetySnapshot: Codable {
        var rateLimiter: SGRateLimiterSnapshot = .init()
        var dedupeKeys: [String] = []
        var consecutiveSendFailures: Int = 0
        var circuitOpenUntil: Date?
        var nextAllowedSendAt: Date?
    }

    private var safetyKey: String { "zalo.\(accountKey.localAccountID).safety.v1" }

    public init(
        accountKey: SGAccountKey,
        rateLimiter: SGRateLimiter = SGRateLimiter(),
        safetyStore: (any SGSafetyStateStore)? = nil,
        jobStore: (any SGJobStore)? = nil,
        mediaOutbox: SGZaloMediaOutbox = SGZaloMediaOutbox()
    ) {
        precondition(accountKey.platform == .zalo, "SGZaloWebClient chỉ dùng cho tài khoản Zalo")
        self.accountKey = accountKey
        self.rateLimiter = rateLimiter
        self.safetyStore = safetyStore
        self.jobStore = jobStore ?? SGInMemoryJobStore()
        self.mediaOutbox = mediaOutbox
        // Recovery: job running của phiên trước quá hạn lease -> unknown.
        self.jobStore.recoverExpiredJobLeases(now: Date())
        restoreSafetyState()
    }

    private func restoreSafetyState(now: Date = Date()) {
        guard let snapshot = safetyStore?.safetyValue(SafetySnapshot.self, forKey: safetyKey)
        else { return }
        rateLimiter.restore(snapshot.rateLimiter, now: now)
        dedupe.restore(SGDedupeSnapshot(keys: snapshot.dedupeKeys))
        consecutiveSendFailures = snapshot.consecutiveSendFailures
        circuitOpenUntil = snapshot.circuitOpenUntil
        nextAllowedSendAt = snapshot.nextAllowedSendAt
    }

    /// Chụp trạng thái dưới lock, ghi ra ngoài lock. Gọi trước khi gửi thật
    /// (trần/spacing đã tính) và sau khi có kết quả (circuit/bộ đếm lỗi).
    private func persistSafetyState(now: Date = Date()) {
        guard let safetyStore else { return }
        let snapshot = withLock {
            SafetySnapshot(
                rateLimiter: rateLimiter.snapshot(now: now),
                dedupeKeys: dedupe.snapshot().keys,
                consecutiveSendFailures: consecutiveSendFailures,
                circuitOpenUntil: circuitOpenUntil,
                nextAllowedSendAt: nextAllowedSendAt
            )
        }
        safetyStore.setSafetyValue(snapshot, forKey: safetyKey)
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
            guard !payload.isEmpty else { return false }
            if now > expiresAt {
                qrState = .expired
                return false
            }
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
            guard !remoteAccountID.isEmpty else { return false }
            // Mã đã hết hạn thì authorized đến muộn không được mở phiên
            // (trước đây chỉ scanned mới kiểm hạn).
            if case .waitingScan(_, let expiresAt) = qrState, now > expiresAt {
                qrState = .expired
                return false
            }
            qrState = .authorized(remoteAccountID: remoteAccountID)
            degradedReason = nil
        case (.authorized, .failed(let reason)):
            // Lỗi poll/mạng tạm thời không giết phiên tốt: chỉ đánh dấu degraded.
            degradedReason = reason
            return false
        case (_, .failed(let reason)):
            qrState = .failed(reason: reason)
        case (_, .authFailed(let reason)):
            qrState = .failed(reason: reason)
            degradedReason = nil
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

    public func beginQRLogin(transport: any SGZaloTransport) async throws {
        // Chỉ xin QR mới khi chưa có phiên/mã đang chờ: xin lại lúc
        // waitingScan/scanned/authorized có thể làm mất hiệu lực mã/phiên.
        let canBegin: Bool = withLock {
            if qrRequestInFlight { return false }
            switch qrState {
            case .idle, .expired, .failed:
                qrRequestInFlight = true
                return true
            case .waitingScan, .scanned, .authorized: return false
            }
        }
        guard canBegin else { return }
        defer { withLock { qrRequestInFlight = false } }
        let issued = try await transport.requestQR()
        apply(.qrIssued(payload: issued.payload, expiresAt: issued.expiresAt))
    }

    public func pollQRLogin(transport: any SGZaloTransport) async throws {
        do {
            let event = try await transport.pollQR()
            apply(event)
        } catch SGZaloTransportError.sessionExpired {
            apply(.authFailed(reason: "session-expired"))
            throw SGZaloTransportError.sessionExpired
        } catch {
            // Lỗi mạng tạm thời: giữ nguyên trạng thái, chỉ ghi degraded.
            // apply(.failed) ở đây từng giết mã QR đang chờ quét/xác
            // nhận chỉ vì một lần poll rớt mạng.
            withLock {
                switch qrState {
                case .waitingScan, .scanned, .authorized:
                    degradedReason = String(describing: error)
                case .idle, .expired, .failed:
                    break
                }
            }
            throw error
        }
    }

    // MARK: - Chuẩn hoá tin đến

    /// Chuẩn hoá tin thô thành sự kiện chung + tóm tắt hội thoại cho hộp thư.
    /// Trả về nil nếu tin trùng (đã thấy MessageKey này).
    public func normalize(
        _ raw: SGZaloRawMessage, receivedAt: Date = Date()
    ) -> (event: SGInboundEvent, summary: SGConversationSummary)? {
        guard !raw.messageID.isEmpty, !raw.conversationID.isEmpty else { return nil }
        let conversationKey = SGConversationKey(account: accountKey, remoteConversationID: raw.conversationID)
        let messageKey = SGMessageKey(conversation: conversationKey, remoteMessageID: raw.messageID)
        let isNew: Bool
        if let safetyStore {
            // Claim dedupe nguyên tử có TTL: hai client cùng nick/DB nhận
            // cùng tin cũng chỉ một bên xử lý.
            // TTL dedupe tính từ lúc NHẬN, không phải timestamp tin:
            // tin cũ phát lại muộn vẫn phải bị chặn trùng (timestamp
            // cũ làm khoá dedupe hết hạn ngay khi đăng ký).
            isNew = safetyStore.registerSafetyDedupeKey(
                "zalo.\(conversationKey)/\(raw.messageID)", now: receivedAt)
            if isNew {
                lock.lock()
                _ = dedupe.register("\(conversationKey)/\(raw.messageID)")
                lock.unlock()
            }
        } else {
            lock.lock()
            isNew = dedupe.register("\(conversationKey)/\(raw.messageID)")
            lock.unlock()
        }
        guard isNew else { return nil }
        persistSafetyState(now: receivedAt)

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
            title: raw.conversationTitle ?? raw.senderName,
            lastMessagePreview: String((raw.attachments.isEmpty
                ? raw.text
                : SGIncomingMediaAttachment.previewText(
                    attachments: raw.attachments, caption: raw.caption)
            ).prefix(120)),
            lastMessageAt: raw.timestamp,
            unreadCount: raw.isFromSelf ? 0 : max(0, raw.unreadCount),
            needsReply: !raw.isFromSelf
        )
        return (event, summary)
    }

    // MARK: - Hàng đợi gửi

    /// Đưa tin vào hàng đợi bền vững của nick (payload trong job).
    /// Trùng idempotencyKey (vĩnh viễn) trả nil. Chưa gửi ngay.
    @discardableResult
    public func enqueueSend(
        conversationID: String,
        isGroup: Bool = false,
        text: String,
        priority: SGJobPriority = .automation,
        idempotencyKey: String,
        metadata: [String: String] = [:],
        now: Date = Date()
    ) -> SGJob? {
        guard !conversationID.isEmpty,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var job = SGJob(
            idempotencyKey: idempotencyKey,
            account: accountKey,
            conversation: SGConversationKey(account: accountKey, remoteConversationID: conversationID),
            priority: priority,
            state: .draft,
            createdAt: now,
            payload: SGJobPayload(
                channel: .zaloText, recipientID: conversationID, text: text,
                metadata: metadata.merging(["isGroup": isGroup ? "1" : "0"]) { _, system in system })
        )
        guard job.transition(to: .validated), job.transition(to: .queued) else { return nil }
        guard jobStore.enqueueJob(job) else { return nil }
        return job
    }

    /// Đưa lô media/file vào cùng hàng đợi bền vững của nick: file
    /// staged vào outbox theo mã job, payload chỉ giữ ref + chú thích
    /// + tên file. Restart app job vẫn gửi được; trùng idempotencyKey
    /// trả nil và không để lại file mồ côi. Kiểm tra giới hạn server
    /// (số file/dung lượng/đuôi cấm) diễn ra ở transport lúc gửi,
    /// ở đây chỉ chặn đầu vào chắc chắn hỏng.
    @discardableResult
    public func enqueueMediaSend(
        conversationID: String,
        isGroup: Bool = false,
        caption: String = "",
        attachments: [SGZaloMediaAttachment],
        priority: SGJobPriority = .automation,
        idempotencyKey: String,
        metadata: [String: String] = [:],
        now: Date = Date()
    ) -> SGJob? {
        guard !conversationID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !attachments.isEmpty,
              attachments.allSatisfy({ attachment in
                  let name = attachment.fileName
                  let ext = (name as NSString).pathExtension.lowercased()
                  guard !name.isEmpty, !name.contains("\""), !name.contains("\r"),
                        !name.contains("\n"), !attachment.data.isEmpty,
                        !ext.isEmpty else { return false }
                  if ["jpg", "jpeg", "png", "webp", "gif"].contains(ext) {
                      return (attachment.imageWidth ?? 0) > 0
                          && (attachment.imageHeight ?? 0) > 0
                  }
                  return true
              }) else { return nil }
        // Trùng khoá thì dừng trước khi ghi file staged.
        guard jobStore.job(idempotencyKey: idempotencyKey) == nil else { return nil }
        let jobID = UUID()
        let ref = jobID.uuidString
        do {
            try mediaOutbox.stage(ref: ref, attachments: attachments)
        } catch {
            return nil
        }
        let namesJSON = (try? JSONSerialization.data(
            withJSONObject: attachments.map(\.fileName)))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        var job = SGJob(
            id: jobID,
            idempotencyKey: idempotencyKey,
            account: accountKey,
            conversation: SGConversationKey(
                account: accountKey, remoteConversationID: conversationID),
            priority: priority,
            state: .draft,
            createdAt: now,
            payload: SGJobPayload(
                channel: .zaloMedia, recipientID: conversationID,
                text: caption.isEmpty ? nil : caption,
                attachmentRef: ref,
                metadata: metadata.merging([
                    "isGroup": isGroup ? "1" : "0",
                    "mediaCount": String(attachments.count),
                    "mediaNames": namesJSON,
                ]) { _, system in system })
        )
        guard job.transition(to: .validated), job.transition(to: .queued),
              jobStore.enqueueJob(job) else {
            // Xếp job hỏng thì file staged không còn chủ: xoá ngay.
            mediaOutbox.remove(ref: ref)
            return nil
        }
        return job
    }

    /// Gửi tác vụ sẵn sàng tiếp theo qua transport.
    /// Trả về tác vụ đã xử lý, hoặc nil nếu hàng đợi rỗng / chạm giới hạn / chưa đăng nhập.
    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    /// Ghi một lỗi gửi; đủ ngưỡng thì mở circuit breaker 30 phút. Gọi trong lock.
    private func recordSendFailureLocked(now: Date) {
        consecutiveSendFailures += 1
        if consecutiveSendFailures >= Self.circuitFailureThreshold {
            circuitOpenUntil = now.addingTimeInterval(Self.circuitOpenDuration)
        }
    }

    /// Gửi job tới hạn tiếp theo của nick, text và media dùng chung
    /// một cổng spacing/circuit/trần theo nick. Không cấp
    /// `mediaSender` thì chỉ claim job text, job media nằm yên trong
    /// hàng đợi thay vì bị claim rồi đánh hỏng.
    @discardableResult
    public func processNext(
        transport: any SGZaloTransport,
        mediaSender: SGZaloMediaSender? = nil,
        sendGate: @Sendable (SGJob) -> Bool = { _ in true },
        now: Date = Date(),
        jitterUnit: Double = Double.random(in: 0...1)
    ) async -> SGJob? {
        let channels: Set<SGJobChannel> = mediaSender == nil
            ? [.zaloText] : [.zaloText, .zaloMedia]
        var circuitCleared = false
        // Kiểm tra circuit/spacing/authorized/trần trước khi claim để
        // không đốt attempts/lease cho job chưa được phép gửi.
        let gateOpen: Bool = withLock {
            if sendInFlight { return false }
            if let until = circuitOpenUntil {
                if now < until { return false }
                circuitOpenUntil = nil
                consecutiveSendFailures = 0
                circuitCleared = true
            }
            if let next = nextAllowedSendAt, now < next { return false }
            // Có safety store thì trần DB nguyên tử ở bước dưới là thẩm
            // quyền; RAM chỉ là gương, không chặn oan khi snapshot cũ.
            let open = safetyStore != nil
                ? qrState.isAuthorized
                : qrState.isAuthorized && rateLimiter.canSend(account: accountKey, now: now)
            if open { sendInFlight = true }
            return open
        }
        // Mọi đường thoát sau khi cổng mở đều phải nhả cờ gửi.
        defer { if gateOpen { withLock { sendInFlight = false } } }
        guard gateOpen else {
            if circuitCleared { persistSafetyState(now: now) }
            return nil
        }
        // Job tới hạn đầu hàng quyết định lease: upload media + chờ
        // file_done lâu hơn gửi text nhiều, lease ngắn sẽ bị recovery
        // đánh unknown giữa chừng. Hai worker đua nhau thì lease có
        // thể lệch một job, nhưng kết quả cuối vẫn ghi được
        // (unknown -> succeeded/failed) và không bao giờ gửi lại.
        let readyJobs = jobStore.jobs(account: accountKey, state: .queued)
            .filter {
                $0.notBefore <= now
                    && ($0.payload.map { channels.contains($0.channel) } ?? false)
            }
            .sorted {
                if $0.priority != $1.priority { return $0.priority > $1.priority }
                return $0.createdAt < $1.createdAt
            }
        let leaseDuration: TimeInterval =
            readyJobs.first?.payload?.channel == .zaloMedia ? 900 : 120
        if let safetyStore {
            // Chỉ chiếm suất khi thật sự có job tới hạn, tránh phí trần.
            guard !readyJobs.isEmpty else {
                if circuitCleared { persistSafetyState(now: now) }
                return nil
            }
            guard safetyStore.acquireRateLimitSlot(
                scope: "zalo", account: accountKey,
                perMinute: rateLimiter.perMinute, perDay: rateLimiter.perDay,
                now: now
            ) else {
                if circuitCleared { persistSafetyState(now: now) }
                return nil
            }
        }
        // Claim nguyên tử từ job store: hai worker/client cùng nick
        // không gửi trùng một job.
        guard var claimedJob = jobStore.claimNextJob(
            account: accountKey, channels: channels,
            owner: workerID, now: now,
            leaseDuration: leaseDuration) else {
            // Worker khác thắng claim: chắc chắn chưa gửi, nhả suất.
            safetyStore?.releaseRateLimitSlot(
                scope: "zalo", account: accountKey, at: now)
            return nil
        }
        // Kiểm tra lại consent/opt-out/kill switch/proxy ngay trước gửi.
        // Cổng đóng thì job chắc chắn chưa chạm mạng: tạm dừng, nhả suất.
        guard sendGate(claimedJob) else {
            safetyStore?.releaseRateLimitSlot(
                scope: "zalo", account: accountKey, at: now)
            _ = claimedJob.transition(to: .paused)
            claimedJob.lastError = "send-gate-closed"
            claimedJob.updatedAt = now
            claimedJob.leaseOwner = nil
            claimedJob.leaseExpiresAt = nil
            jobStore.updateJob(claimedJob)
            return claimedJob
        }
        guard let payload = claimedJob.payload,
              channels.contains(payload.channel),
              !payload.recipientID.isEmpty else {
            // Job cũ không payload / kênh lạ / rỗng: không biết gửi gì
            // hoặc không phải việc của Zalo, không đoán gửi bừa.
            _ = claimedJob.transition(to: .unknown)
            claimedJob.lastError = "missing-or-foreign-payload"
            claimedJob.updatedAt = now
            jobStore.updateJob(claimedJob)
            return claimedJob
        }
        // Chuẩn bị nội dung gửi trước khi tính trần/spacing: payload
        // hỏng hoặc file staged mất là lỗi cục bộ chắc chắn chưa chạm
        // mạng, không đốt suất gửi của nick và không tính circuit.
        let spacingTextLength: Int
        let sendAction: () async throws -> Void
        switch payload.channel {
        case .zaloText:
            guard let text = payload.text,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                _ = claimedJob.transition(to: .unknown)
                claimedJob.lastError = "missing-or-foreign-payload"
                claimedJob.updatedAt = now
                jobStore.updateJob(claimedJob)
                return claimedJob
            }
            spacingTextLength = text.count
            let recipientID = payload.recipientID
            let isGroup = payload.metadata["isGroup"] == "1"
            sendAction = {
                _ = try await transport.sendText(
                    conversationID: recipientID, isGroup: isGroup, text: text)
            }
        case .zaloMedia:
            guard let mediaSender, let ref = payload.attachmentRef else {
                _ = claimedJob.transition(to: .unknown)
                claimedJob.lastError = "missing-or-foreign-payload"
                claimedJob.updatedAt = now
                jobStore.updateJob(claimedJob)
                return claimedJob
            }
            let attachments: [SGZaloMediaAttachment]
            do {
                attachments = try mediaOutbox.load(ref: ref)
            } catch {
                // File staged mất/hỏng: chắc chắn chưa gửi gì, failed
                // để người dùng chọn lại file, không retry tự động.
                _ = claimedJob.transition(to: .failed)
                claimedJob.lastError = "media-outbox-missing"
                claimedJob.updatedAt = now
                jobStore.updateJob(claimedJob)
                return claimedJob
            }
            let caption = payload.text ?? ""
            spacingTextLength = caption.count
            let recipientID = payload.recipientID
            let isGroup = payload.metadata["isGroup"] == "1"
            sendAction = {
                _ = try await mediaSender(recipientID, isGroup, caption, attachments)
            }
        default:
            _ = claimedJob.transition(to: .unknown)
            claimedJob.lastError = "missing-or-foreign-payload"
            claimedJob.updatedAt = now
            jobStore.updateJob(claimedJob)
            return claimedJob
        }
        withLock {
            // Tính trần theo lần THỬ gửi, không chỉ lần thành công.
            rateLimiter.record(account: accountKey, now: now)
            nextAllowedSendAt = now.addingTimeInterval(
                Self.spacingDelay(textLength: spacingTextLength, jitterUnit: jitterUnit)
            )
        }
        var job = claimedJob
        // Trần lần thử + giãn cách đã tính ở bước claim: persist TRƯỚC khi
        // gửi thật, app chết giữa chừng cũng không reset trần/spacing.
        persistSafetyState(now: now)

        do {
            try await sendAction()
            withLock {
                _ = job.transition(to: .succeeded)
                consecutiveSendFailures = 0
                degradedReason = nil
            }
        } catch let error as SGZaloTransportError {
            withLock {
            switch error {
            case .ambiguous(let reason):
                // Không rõ đã gửi chưa: unknown, không tự retry.
                _ = job.transition(to: .unknown)
                job.lastError = reason
            case .rejected(let reason):
                // Lỗi rõ ràng chắc chắn chưa gửi và không tự hết: failed.
                _ = job.transition(to: .failed)
                job.lastError = reason
            case .sessionExpired:
                _ = job.transition(to: .failed)
                job.lastError = "session-expired"
                qrState = .failed(reason: "session-expired")
            case .notConnected:
                // Lỗi tạm/cổng proxy cục bộ: retry backoff, hết lượt thì
                // dead-letter; không tính circuit vì Zalo chưa từ chối gì,
                // proxy sửa xong nick gửi lại được ngay.
                sgApplyTransientFailure(&job, error: "not-connected", now: now)
            }
            if error != .notConnected {
                recordSendFailureLocked(now: now)
            }
            }
        } catch {
            withLock {
                recordSendFailureLocked(now: now)
                _ = job.transition(to: .unknown)
                job.lastError = String(describing: error)
            }
        }
        job.updatedAt = now
        jobStore.updateJob(job)
        // Media đã gửi xong thì xoá file staged ngay (riêng tư + dung
        // lượng). Failed/unknown/dead-letter giữ file: failed để gửi
        // lại tay, unknown chờ xử lý tay và không tự gửi lại.
        if job.state == .succeeded, payload.channel == .zaloMedia,
           let ref = payload.attachmentRef {
            mediaOutbox.remove(ref: ref)
        }
        // Bộ đếm lỗi/circuit sau kết quả gửi phải bền qua restart.
        persistSafetyState(now: now)
        return job
    }
}
