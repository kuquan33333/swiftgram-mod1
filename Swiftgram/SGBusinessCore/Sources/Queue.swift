import Foundation

public enum SGJobState: String, Codable, Sendable {
    case draft
    case validated
    case queued
    case running
    case succeeded
    case failed
    case unknown
    case paused
    case cancelRequested
    case cancelled
    /// Hết lượt retry lỗi tạm: giữ lại để người vận hành xem/xử lý tay,
    /// không tự gửi lại.
    case deadLetter

    public var isTerminal: Bool {
        switch self {
        case .succeeded, .failed, .cancelled, .deadLetter: return true
        default: return false
        }
    }

    /// Chuyển trạng thái hợp lệ. `unknown` không tự retry vì có thể đã gửi thật.
    public func canTransition(to next: SGJobState) -> Bool {
        switch (self, next) {
        case (.draft, .validated), (.draft, .cancelled),
             (.validated, .queued), (.validated, .cancelled),
             (.queued, .running), (.queued, .paused), (.queued, .cancelled),
             (.running, .succeeded), (.running, .failed), (.running, .unknown), (.running, .cancelRequested),
             // Chỉ dùng khi cổng an toàn đóng SAU claim nhưng TRƯỚC mọi
             // thao tác mạng (opt-out/kill switch/proxy): job chắc chắn
             // chưa gửi nên tạm dừng để kiểm tra lại khi chạy tiếp.
             (.running, .paused),
             (.running, .queued), (.running, .deadLetter), (.queued, .deadLetter),
             (.paused, .queued), (.paused, .cancelled),
             (.cancelRequested, .cancelled), (.cancelRequested, .unknown),
             (.unknown, .succeeded), (.unknown, .failed):
            return true
        default:
            return false
        }
    }
}

public enum SGJobPriority: Int, Codable, Sendable, Comparable {
    case campaign = 0
    case automation = 1
    case manual = 2
    case customerWaiting = 3

    public static func < (lhs: SGJobPriority, rhs: SGJobPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}


/// Kênh gửi của job. Payload mang đủ dữ kiện để restart app vẫn biết
/// gửi gì, cho ai, qua kênh nào mà không cần bộ nhớ RAM.
public enum SGJobChannel: String, Codable, Sendable {
    case zaloText
    /// Media/file Zalo: payload.text là chú thích, attachmentRef trỏ
    /// thư mục file staged trên máy (không chứa dữ liệu thô trong job).
    case zaloMedia
    case facebookMessage
    /// Media/file Fanpage: payload.text là chú thích, attachmentRef
    /// trỏ thư mục file staged trên máy như zaloMedia.
    case facebookMedia
    case facebookPrivateReply
    case telegramMessage
    case generic
}

public struct SGJobPayload: Codable, Sendable, Equatable {
    public var channel: SGJobChannel
    /// ID người nhận/hội thoại phía nền tảng (conversationID, PSID, commentID...).
    public var recipientID: String
    public var text: String?
    /// Tham chiếu file đính kèm đã lưu trên máy (không chứa dữ liệu thô/bí mật).
    public var attachmentRef: String?
    public var metadata: [String: String]

