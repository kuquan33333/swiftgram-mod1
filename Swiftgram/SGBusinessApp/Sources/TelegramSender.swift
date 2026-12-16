import Foundation
import SGBusinessCore
import SGBusinessStorage

/// Kết quả một lần tầng TelegramUI đưa tin vào engine gốc.
///
/// `enqueued` chỉ khẳng định Postbox/engine gốc đã nhận tin vào hàng đợi
/// gửi của chính Telegram (signal `enqueueMessages` phát message id).
/// Nó KHÔNG khẳng định máy chủ đã nhận: engine gốc tự gửi/retry từ đó,
/// giống tin người dùng gõ tay. Vì vậy job Business sang `succeeded`
/// với metadata `nativeEnqueued=1`, không ghi là "đã giao".
public enum SGTelegramSendOutcome: Equatable, Sendable {
    case enqueued(messageID: String?)
    /// Chắc chắn chưa vào engine (nick chưa sẵn sàng, chưa đăng ký
    /// sender...): retry backoff qua hàng đợi job.
    case transientFailure(reason: String)
    /// Chắc chắn không gửi được và retry không ích gì (peer sai...).
    case permanentFailure(reason: String)
    /// Không rõ đã vào engine chưa: job sang `unknown`, không tự gửi lại.
    case ambiguous(reason: String)
}

/// Điểm nối duy nhất sang engine Telegram gốc. Module Business cố ý
/// không import TelegramCore/AccountContext: tầng TelegramUI đăng ký
/// một sender bọc `enqueueMessages(account:peerId:messages:)` đã xác
/// minh trong code gốc (xem docs/swiftgram-muse/17-telegram-sender-and-chat-tab.md).
///
/// Quy ước định danh (bắt buộc khớp lúc đồng bộ nick/hội thoại):
/// - `accountID` là `String(context.account.id.int64)`.
/// - `peerID` là `peer.id.toInt64()` (đã đóng gói namespace), phía
///   TelegramUI khôi phục bằng `PeerId(peerID)`. Không truyền id user
///   thô: nhóm/kênh/secret chat sẽ mở/gửi nhầm peer.
public protocol SGTelegramMessageSender: Sendable {
    func sendTelegramText(
        accountID: String,
        peerID: Int64,
        text: String,
        idempotencyKey: String
    ) async -> SGTelegramSendOutcome
}

/// Drain hàng đợi job Telegram (`telegramMessage`) của một nick:
/// automation và campaign dùng chung một đường, claim nguyên tử theo
/// kênh, một job tại một thời điểm cho mỗi nick để giữ thứ tự bong bóng.
public final class SGTelegramJobDrainer: @unchecked Sendable {
    private let jobStore: any SGJobStore
    /// Cổng kiểm tra lại tại thời điểm gửi (kill switch/cờ nền tảng/
    /// tài khoản còn active). Đóng cổng thì không claim, job giữ queued.
    private let gate: @Sendable (SGAccountKey) -> Bool
    /// Cổng theo từng job sau claim: consent/opt-out/campaign/automation
    /// phải còn đúng tại thời điểm gửi, không chỉ lúc xếp hàng.
    private let jobGate: @Sendable (SGJob) -> Bool
    private let workerID = "telegram-\(UUID().uuidString)"
    private let lock = NSLock()
    private var inFlight: Set<SGAccountKey> = []

    public init(
        jobStore: any SGJobStore,
        gate: @escaping @Sendable (SGAccountKey) -> Bool = { _ in true },
        jobGate: @escaping @Sendable (SGJob) -> Bool = { _ in true }
    ) {
        self.jobStore = jobStore
        self.gate = gate
        self.jobGate = jobGate
    }

    private func begin(_ account: SGAccountKey) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !inFlight.contains(account) else { return false }
        inFlight.insert(account)
        return true
    }

    private func end(_ account: SGAccountKey) {
        lock.lock(); defer { lock.unlock() }
        inFlight.remove(account)
    }

    /// Gửi job Telegram tới hạn tiếp theo của nick. Nil khi hàng đợi
    /// rỗng/chưa tới giờ giãn cách/cổng đóng/đang có lượt drain khác.
    @discardableResult
    public func processNext(
        account: SGAccountKey,
        sender: any SGTelegramMessageSender,
        now: Date = Date()
    ) async -> SGJob? {
        guard account.platform == .telegram, gate(account), begin(account) else {
            return nil
        }
        defer { end(account) }
        guard var job = jobStore.claimNextJob(
            account: account, channels: [.telegramMessage],
            owner: workerID, now: now) else { return nil }

        func finish(_ mutate: (inout SGJob) -> Void) -> SGJob {
            mutate(&job)
            job.updatedAt = now
            jobStore.updateJob(job)
            return job
        }

        guard jobGate(job) else {
            return finish {
                _ = $0.transition(to: .paused)
                $0.lastError = "send-gate-closed"
                $0.leaseOwner = nil
                $0.leaseExpiresAt = nil
            }
        }

        guard let payload = job.payload,
              payload.channel == .telegramMessage,
              let peerID = Int64(payload.recipientID), peerID != 0,
              let text = payload.text,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            // Payload hỏng/thiếu: chắc chắn chưa gửi gì, failed rõ ràng
            // để vận hành thấy, không unknown và không đoán peer.
            return finish {
                _ = $0.transition(to: .failed)
                $0.lastError = "missing-or-invalid-telegram-payload"
            }
        }

        let outcome = await sender.sendTelegramText(
            accountID: account.localAccountID,
            peerID: peerID,
            text: text,
            idempotencyKey: job.idempotencyKey)
        switch outcome {
        case .enqueued(let messageID):
            return finish {
                _ = $0.transition(to: .succeeded)
                $0.lastError = nil
                $0.payload?.metadata["nativeEnqueued"] = "1"
                if let messageID, !messageID.isEmpty {
                    $0.payload?.metadata["sentMessageID"] = messageID
                }
            }
        case .transientFailure(let reason):
            return finish { sgApplyTransientFailure(&$0, error: reason, now: now) }
        case .permanentFailure(let reason):
            return finish {
                _ = $0.transition(to: .failed)
                $0.lastError = reason
            }
        case .ambiguous(let reason):
            return finish {
                _ = $0.transition(to: .unknown)
                $0.lastError = reason
            }
        }
    }

    /// Drain tối đa `maxJobs` job tới hạn; job hẹn giãn cách tương lai
    /// không bị claim sớm (claim tự lọc `notBefore`).
    @discardableResult
    public func drain(
        account: SGAccountKey,
        sender: any SGTelegramMessageSender,
        maxJobs: Int = 30,
        now: Date = Date()
    ) async -> Int {
        var processed = 0
        while processed < max(0, maxJobs) {
            guard await processNext(account: account, sender: sender, now: now) != nil
            else { break }
            processed += 1
        }
        return processed
    }
}

