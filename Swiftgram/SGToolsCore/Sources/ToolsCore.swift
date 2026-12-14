import Foundation

public enum ToolsConsent: String, Codable { case unknown, granted, revoked }
public enum ToolsKind: String, Codable { case campaign, publish, story, invitation, reply }
public enum ToolsBlock: String, Error, Equatable { case disabled, wrongAccount, inactive, capability, permission, consent, review, restricted }
public struct ToolsAuthorization {
    public let enabled: Bool
    public let accountID: Int64
    public let active: Bool
    public let capable: Bool
    public let permitted: Bool
    public let consent: ToolsConsent
    public let reviewed: Bool
    public let restricted: Bool
    public init(enabled: Bool, accountID: Int64, active: Bool, capable: Bool, permitted: Bool, consent: ToolsConsent, reviewed: Bool, restricted: Bool) {
        self.enabled = enabled; self.accountID = accountID; self.active = active; self.capable = capable; self.permitted = permitted; self.consent = consent; self.reviewed = reviewed; self.restricted = restricted
    }
    public func check(accountID: Int64, kind: ToolsKind) throws {
        guard enabled else { throw ToolsBlock.disabled }
        guard self.accountID == accountID else { throw ToolsBlock.wrongAccount }
        guard active else { throw ToolsBlock.inactive }
        guard capable else { throw ToolsBlock.capability }
        guard permitted else { throw ToolsBlock.permission }
        if kind == .campaign || kind == .invitation || kind == .reply {
            guard consent == .granted else { throw ToolsBlock.consent }
        }
        guard reviewed else { throw ToolsBlock.review }
        guard !restricted else { throw ToolsBlock.restricted }
    }
}
public enum ToolsState: String, Codable, CaseIterable {
    case draft, validated, queued, scheduled, running, paused, cancelRequested, cancelled, succeeded, failed, unknown
}
public enum ToolsEvent { case validate, enqueue, schedule(Date), start, pause, resume, cancel, confirmCancelled, acknowledge, fail, uncertain, recover, reconcileSucceeded, reconcileFailed }
public enum ToolsStoreError: Error, Equatable { case invalidTransition, notDue, authorizationRequired, duplicate, missing, wrongAccount, invalidSnapshot, unsupportedVersion, full }
public struct ToolsJob: Codable, Equatable {
    public let id: UUID
    public let accountID: Int64
    public let kind: ToolsKind
    public private(set) var state: ToolsState
    public private(set) var scheduledAt: Date?
    public init(id: UUID = UUID(), accountID: Int64, kind: ToolsKind) {
        self.id = id; self.accountID = accountID; self.kind = kind; self.state = .draft; self.scheduledAt = nil
    }
    public mutating func apply(_ event: ToolsEvent, now: Date = Date(), authorization: ToolsAuthorization? = nil) throws {
        switch (state, event) {
        case (.draft, .validate): state = .validated
        case (.validated, .enqueue): state = .queued
        case (.validated, .schedule(let date)):
            guard date.timeIntervalSinceReferenceDate.isFinite, date > now else { throw ToolsStoreError.notDue }
            scheduledAt = date; state = .scheduled
        case (.queued, .start), (.scheduled, .start):
            if let scheduledAt, now < scheduledAt { throw ToolsStoreError.notDue }
            guard let authorization else { throw ToolsStoreError.authorizationRequired }
            try authorization.check(accountID: accountID, kind: kind)
            state = .running
        case (.queued, .pause), (.scheduled, .pause): state = .paused
        case (.paused, .resume): state = scheduledAt == nil ? .queued : .scheduled
        case (.draft, .cancel), (.validated, .cancel), (.queued, .cancel), (.scheduled, .cancel), (.paused, .cancel): state = .cancelled
        case (.running, .cancel): state = .cancelRequested
        case (.cancelRequested, .confirmCancelled): state = .cancelled
        case (.running, .acknowledge), (.cancelRequested, .acknowledge), (.unknown, .reconcileSucceeded): state = .succeeded
        case (.running, .fail), (.cancelRequested, .fail), (.unknown, .reconcileFailed): state = .failed
        case (.running, .uncertain), (.cancelRequested, .uncertain), (.running, .recover), (.cancelRequested, .recover): state = .unknown
        default: throw ToolsStoreError.invalidTransition
        }
    }
}

// Phase 1: metadata only. No message bodies, contact data or credentials. One app process only.
public final class ToolsLedger {
    private struct Snapshot: Codable { var version = 1; var accountID: Int64; var jobs: [ToolsJob] }
    private static let lock = NSLock()
    private let file: URL
    public let accountID: Int64
    private let limit = 10000
    public init(directory: URL, accountID: Int64) {
        self.accountID = accountID
        self.file = directory.appendingPathComponent("account-\(accountID).json", isDirectory: false)
    }
    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        Self.lock.lock(); defer { Self.lock.unlock() }; return try body()
    }
    private func load() throws -> Snapshot {
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return Snapshot(accountID: accountID, jobs: [])
        }
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
        guard snapshot.version == 1 else { throw ToolsStoreError.unsupportedVersion }
        guard snapshot.accountID == accountID else { throw ToolsStoreError.wrongAccount }
        guard snapshot.jobs.count <= limit, Set(snapshot.jobs.map(\.id)).count == snapshot.jobs.count,
              snapshot.jobs.allSatisfy({ $0.accountID == accountID && ($0.state != .scheduled || $0.scheduledAt != nil) }) else { throw ToolsStoreError.invalidSnapshot }
        return snapshot
    }
    private func save(_ snapshot: Snapshot) throws {
        let data = try JSONEncoder().encode(snapshot)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }
    public func jobs() throws -> [ToolsJob] { try locked { try load().jobs } }
    public func insert(_ job: ToolsJob) throws {
        try locked {
            guard job.accountID == accountID else { throw ToolsStoreError.wrongAccount }
            guard job.state == .draft else { throw ToolsStoreError.invalidTransition }
            var snapshot = try load()
            guard !snapshot.jobs.contains(where: { $0.id == job.id }) else { throw ToolsStoreError.duplicate }
            guard snapshot.jobs.count < limit else { throw ToolsStoreError.full }
            snapshot.jobs.append(job); try save(snapshot)
        }
    }
    @discardableResult public func apply(id: UUID, event: ToolsEvent, now: Date = Date(), authorization: ToolsAuthorization? = nil) throws -> ToolsJob {
        try locked {
            var snapshot = try load()
            guard let index = snapshot.jobs.firstIndex(where: { $0.id == id }) else { throw ToolsStoreError.missing }
            try snapshot.jobs[index].apply(event, now: now, authorization: authorization)
            try save(snapshot); return snapshot.jobs[index]
        }
    }
    public func recoverInterrupted() throws {
        try locked {
            var snapshot = try load()
            var changed = false
            for index in snapshot.jobs.indices where snapshot.jobs[index].state == .running || snapshot.jobs[index].state == .cancelRequested {
                try snapshot.jobs[index].apply(.recover); changed = true
            }
            if changed { try save(snapshot) }
        }
    }
}