    public init(channel: SGJobChannel, recipientID: String, text: String? = nil,
                attachmentRef: String? = nil, metadata: [String: String] = [:]) {
        self.channel = channel
        self.recipientID = recipientID
        self.text = text
        self.attachmentRef = attachmentRef
        self.metadata = metadata
    }
}

/// Chính sách retry lỗi tạm: backoff nhân đôi có trần, hết lượt thì dead-letter.
public struct SGJobRetryPolicy: Codable, Sendable, Equatable {
    public var maxAttempts: Int
    public var baseDelay: TimeInterval
    public var maxDelay: TimeInterval
    public init(maxAttempts: Int = 3, baseDelay: TimeInterval = 30, maxDelay: TimeInterval = 30 * 60) {
        self.maxAttempts = max(1, maxAttempts)
        self.baseDelay = max(0, baseDelay)
        self.maxDelay = max(self.baseDelay, maxDelay)
    }
    private enum CodingKeys: String, CodingKey { case maxAttempts, baseDelay, maxDelay }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Decode không qua init thường: giá trị âm/hỏng phải kẹp lại,
        // nếu không backoff âm làm retry ngay lập tức vô hạn.
        maxAttempts = max(1, try c.decodeIfPresent(Int.self, forKey: .maxAttempts) ?? 3)
        baseDelay = max(0, try c.decodeIfPresent(TimeInterval.self, forKey: .baseDelay) ?? 30)
        maxDelay = max(baseDelay, try c.decodeIfPresent(TimeInterval.self, forKey: .maxDelay) ?? 30 * 60)
    }

    /// Độ trễ trước lần thử kế tiếp sau khi lần `attempt` (1-based) lỗi tạm.
    public func delay(afterAttempt attempt: Int) -> TimeInterval {
        let exponent = Double(min(30, max(0, attempt - 1)))
        let value = baseDelay * pow(2, exponent)
        return value.isFinite ? min(maxDelay, value) : maxDelay
    }
}

public struct SGJob: Codable, Sendable, Equatable {
    public let id: UUID
    public let idempotencyKey: String
    public let account: SGAccountKey
    public let conversation: SGConversationKey?
    public var priority: SGJobPriority
    public var state: SGJobState
    public var attempts: Int
    public var createdAt: Date
    public var notBefore: Date
    public var lastError: String?
    /// Nội dung/người nhận/kênh bền vững; nil với job cũ trước bản này.
    public var payload: SGJobPayload?
    public var maxAttempts: Int
    /// Worker đang giữ job và hạn lease. Lease hết hạn khi app bị giết
    /// giữa chừng: recovery chuyển job sang `unknown`, không tự gửi lại
    /// vì không rõ phía nền tảng đã nhận hay chưa.
    public var leaseOwner: String?
    public var leaseExpiresAt: Date?
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        idempotencyKey: String,
        account: SGAccountKey,
        conversation: SGConversationKey? = nil,
        priority: SGJobPriority = .automation,
        state: SGJobState = .draft,
        attempts: Int = 0,
        createdAt: Date,
        notBefore: Date? = nil,
        lastError: String? = nil,
        payload: SGJobPayload? = nil,
        maxAttempts: Int = 3,
        leaseOwner: String? = nil,
        leaseExpiresAt: Date? = nil,
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.idempotencyKey = idempotencyKey
        self.account = account
        self.conversation = conversation
        self.priority = priority
        self.state = state
        self.attempts = attempts
        self.createdAt = createdAt
        self.notBefore = notBefore ?? createdAt
        self.lastError = lastError
        self.payload = payload
        self.maxAttempts = max(1, maxAttempts)
        self.leaseOwner = leaseOwner
        self.leaseExpiresAt = leaseExpiresAt
        self.updatedAt = updatedAt ?? createdAt
    }

    // Decode tương thích ngược: payload job cũ trong SQLite thiếu trường mới.
    private enum CodingKeys: String, CodingKey {
        case id, idempotencyKey, account, conversation, priority, state
        case attempts, createdAt, notBefore, lastError
        case payload, maxAttempts, leaseOwner, leaseExpiresAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        idempotencyKey = try c.decode(String.self, forKey: .idempotencyKey)
        account = try c.decode(SGAccountKey.self, forKey: .account)
        conversation = try c.decodeIfPresent(SGConversationKey.self, forKey: .conversation)
        priority = try c.decode(SGJobPriority.self, forKey: .priority)
        state = try c.decode(SGJobState.self, forKey: .state)
        attempts = try c.decode(Int.self, forKey: .attempts)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        notBefore = try c.decode(Date.self, forKey: .notBefore)
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        payload = try c.decodeIfPresent(SGJobPayload.self, forKey: .payload)
        maxAttempts = max(1, try c.decodeIfPresent(Int.self, forKey: .maxAttempts) ?? 3)
        leaseOwner = try c.decodeIfPresent(String.self, forKey: .leaseOwner)
        leaseExpiresAt = try c.decodeIfPresent(Date.self, forKey: .leaseExpiresAt)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }

    public mutating func transition(to next: SGJobState) -> Bool {
        guard state.canTransition(to: next) else { return false }
        state = next
        if next != .running {
            leaseOwner = nil
            leaseExpiresAt = nil
        }
        return true
    }
}

