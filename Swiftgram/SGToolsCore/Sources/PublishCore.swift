import Foundation

/// Publishing & Story Studio core (Phase 6).
public enum ScheduleKind: String, Codable {
    case immediate
    case serverScheduled   // Telegram scheduled messages, sent by server
    case localQueue        // only runs while app is alive; never promised 24/7
}
public struct PublishDestination: Codable, Equatable, Identifiable {
    public let accountID: Int64
    public let peerID: Int64
    public var title: String
    public var permissions: GroupPermissions
    public var id: Int64 { peerID }
    public init(accountID: Int64, peerID: Int64, title: String, permissions: GroupPermissions) {
        self.accountID = accountID; self.peerID = peerID; self.title = title; self.permissions = permissions
    }
}
public struct PublishPlan: Codable, Equatable, Identifiable {
    public var id = UUID()
    public let accountID: Int64
    public var draftID: UUID
    public var text: String
    public var destinations: [PublishDestination]
    public var scheduleKind: ScheduleKind = .immediate
    public var scheduledAt: Date?
    public var createdAt = Date()
    public init(accountID: Int64, draftID: UUID, text: String, destinations: [PublishDestination]) {
        self.accountID = accountID; self.draftID = draftID; self.text = text; self.destinations = destinations
    }
    public func validated(now: Date = Date()) throws -> PublishPlan {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 65536,
              !destinations.isEmpty, destinations.count <= 50,
              destinations.allSatisfy({ $0.accountID == accountID }),
              Set(destinations.map(\.peerID)).count == destinations.count,
              destinations.allSatisfy({ GroupAction.post.isAllowed(by: $0.permissions) }) else { throw CRMError.invalid }
        switch scheduleKind {
        case .immediate:
            guard scheduledAt == nil else { throw CRMError.invalid }
        case .serverScheduled, .localQueue:
            guard let scheduledAt, scheduledAt > now.addingTimeInterval(60) else { throw CRMError.invalid }
        }
        return self
    }
    /// One job with one item per destination; idempotency keys are stable so
    /// a re-submit of the same plan cannot double-post.
    public func makeJob(now: Date = Date()) throws -> ToolsJob {
        let plan = try validated(now: now)
        let items = plan.destinations.map { destination in
            ToolsJobItem(targetRef: "peer:\(destination.peerID)",
                         idempotencyKey: "publish-\(plan.id.uuidString)-\(destination.peerID)")
        }
        return ToolsJob(id: plan.id, accountID: plan.accountID, kind: .publish, items: items,
                        idempotencyKey: "publish-\(plan.id.uuidString)", purpose: "publish", now: now)
    }
    public var scheduleNotice: String {
        switch scheduleKind {
        case .immediate: return "immediate"
        case .serverScheduled: return "server"
        case .localQueue: return "local-only"
        }
    }
}
public struct StoryPlan: Codable, Equatable, Identifiable {
    public var id: UUID = UUID()
    public var mediaRefs: [String] = []
    public var accountID: Int64
    public var peerID: Int64?
    public var caption: String = ""
    public var link: String?
    public var durationHours: Int = 24
    public var privacy: String = "contacts"
    public init(accountID: Int64) { self.accountID = accountID }
    public enum Eligibility: Equatable {
        case eligible
        case needsPremium
        case channelNeedsBoostOrRights
        case invalid(String)
    }
    public func eligibility(isPremium: Bool, channelCanPostStories: Bool) -> Eligibility {
        guard caption.utf8.count <= 2048, [6, 12, 24, 48].contains(durationHours),
              ["contacts", "closeFriends", "everyone", "selected"].contains(privacy),
              link.map({ URL(string: $0)?.scheme == "https" }) ?? true else { return .invalid("fields") }
        if peerID != nil {
            return channelCanPostStories ? .eligible : .channelNeedsBoostOrRights
        }
        if durationHours != 24 && !isPremium { return .needsPremium }
        if link != nil && !isPremium { return .needsPremium }
        return .eligible
    }
}
/// Edit/delete guard: only own posts, always with confirmation upstream.
public enum PostEditPolicy {
    public static func canEdit(isOwnMessage: Bool, permissions: GroupPermissions, ageSeconds: Int) -> Bool {
        isOwnMessage && (permissions.canEdit || permissions.isAdmin) && ageSeconds >= 0
    }
    public static func canDelete(isOwnMessage: Bool, permissions: GroupPermissions) -> Bool {
        isOwnMessage || permissions.canDelete
    }
    public static func canForward(protectedContent: Bool, sourceAllowsForward: Bool) -> Bool {
        !protectedContent && sourceAllowsForward
    }
}

