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

    public var isTerminal: Bool {
        switch self {
        case .succeeded, .failed, .cancelled: return true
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
        lastError: String? = nil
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
    }

    public mutating func transition(to next: SGJobState) -> Bool {
        guard state.canTransition(to: next) else { return false }
        state = next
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
        order = Array(snapshot.keys.suffix(capacity))
        seen = Set(order)
    }
}

/// Chọn tác vụ tiếp theo: đúng tài khoản, đã tới giờ, ưu tiên cao trước, cũ trước.
public struct SGJobQueue: Sendable {
    public private(set) var jobs: [SGJob] = []

    public init() {}

    public mutating func enqueue(_ job: SGJob) -> Bool {
        if jobs.contains(where: { $0.idempotencyKey == job.idempotencyKey && !$0.state.isTerminal }) {
            return false
        }
        jobs.append(job)
        return true
    }

    public func nextReady(account: SGAccountKey, now: Date) -> SGJob? {
        jobs
            .filter { $0.account == account && $0.state == .queued && $0.notBefore <= now }
            .sorted {
                if $0.priority != $1.priority { return $0.priority > $1.priority }
                return $0.createdAt < $1.createdAt
            }
            .first
    }

    public mutating func update(_ job: SGJob) {
        if let index = jobs.firstIndex(where: { $0.id == job.id }) {
            jobs[index] = job
        }
    }

    public func activeCount(account: SGAccountKey) -> Int {
        jobs.filter { $0.account == account && !$0.state.isTerminal }.count
    }
}