/// Chống trùng sự kiện/tác vụ theo khoá idempotency, có trần bộ nhớ.
public struct SGDedupeRegistry: Sendable {
    public var capacity: Int
    private var seen: Set<String> = []
    private var order: [String] = []

    public init(capacity: Int = 5000) {
        self.capacity = max(1, capacity)
    }

    /// Trả về true nếu là lần đầu thấy khoá này.
    public mutating func register(_ key: String) -> Bool {
        if seen.contains(key) { return false }
        seen.insert(key)
        order.append(key)
        if order.count > capacity {
            let overflow = order.count - capacity
            for old in order.prefix(overflow) { seen.remove(old) }
            order.removeFirst(overflow)
        }
        return true
    }

    public func contains(_ key: String) -> Bool { seen.contains(key) }

    public func snapshot() -> SGDedupeSnapshot {
        SGDedupeSnapshot(keys: order)
    }

    /// Khôi phục sau restart; vượt trần thì bỏ khoá cũ nhất như lúc chạy.
    public mutating func restore(_ snapshot: SGDedupeSnapshot) {
        // Ảnh chụp hỏng có khoá trùng: giữ lần xuất hiện cuối, nếu không
        // eviction xoá một bản sao và khoá "sống lại" dù vẫn còn trong order.
        var unique: [String] = []
        var seenKeys = Set<String>()
        for key in snapshot.keys.reversed() where seenKeys.insert(key).inserted {
            unique.append(key)
        }
        order = Array(unique.reversed().suffix(capacity))
        seen = Set(order)
    }
}

/// Chọn tác vụ tiếp theo: đúng tài khoản, đã tới giờ, ưu tiên cao trước, cũ trước.
public struct SGJobQueue: Sendable {
    public private(set) var jobs: [SGJob] = []

    public init() {}

    /// Idempotency vĩnh viễn: khoá đã từng xếp hàng (kể cả đã xong/hỏng)
    /// không bao giờ xếp lại, tránh gửi trùng khi campaign chạy lại.
    public mutating func enqueue(_ job: SGJob) -> Bool {
        if jobs.contains(where: { $0.idempotencyKey == job.idempotencyKey || $0.id == job.id }) {
            return false
        }
        jobs.append(job)
        return true
    }

    public func job(idempotencyKey: String) -> SGJob? {
        jobs.first { $0.idempotencyKey == idempotencyKey }
    }

    /// Claim nguyên tử trong hàng đợi RAM: chuyển running, tăng attempts,
    /// gắn lease. Hai worker cùng claim chỉ một được job.
    public mutating func claimNext(
        account: SGAccountKey, owner: String, now: Date,
        leaseDuration: TimeInterval = 120,
        channels: Set<SGJobChannel>? = nil
    ) -> SGJob? {
        guard let candidate = nextReady(account: account, now: now, channels: channels),
              let index = jobs.firstIndex(where: { $0.id == candidate.id })
        else { return nil }
        var job = jobs[index]
        guard job.transition(to: .running) else { return nil }
        job.attempts += 1
        job.leaseOwner = owner
        job.leaseExpiresAt = now.addingTimeInterval(min(3600, max(10, leaseDuration)))
        job.updatedAt = now
        jobs[index] = job
        return job
    }

