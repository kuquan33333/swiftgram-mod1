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
        let job = try jobs().first { $0.id == id } ?? { throw ToolsStoreError.missing }()
        if job.state == .running {
            // Running jobs pause by cancelling in-flight work first; the
            // worker confirms between items and the job can be retried only
            // from a known failed state, never from unknown.
            _ = try apply(id: id, event: .cancel)
            _ = try apply(id: id, event: .confirmCancelled)
        } else {
            _ = try apply(id: id, event: .pause)
        }
    }
    func cancelJob(id: UUID) throws {
        let job = try jobs().first { $0.id == id } ?? { throw ToolsStoreError.missing }()
        _ = try apply(id: id, event: .cancel)
        if job.state == .running {
            _ = try apply(id: id, event: .confirmCancelled)
        }
    }
}