extension SGBusinessApp {
    /// Tầng TelegramUI đăng ký sender engine gốc lúc khởi tạo root
    /// controller, huỷ đăng ký (nil) khi đăng xuất/huỷ context.
    /// Đăng ký xong drain ngay job automation/campaign đang chờ của
    /// mọi nick Telegram, không chờ sự kiện mới.
    public func registerTelegramSender(_ sender: (any SGTelegramMessageSender)?) {
        telegramRuntime.setSender(sender)
        guard sender != nil else { return }
        for account in coordinator.store.allAccounts()
        where account.key.platform == .telegram {
            drainTelegramJobs(account: account.key)
        }
    }

    /// Huỷ đăng ký sender của đúng root đang huỷ; sender của root
    /// nick mới (đăng ký trước khi root cũ deinit) được giữ nguyên.
    public func unregisterTelegramSender(
        ifCurrent sender: any SGTelegramMessageSender
    ) {
        telegramRuntime.clearSender(ifIdenticalTo: sender)
    }

    public var hasTelegramSender: Bool { telegramRuntime.sender != nil }

    /// Xếp một bong bóng automation Telegram vào hàng đợi bền vững rồi
    /// drain. Chưa có sender đăng ký thì job vẫn queued chờ đăng ký,
    /// executor nhận job (đã xếp) chứ không handoff oan; giao diện vận
    /// hành thấy job queued, không ai báo là đã gửi.
    func enqueueAutomationTelegramJob(_ request: SGAutomationSendRequest) -> SGJob? {
        guard request.account.platform == .telegram,
              let peerID = Int64(request.recipientID), peerID != 0,
              !request.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        // Xếp lại cùng idempotency (executor retry): trả job cũ, không
        // chiếm suất rate-limit mới, không tạo bản sao.
        if let existing = sqliteStore.job(idempotencyKey: request.idempotencyKey) {
            drainTelegramJobs(account: request.account)
            return existing
        }
        guard sqliteStore.acquireRateLimitSlot(
            scope: "telegram-automation", account: request.account,
            perMinute: coordinator.rateLimiter.perMinute,
            perDay: coordinator.rateLimiter.perDay,
            now: request.now) else { return nil }
        var metadata = request.metadata
        if case .telegram(let isGroup) = request.route {
            metadata["isGroup"] = isGroup ? "1" : "0"
        }
        var job = SGJob(
            idempotencyKey: request.idempotencyKey,
            account: request.account,
            conversation: request.conversation,
            priority: request.priority,
            state: .draft,
            createdAt: request.now,
            payload: SGJobPayload(
                channel: .telegramMessage,
                recipientID: request.recipientID,
                text: request.text,
                metadata: metadata))
        guard job.transition(to: .validated), job.transition(to: .queued),
              sqliteStore.enqueueJob(job) else {
            sqliteStore.releaseRateLimitSlot(
                scope: "telegram-automation", account: request.account,
                at: request.now)
            // Race xếp trùng khoá: job thắng cuộc là kết quả đúng.
            return sqliteStore.job(idempotencyKey: request.idempotencyKey)
        }
        drainTelegramJobs(account: request.account)
        return job
    }

    /// Drain nền job Telegram của một nick (automation + campaign).
    /// Không có sender thì không làm gì: job giữ queued tới khi
    /// TelegramUI đăng ký, tuyệt đối không gửi qua kênh khác.
    public func drainTelegramJobs(account: SGAccountKey) {
        guard account.platform == .telegram,
              let sender = telegramRuntime.sender else { return }
        let drainer = telegramRuntime.drainer(
            jobStore: sqliteStore,
            gate: { [weak self] key in
                guard let self else { return false }
                let flags = self.coordinator.flags
                guard !flags.killSwitch, flags.platformEnabled(.telegram) else {
                    return false
                }
                return self.coordinator.store.account(for: key)?.canSend == true
            },
            jobGate: { [weak self] job in
                self?.jobSendGate(job) ?? false
            })
        Task {
            await drainer.drain(account: account, sender: sender)
        }
    }
}
