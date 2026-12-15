import Foundation

public enum ToolsConsent: String, Codable { case unknown, granted, revoked }
public enum ToolsKind: String, Codable { case campaign, publish, story, invitation, reply }
public enum ToolsBlock: String, Error, Equatable { case disabled, wrongAccount, inactive, capability, permission, consent, review, restricted }

/// Business Suite modules gated independently under one master kill switch.
public enum ToolsModule: String, Codable, CaseIterable {
    case account, proxy, crm, inbox, group, content, story, campaign, bot, ai, automation, task, analytics
}

/// Feature flags. Everything is off by default; the master switch (kill switch)
/// overrides every module so turning it off stops all new background/network work.
public struct ToolsFeatureFlags: Codable, Equatable {
    public var masterEnabled: Bool
    public var enabledModules: Set<ToolsModule>
    public init(masterEnabled: Bool = false, enabledModules: Set<ToolsModule> = []) {
        self.masterEnabled = masterEnabled
        self.enabledModules = enabledModules
    }
    public func isEnabled(_ module: ToolsModule) -> Bool {
        masterEnabled && enabledModules.contains(module)
    }
    /// Immediate emergency stop: master off, module choices preserved for re-enable review.
    public mutating func killSwitch() { masterEnabled = false }
}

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
    public var isTerminal: Bool { self == .cancelled || self == .succeeded || self == .failed }
    public var isActive: Bool { self == .queued || self == .scheduled || self == .running || self == .paused || self == .cancelRequested }
}
public enum ToolsEvent { case validate, enqueue, schedule(Date), start, pause, resume, cancel, confirmCancelled, acknowledge, fail, uncertain, recover, reconcileSucceeded, reconcileFailed, retry }
public enum ToolsStoreError: Error, Equatable { case invalidTransition, notDue, authorizationRequired, duplicate, missing, wrongAccount, invalidSnapshot, unsupportedVersion, full, tooLarge, invalid }

/// One destination/recipient unit inside a job. `targetRef` is an opaque,
/// bounded reference (peer/customer/destination id as text); never message
/// bodies, credentials or contact details.
public struct ToolsJobItem: Codable, Equatable, Identifiable {
    public let id: UUID
    public let targetRef: String
    public private(set) var state: ToolsState
    public let idempotencyKey: String
    public private(set) var remoteReceipt: String?
    public private(set) var attempt: Int
    public private(set) var lastError: String?
    public init(id: UUID = UUID(), targetRef: String, idempotencyKey: String) {
        self.id = id; self.targetRef = targetRef; self.state = .draft
        self.idempotencyKey = idempotencyKey; self.remoteReceipt = nil; self.attempt = 0; self.lastError = nil
    }
    fileprivate func validated() throws -> ToolsJobItem {
        guard !targetRef.isEmpty, targetRef.utf8.count <= 256,
              !idempotencyKey.isEmpty, idempotencyKey.utf8.count <= 256,
              (remoteReceipt?.utf8.count ?? 0) <= 512, (lastError?.utf8.count ?? 0) <= 512,
              attempt >= 0, attempt < 100000 else { throw ToolsStoreError.invalid }
        return self
    }
    mutating func setState(_ value: ToolsState) { state = value }
    mutating func record(receipt: String?, error: String?) {
        if let receipt { remoteReceipt = receipt }
        lastError = error
    }
    mutating func beginAttempt() { attempt += 1 }
}

public struct ToolsJob: Codable, Equatable {
    public let id: UUID
    public let accountID: Int64
    public let kind: ToolsKind
    public private(set) var state: ToolsState
    public private(set) var scheduledAt: Date?
    public private(set) var items: [ToolsJobItem]
    public let idempotencyKey: String
    public private(set) var remoteReceipt: String?
    public private(set) var attempt: Int
    public private(set) var lastError: String?
    public let purpose: String
    public private(set) var revision: Int
    public let createdAt: Date
    public private(set) var updatedAt: Date

    public init(id: UUID = UUID(), accountID: Int64, kind: ToolsKind, items: [ToolsJobItem] = [],
                idempotencyKey: String = "", purpose: String = "", now: Date = Date()) {
        self.id = id; self.accountID = accountID; self.kind = kind; self.state = .draft; self.scheduledAt = nil
        self.items = items
        self.idempotencyKey = idempotencyKey.isEmpty ? id.uuidString : idempotencyKey
        self.remoteReceipt = nil; self.attempt = 0; self.lastError = nil
        self.purpose = purpose; self.revision = 0; self.createdAt = now; self.updatedAt = now
    }