public final class StoryPlanStore {
    private static let lock = NSLock()
    private let file: URL
    public let accountID: Int64
    public init(directory: URL, accountID: Int64) {
        self.accountID = accountID
        self.file = directory.appendingPathComponent("story-plans-\(accountID).json")
    }
    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        Self.lock.lock(); defer { Self.lock.unlock() }; return try body()
    }
    private func readPlans() throws -> [StoryPlan] {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: file) }
        catch let e as NSError where e.domain == NSCocoaErrorDomain && (e.code == NSFileNoSuchFileError || e.code == NSFileReadNoSuchFileError) { return [] }
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 1024 * 1024 + 1) ?? Data()
        guard data.count <= 1024 * 1024 else { throw CRMError.tooLarge }
        let plans = try JSONDecoder().decode([StoryPlan].self, from: data)
        guard plans.allSatisfy({ $0.accountID == accountID }) else { throw CRMError.wrongAccount }
        guard plans.count <= 200, Set(plans.map(\.id)).count == plans.count else { throw CRMError.invalid }
        return plans
    }
    private func writePlans(_ plans: [StoryPlan]) throws {
        let data = try JSONEncoder().encode(plans)
        guard data.count <= 1024 * 1024 else { throw CRMError.tooLarge }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }
    private func validate(_ plan: StoryPlan) throws {
        guard plan.accountID == accountID else { throw CRMError.wrongAccount }
        guard plan.caption.utf8.count <= 2048, [6, 12, 24, 48].contains(plan.durationHours),
              ["contacts", "closeFriends", "everyone", "selected"].contains(plan.privacy),
              plan.mediaRefs.count <= 10, plan.mediaRefs.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 1024 && !$0.contains("/") && !$0.contains("\\") }),
              plan.link.map({ URL(string: $0)?.scheme == "https" }) ?? true else { throw CRMError.invalid }
    }
    public func save(_ plan: StoryPlan) throws {
        try validate(plan)
        try locked {
            var plans = try readPlans()
            plans.removeAll { $0.id == plan.id }
            plans.append(plan)
            guard plans.count <= 200 else { throw CRMError.tooLarge }
            try writePlans(plans)
        }
    }
    public func saveReviewed(_ plan: StoryPlan, replacing baseline: StoryPlan?) throws {
        try validate(plan)
        guard baseline.map({ $0.accountID == accountID && $0.id == plan.id }) ?? true else { throw CRMError.wrongAccount }
        try locked {
            var plans = try readPlans()
            let index = plans.firstIndex(where: { $0.id == plan.id })
            if let baseline {
                guard let index, plans[index] == baseline else { throw CRMError.stale }
                plans[index] = plan
            } else {
                guard index == nil else { throw CRMError.duplicate }
                guard plans.count < 200 else { throw CRMError.tooLarge }
                plans.append(plan)
            }
            try writePlans(plans)
        }
    }
    public func load() throws -> [StoryPlan] { try locked { try readPlans() } }
    public func deleteReviewed(_ plan: StoryPlan) throws {
        guard plan.accountID == accountID else { throw CRMError.wrongAccount }
        try locked {
            var plans = try readPlans()
            guard let index = plans.firstIndex(where: { $0.id == plan.id }), plans[index] == plan else { throw CRMError.stale }
            plans.remove(at: index)
            try writePlans(plans)
        }
    }
    public func purgeAccount() throws {
        try locked {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        }
    }
}

public struct PollPlan: Codable, Equatable {
    public var question: String
    public var options: [String]
    public var allowsMultiple: Bool = false
    public init(question: String, options: [String]) { self.question = question; self.options = options }
    public var isValid: Bool {
        !question.trimmingCharacters(in: .whitespaces).isEmpty && question.count <= 300
            && (2...10).contains(options.count)
            && options.allSatisfy { !$0.trimmingCharacters(in: .whitespaces).isEmpty && $0.count <= 100 }
    }
}

public enum AlbumPlan {
    public static func isValid(mediaRefs: [String]) -> Bool {
        (2...10).contains(mediaRefs.count) && mediaRefs.allSatisfy { !$0.isEmpty && !$0.contains("/") }
    }
}