    /// Job running quá hạn lease (worker/app chết): sang unknown,
    /// tuyệt đối không tự retry vì có thể đã gửi thật.
    @discardableResult
    public mutating func recoverExpiredLeases(now: Date) -> [SGJob] {
        var recovered: [SGJob] = []
        for index in jobs.indices
        where jobs[index].state == .running
            && (jobs[index].leaseExpiresAt ?? .distantPast) <= now {
            var job = jobs[index]
            _ = job.transition(to: .unknown)
            job.lastError = "lease-expired"
            job.updatedAt = now
            jobs[index] = job
            recovered.append(job)
        }
        return recovered
    }

    public func nextReady(
        account: SGAccountKey, now: Date, channels: Set<SGJobChannel>? = nil
    ) -> SGJob? {
        jobs
            .filter {
                $0.account == account && $0.state == .queued && $0.notBefore <= now
                    // Lọc kênh ngay lúc claim: worker Zalo/Facebook/Telegram
                    // không được claim (rồi đánh unknown) job của kênh khác
                    // chỉ vì cùng một tài khoản.
                    && (channels == nil || $0.payload.map { channels!.contains($0.channel) } == true)
            }
            .sorted {
                if $0.priority != $1.priority { return $0.priority > $1.priority }
                return $0.createdAt < $1.createdAt
            }
            .first
    }

    /// Cập nhật có kiểm tra chuyển trạng thái: bản sao cũ của worker
    /// (lease đã hết hạn, job đã sang unknown) không được ghi đè thành
    /// queued để gửi lại trùng; khoá idempotency không đổi được.
    public mutating func update(_ job: SGJob) {
        guard let index = jobs.firstIndex(where: { $0.id == job.id }) else { return }
        let existing = jobs[index]
        guard existing.idempotencyKey == job.idempotencyKey else { return }
        if existing.state == job.state {
            guard job.updatedAt >= existing.updatedAt else { return }
        } else {
            guard existing.state.canTransition(to: job.state) else { return }
        }
        jobs[index] = job
    }

    public func activeCount(account: SGAccountKey) -> Int {
        jobs.filter { $0.account == account && !$0.state.isTerminal }.count
    }

    /// Đã có tác vụ chưa kết thúc với khoá idempotency này chưa.
    /// Kiểm tra trước khi chiếm suất rate-limit để không phí trần gửi.
    public func containsActive(idempotencyKey: String) -> Bool {
        jobs.contains { $0.idempotencyKey == idempotencyKey && !$0.state.isTerminal }
    }
}


/// Nơi lưu job bền vững. Bản SQLite ở SGBusinessStorage; bản bộ nhớ cho
/// test/xem trước. Mọi thao tác claim phải nguyên tử để hai worker
/// không cùng gửi một job.
public protocol SGJobStore: AnyObject, Sendable {
    /// Xếp job mới. Trả false nếu idempotencyKey đã từng tồn tại
    /// (vĩnh viễn, kể cả job đã terminal).
    @discardableResult func enqueueJob(_ job: SGJob) -> Bool
    func job(id: UUID) -> SGJob?
    func job(idempotencyKey: String) -> SGJob?
    func jobs(account: SGAccountKey?, state: SGJobState?) -> [SGJob]
    /// Claim job tới hạn ưu tiên cao nhất của nick: queued -> running,
    /// attempts + 1, gắn lease. Nil nếu không có job sẵn sàng.
    func claimNextJob(account: SGAccountKey, owner: String, now: Date,
                      leaseDuration: TimeInterval) -> SGJob?
    /// Claim nguyên tử chỉ job thuộc `channels`. Bắt buộc implement thật
    /// (không có bản mặc định không nguyên tử): mỗi kênh gửi chỉ được
    /// chạm job của mình.
    func claimNextJob(account: SGAccountKey, channels: Set<SGJobChannel>,
                      owner: String, now: Date, leaseDuration: TimeInterval) -> SGJob?
    /// Ghi kết quả/cập nhật job đã claim (succeeded/failed/unknown/
    /// queued retry/deadLetter...).
    func updateJob(_ job: SGJob)
    /// Recovery lúc khởi động/định kỳ: running quá hạn lease -> unknown.
    @discardableResult func recoverExpiredJobLeases(now: Date) -> [SGJob]
}