    private enum CodingKeys: String, CodingKey {
        case id, accountID, kind, state, scheduledAt, items, idempotencyKey, remoteReceipt, attempt, lastError, purpose, revision, createdAt, updatedAt
    }
    /// Decodes both the current schema and the Phase 1 v1 job shape
    /// (id/accountID/kind/state/scheduledAt only) without losing the job.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        accountID = try c.decode(Int64.self, forKey: .accountID)
        kind = try c.decode(ToolsKind.self, forKey: .kind)
        state = try c.decode(ToolsState.self, forKey: .state)
        scheduledAt = try c.decodeIfPresent(Date.self, forKey: .scheduledAt)
        items = try c.decodeIfPresent([ToolsJobItem].self, forKey: .items) ?? []
        idempotencyKey = try c.decodeIfPresent(String.self, forKey: .idempotencyKey) ?? id.uuidString
        remoteReceipt = try c.decodeIfPresent(String.self, forKey: .remoteReceipt)
        attempt = try c.decodeIfPresent(Int.self, forKey: .attempt) ?? 0
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        purpose = try c.decodeIfPresent(String.self, forKey: .purpose) ?? ""
        revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 0
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }

    fileprivate func validated() throws -> ToolsJob {
        guard !idempotencyKey.isEmpty, idempotencyKey.utf8.count <= 256,
              purpose.utf8.count <= 256, (remoteReceipt?.utf8.count ?? 0) <= 512,
              (lastError?.utf8.count ?? 0) <= 512, attempt >= 0, attempt < 100000,
              revision >= 0, revision < Int.max, items.count <= 10000,
              Set(items.map(\.id)).count == items.count,
              Set(items.map(\.idempotencyKey)).count == items.count,
              state != .scheduled || scheduledAt != nil else { throw ToolsStoreError.invalid }
        for item in items { _ = try item.validated() }
        return self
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
            attempt += 1
            state = .running
        case (.queued, .pause), (.scheduled, .pause), (.running, .pause): state = .paused
        case (.paused, .resume): state = scheduledAt == nil ? .queued : .scheduled
        case (.draft, .cancel), (.validated, .cancel), (.queued, .cancel), (.scheduled, .cancel), (.paused, .cancel):
            if items.contains(where: { $0.state == .running || $0.state == .cancelRequested }) {
                state = .cancelRequested
            } else {
                cancelUnissuedItems()
                state = items.contains(where: { $0.state == .unknown }) ? .unknown : .cancelled
            }
        case (.running, .cancel): state = .cancelRequested
        case (.cancelRequested, .confirmCancelled):
            guard !items.contains(where: { $0.state == .running || $0.state == .cancelRequested }) else {
                throw ToolsStoreError.invalidTransition
            }
            cancelUnissuedItems()
            state = items.contains(where: { $0.state == .unknown }) ? .unknown : .cancelled
        case (.running, .acknowledge), (.cancelRequested, .acknowledge), (.unknown, .reconcileSucceeded): state = .succeeded
        case (.running, .fail), (.cancelRequested, .fail), (.unknown, .reconcileFailed): state = .failed
        case (.running, .uncertain), (.cancelRequested, .uncertain), (.running, .recover), (.cancelRequested, .recover): state = .unknown
        case (.failed, .retry):
            // Retry is only for a known failure of an idempotent operation,
            // re-authorized at execution time. Unknown results never retry.
            guard !idempotencyKey.isEmpty else { throw ToolsStoreError.invalidTransition }
            scheduledAt = nil
            state = .queued
        default: throw ToolsStoreError.invalidTransition
        }
        revision += 1
        updatedAt = now
    }

    mutating func recordReceipt(_ receipt: String, succeeded: Bool, error: String? = nil, now: Date = Date()) throws {
        guard state == .running || state == .cancelRequested || state == .unknown else { throw ToolsStoreError.invalidTransition }
        guard !receipt.isEmpty, receipt.utf8.count <= 512, (error?.utf8.count ?? 0) <= 512 else { throw ToolsStoreError.invalid }
        remoteReceipt = receipt
        lastError = succeeded ? nil : error
        state = succeeded ? .succeeded : .failed
        revision += 1
        updatedAt = now
    }

    mutating func updateItem(id: UUID, state: ToolsState, receipt: String? = nil, error: String? = nil, now: Date = Date()) throws {
        guard let index = items.firstIndex(where: { $0.id == id }) else { throw ToolsStoreError.missing }
        let current = items[index].state
        // An item with an unknown remote outcome can only be reconciled to a
        // terminal state, never silently re-queued.
        if current == .unknown && !(state == .succeeded || state == .failed) {
            throw ToolsStoreError.invalidTransition
        }
        if current.isTerminal && state != current { throw ToolsStoreError.invalidTransition }
        if state == .running {
            guard self.state == .running, current == .draft || current == .queued else {
                throw ToolsStoreError.invalidTransition
            }
            // Only one in-flight item per job; callbacks cannot start a
            // second transport after pause/cancel or after a duplicate start.
            guard !items.contains(where: { $0.state == .running || $0.state == .cancelRequested }) else {
                throw ToolsStoreError.invalidTransition
            }
            items[index].beginAttempt()
        }
        items[index].setState(state)
        items[index].record(receipt: receipt, error: error)
        _ = try items[index].validated()
        revision += 1
        updatedAt = now
    }

    private mutating func cancelUnissuedItems() {
        for index in items.indices {
            switch items[index].state {
            case .draft, .validated, .queued, .scheduled, .paused:
                items[index].setState(.cancelled)
            default: break
            }
        }
    }

    /// Local transport has stopped (or its owner disappeared). This does
    /// not claim that a remote operation was cancelled. Retain uncertain
    /// outcomes and do not leave unsent work eligible to restart.
    mutating func quiesce(now: Date) throws {
        let wasInFlight = state == .running || state == .cancelRequested ||
            items.contains(where: { $0.state == .running || $0.state == .cancelRequested })
        recoverItems()
        cancelUnissuedItems()
        state = wasInFlight || items.contains(where: { $0.state == .unknown }) ? .unknown : .cancelled
        revision += 1
        updatedAt = now
    }

    mutating func recoverItems() {
        for index in items.indices where items[index].state == .running || items[index].state == .cancelRequested {
            items[index].setState(.unknown)
        }
    }
}

