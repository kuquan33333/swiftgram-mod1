import Foundation

/// Foreground worker coordination (CMP-01, JOB-01). The UI layer performs
/// the native send for one item at a time and records the receipt here.
/// A Telegram restriction stops the whole campaign; nothing rotates
/// accounts or proxies to evade it.
public enum WorkerStop: Equatable {
    case completed
    case paused
    case cancelled
    case restriction(String)
    case consentRevoked
}
public struct CampaignWorker {
    public var pauseRequested = false
    public var cancelRequested = false
    public init() {}
    public static func isRestriction(errorText: String) -> Bool {
        let folded = errorText.lowercased()
        return ["flood", "peer_flood", "too many requests", "rate limit", "restricted", "spam", "429"]
            .contains { folded.contains($0) }
    }
    /// Next pending item, or the reason the worker must stop.
    public func nextItem(job: ToolsJob) -> (item: ToolsJobItem?, stop: WorkerStop?) {
        if cancelRequested || job.state == .cancelRequested || job.state == .cancelled {
            return (nil, .cancelled)
        }
        if pauseRequested || job.state == .paused {
            return (nil, .paused)
        }
        guard job.state == .running else { return (nil, .paused) }
        if let item = job.items.first(where: { $0.state == .draft || $0.state == .queued }) {
            return (item, nil)
        }
        return (nil, .completed)
    }
}
public extension ToolsLedger {
    /// Full authorized start sequence: draft -> validated -> queued -> running.
    @discardableResult
    func startJob(id: UUID, authorization: ToolsAuthorization) throws -> ToolsJob {
        var job = try jobs().first { $0.id == id } ?? { throw ToolsStoreError.missing }()
        if job.state == .draft { job = try apply(id: id, event: .validate) }
        if job.state == .validated { job = try apply(id: id, event: .enqueue) }
        if job.state == .paused { job = try apply(id: id, event: .resume) }
        if job.state == .queued || job.state == .scheduled {
            job = try apply(id: id, event: .start, authorization: authorization)
        }
        return job
    }
    func pauseJob(id: UUID) throws {
        _ = try apply(id: id, event: .pause)
    }
    /// Phase 1: request cancellation only. Running jobs stay in
    /// cancelRequested until the worker reconciles in-flight items;
    /// never confirm cancelled while remote outcome is unknown.
    func cancelJob(id: UUID) throws {
        _ = try jobs().first { $0.id == id } ?? { throw ToolsStoreError.missing }()
        _ = try apply(id: id, event: .cancel)
    }
    /// Phase 2: worker confirms after stopping new work. Unknown
    /// items keep the job unknown instead of cancelled.
    func confirmCancelJob(id: UUID) throws {
        var job = try jobs().first { $0.id == id } ?? { throw ToolsStoreError.missing }()
        guard job.state == .cancelRequested else { return }
        // In-flight items must be reconciled first; do not confirm yet.
        if job.items.contains(where: { $0.state == .running || $0.state == .cancelRequested }) { return }
        for item in job.items where item.state == .queued || item.state == .scheduled || item.state == .paused || item.state == .draft || item.state == .validated {
            job = try updateItem(jobID: id, itemID: item.id, state: .cancelled)
        }
        if job.items.contains(where: { $0.state == .unknown }) {
            _ = try apply(id: id, event: .uncertain)
        } else {
            _ = try apply(id: id, event: .confirmCancelled)
        }
    }
}

/// Honest send outcome: local enqueue is NOT server acceptance.
public enum SendOutcome: Equatable {
    case enqueuedLocally          // pending confirmation -> item unknown
    case serverAccepted(receipt: String)
    case failed(error: String)
    case restriction(error: String)
}
public extension ToolsLedger {
    func recordSendOutcome(jobID: UUID, itemID: UUID, outcome: SendOutcome) throws {
        switch outcome {
        case .enqueuedLocally:
            _ = try updateItem(jobID: jobID, itemID: itemID, state: .unknown, receipt: "enqueued-local")
        case .serverAccepted(let receipt):
            _ = try updateItem(jobID: jobID, itemID: itemID, state: .succeeded, receipt: receipt)
        case .failed(let error), .restriction(let error):
            _ = try updateItem(jobID: jobID, itemID: itemID, state: .failed, error: error)
        }
    }
    /// Aggregate: succeeded only when every item succeeded; unknown wins
    /// over failed so nothing is silently retried or reported sent.
    @discardableResult
    func finalizeJob(id: UUID) throws -> ToolsJob {
        let job = try jobs().first { $0.id == id } ?? { throw ToolsStoreError.missing }()
        guard job.state == .running || job.state == .cancelRequested else { return job }
        if job.items.contains(where: { $0.state == .unknown }) {
            return try apply(id: id, event: .uncertain)
        }
        if job.items.contains(where: { !$0.state.isTerminal }) { return job }
        if job.items.allSatisfy({ $0.state == .succeeded }) {
            return try apply(id: id, event: .acknowledge)
        }
        return try apply(id: id, event: .fail)
    }
}
/// Authorization derived from real policy inputs, never hardcoded true.
public struct AuthorizationPolicy {
    public var flags: ToolsFeatureFlags
    public var module: ToolsModule
    public var accountID: Int64
    public var isPrimaryAccount: Bool
    public var previewConfirmed: Bool
    public var consentGranted: Bool
    public var restricted: Bool
    public init(flags: ToolsFeatureFlags, module: ToolsModule, accountID: Int64,
                isPrimaryAccount: Bool, previewConfirmed: Bool, consentGranted: Bool, restricted: Bool) {
        self.flags = flags; self.module = module; self.accountID = accountID
        self.isPrimaryAccount = isPrimaryAccount; self.previewConfirmed = previewConfirmed
        self.consentGranted = consentGranted; self.restricted = restricted
    }
    public func authorization(kind: ToolsKind) -> ToolsAuthorization {
        ToolsAuthorization(enabled: flags.isEnabled(module), accountID: accountID,
                           active: isPrimaryAccount, capable: true,
                           permitted: flags.isEnabled(module),
                           consent: consentGranted ? .granted : .unknown,
                           reviewed: previewConfirmed, restricted: restricted)
    }
}