public extension SGJobStore {
    func claimNextJob(account: SGAccountKey, owner: String, now: Date = Date(),
                      leaseDuration: TimeInterval = 120) -> SGJob? {
        claimNextJob(account: account, owner: owner, now: now, leaseDuration: leaseDuration)
    }
    func claimNextJob(account: SGAccountKey, channels: Set<SGJobChannel>,
                      owner: String, now: Date = Date(),
                      leaseDuration: TimeInterval = 120) -> SGJob? {
        claimNextJob(account: account, channels: channels, owner: owner,
                     now: now, leaseDuration: leaseDuration)
    }
}

/// Áp kết quả lỗi tạm lên job đã claim: còn lượt thì queued lại với
/// backoff, hết lượt thì dead-letter. Dùng chung cho mọi kênh gửi.
public func sgApplyTransientFailure(
    _ job: inout SGJob, error: String, now: Date,
    policy: SGJobRetryPolicy = SGJobRetryPolicy()
) {
    // Chỉ job đang chạy mới retry/dead-letter được; gọi nhầm trên job
    // queued/terminal không được dời notBefore hay đổi trạng thái.
    guard job.state == .running else { return }
    job.lastError = error
    job.updatedAt = now
    if job.attempts >= min(job.maxAttempts, policy.maxAttempts) {
        _ = job.transition(to: .deadLetter)
    } else {
        job.notBefore = now.addingTimeInterval(policy.delay(afterAttempt: job.attempts))
        _ = job.transition(to: .queued)
    }
}

public final class SGInMemoryJobStore: SGJobStore, @unchecked Sendable {
    private var queue = SGJobQueue()
    private let lock = NSLock()
    public init() {}

    @discardableResult
    public func enqueueJob(_ job: SGJob) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return queue.enqueue(job)
    }
    public func job(id: UUID) -> SGJob? {
        lock.lock(); defer { lock.unlock() }
        return queue.jobs.first { $0.id == id }
    }
    public func job(idempotencyKey: String) -> SGJob? {
        lock.lock(); defer { lock.unlock() }
        return queue.job(idempotencyKey: idempotencyKey)
    }
    public func jobs(account: SGAccountKey?, state: SGJobState?) -> [SGJob] {
        lock.lock(); defer { lock.unlock() }
        return queue.jobs.filter {
            (account == nil || $0.account == account) && (state == nil || $0.state == state)
        }
    }
    public func claimNextJob(account: SGAccountKey, owner: String, now: Date,
                             leaseDuration: TimeInterval) -> SGJob? {
        lock.lock(); defer { lock.unlock() }
        return queue.claimNext(account: account, owner: owner, now: now,
                               leaseDuration: leaseDuration)
    }
    public func claimNextJob(account: SGAccountKey, channels: Set<SGJobChannel>,
                             owner: String, now: Date,
                             leaseDuration: TimeInterval) -> SGJob? {
        lock.lock(); defer { lock.unlock() }
        return queue.claimNext(account: account, owner: owner, now: now,
                               leaseDuration: leaseDuration, channels: channels)
    }
    public func updateJob(_ job: SGJob) {
        lock.lock(); defer { lock.unlock() }
        queue.update(job)
    }
    @discardableResult
    public func recoverExpiredJobLeases(now: Date) -> [SGJob] {
        lock.lock(); defer { lock.unlock() }
        return queue.recoverExpiredLeases(now: now)
    }
}