/// Account-scoped, bounded, single-process job ledger. Metadata only: no
/// message bodies, contact data or credentials. Not a multi-process/NSE store.
public final class ToolsLedger {
    private struct Snapshot: Codable { var version: Int; var accountID: Int64; var jobs: [ToolsJob] }
    private static let lock = NSLock()
    private let file: URL
    public let accountID: Int64
    public static let maximumJobs = 10000
    public static let maximumBytes = 8 * 1024 * 1024
    public static let currentVersion = 2
    public init(directory: URL, accountID: Int64) {
        self.accountID = accountID
        self.file = directory.appendingPathComponent("account-\(accountID).json", isDirectory: false)
    }
    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        Self.lock.lock(); defer { Self.lock.unlock() }; return try body()
    }
    private func load() throws -> Snapshot {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: file) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && (error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError) {
            return Snapshot(version: Self.currentVersion, accountID: accountID, jobs: [])
        }
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.maximumBytes + 1) ?? Data()
        guard data.count <= Self.maximumBytes else { throw ToolsStoreError.tooLarge }
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
        // v1 snapshots migrate in memory and are written back as v2 on the
        // next mutation; the old file is never deleted to upgrade.
        guard snapshot.version == 1 || snapshot.version == Self.currentVersion else { throw ToolsStoreError.unsupportedVersion }
        guard snapshot.accountID == accountID else { throw ToolsStoreError.wrongAccount }
        guard snapshot.jobs.count <= Self.maximumJobs, Set(snapshot.jobs.map(\.id)).count == snapshot.jobs.count,
              Set(snapshot.jobs.map(\.idempotencyKey)).count == snapshot.jobs.count,
              snapshot.jobs.allSatisfy({ $0.accountID == accountID }) else { throw ToolsStoreError.invalidSnapshot }
        for job in snapshot.jobs { _ = try job.validated() }
        return Snapshot(version: Self.currentVersion, accountID: snapshot.accountID, jobs: snapshot.jobs)
    }
    private func save(_ snapshot: Snapshot) throws {
        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= Self.maximumBytes else { throw ToolsStoreError.tooLarge }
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
            _ = try job.validated()
            var snapshot = try load()
            guard !snapshot.jobs.contains(where: { $0.id == job.id || $0.idempotencyKey == job.idempotencyKey }) else { throw ToolsStoreError.duplicate }
            guard snapshot.jobs.count < Self.maximumJobs else { throw ToolsStoreError.full }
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
    /// Explicit user-reviewed local stop. The revision check and state change
    /// share the ledger lock; never target a different or newer job silently.
    @discardableResult public func stopReviewedJob(id: UUID, revision: Int, pause: Bool, now: Date = Date()) throws -> ToolsJob {
        try locked {
            var snapshot = try load()
            guard let index = snapshot.jobs.firstIndex(where: { $0.id == id }) else { throw ToolsStoreError.missing }
            guard snapshot.jobs[index].revision == revision else { throw ToolsStoreError.invalidTransition }
            let state = snapshot.jobs[index].state
            if pause {
                guard state == .queued || state == .scheduled || state == .running else { throw ToolsStoreError.invalidTransition }
                try snapshot.jobs[index].apply(.pause, now: now)
            } else {
                guard state == .queued || state == .scheduled || state == .running || state == .paused else { throw ToolsStoreError.invalidTransition }
                try snapshot.jobs[index].apply(.cancel, now: now)
                // An in-flight operation remains cancelRequested until its owner
                // confirms it stopped. Never assert remote cancellation here.
            }
            try save(snapshot)
            return snapshot.jobs[index]
        }
    }
    /// Record a verified remote outcome. The only way out of `unknown`
    /// besides reconcile events; stores the receipt for audit/dedupe.
    @discardableResult public func recordReceipt(id: UUID, receipt: String, succeeded: Bool, error: String? = nil, now: Date = Date()) throws -> ToolsJob {
        try locked {
            var snapshot = try load()
            guard let index = snapshot.jobs.firstIndex(where: { $0.id == id }) else { throw ToolsStoreError.missing }
            try snapshot.jobs[index].recordReceipt(receipt, succeeded: succeeded, error: error, now: now)
            try save(snapshot); return snapshot.jobs[index]
        }
    }
    @discardableResult public func updateItem(jobID: UUID, itemID: UUID, state: ToolsState, receipt: String? = nil, error: String? = nil, now: Date = Date()) throws -> ToolsJob {
        try locked {
            var snapshot = try load()
            guard let index = snapshot.jobs.firstIndex(where: { $0.id == jobID }) else { throw ToolsStoreError.missing }
            try snapshot.jobs[index].updateItem(id: itemID, state: state, receipt: receipt, error: error, now: now)
            try save(snapshot); return snapshot.jobs[index]
        }
    }
    /// Atomic cancellation confirmation. False means the transport still
    /// has an unresolved in-flight item; the worker must stop and reconcile.
    @discardableResult public func confirmCancellation(id: UUID, now: Date = Date()) throws -> Bool {
        try locked {
            var snapshot = try load()
            guard let index = snapshot.jobs.firstIndex(where: { $0.id == id }) else { throw ToolsStoreError.missing }
            guard snapshot.jobs[index].state == .cancelRequested else { return false }
            guard !snapshot.jobs[index].items.contains(where: { $0.state == .running || $0.state == .cancelRequested }) else { return false }
            try snapshot.jobs[index].apply(.confirmCancelled, now: now)
            try save(snapshot)
            return true
        }
    }

    /// Call only after the account's local execution owner has stopped.
    /// Preserve a durable record of uncertainty instead of retrying work.
    @discardableResult public func quiesceAccount(now: Date = Date()) throws -> Int {
        try locked {
            var snapshot = try load()
            var count = 0
            for index in snapshot.jobs.indices {
                let job = snapshot.jobs[index]
                guard job.state.isActive || job.state == .draft || job.state == .validated else { continue }
                try snapshot.jobs[index].quiesce(now: now)
                count += 1
            }
            if count > 0 { try save(snapshot) }
            return count
        }
    }

    /// Crash/network recovery: anything that was running becomes `unknown`
    /// (job and items) and must be reconciled, never auto-retried.
    public func recoverInterrupted() throws {
        try locked {
            var snapshot = try load()
            var changed = false
            for index in snapshot.jobs.indices {
                let job = snapshot.jobs[index]
                if job.state == .running || job.state == .cancelRequested {
                    snapshot.jobs[index].recoverItems()
                    try snapshot.jobs[index].apply(.recover)
                    changed = true
                } else if job.state == .paused && job.items.contains(where: { $0.state == .running || $0.state == .cancelRequested }) {
                    try snapshot.jobs[index].quiesce(now: Date())
                    changed = true
                }
            }
            if changed { try save(snapshot) }
        }
    }
    /// Retention: prune terminal jobs last updated before `cutoff`.
    /// Unknown/active jobs are never pruned. Returns the removed count.
    @discardableResult public func pruneTerminal(before cutoff: Date) throws -> Int {
        try locked {
            var snapshot = try load()
            let before = snapshot.jobs.count
            snapshot.jobs.removeAll { $0.state.isTerminal && $0.updatedAt < cutoff }
            let removed = before - snapshot.jobs.count
            if removed > 0 { try save(snapshot) }
            return removed
        }
    }
    /// Logout/account removal: delete this account's ledger file only.
    public func purgeAccount() throws {
        try locked {
            if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
        }
    }
    public func summary() throws -> [ToolsState: Int] {
        try locked {
            var counts: [ToolsState: Int] = [:]
            for job in try load().jobs { counts[job.state, default: 0] += 1 }
            return counts
        }
    }
}
