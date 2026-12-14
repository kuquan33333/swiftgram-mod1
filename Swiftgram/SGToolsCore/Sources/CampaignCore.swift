import Foundation

/// Campaign, Task Center & Analytics core (Phase 7).
/// Campaigns only ever target customers with granted consent for the purpose,
/// rechecked at execution time. Restrictions stop the campaign; accounts and
/// proxies are never rotated to evade limits.
public struct Campaign: Codable, Equatable, Identifiable {
    public var id = UUID()
    public let accountID: Int64
    public var name: String
    public var purpose: String
    public var template: String
    public var customerIDs: [UUID]
    public var scheduledAt: Date?
    public var createdAt = Date()
    public init(accountID: Int64, name: String, purpose: String, template: String, customerIDs: [UUID]) {
        self.accountID = accountID; self.name = name; self.purpose = purpose
        self.template = template; self.customerIDs = customerIDs
    }
    public func validated() throws -> Campaign {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty, name.utf8.count <= 256,
              !purpose.trimmingCharacters(in: .whitespaces).isEmpty, purpose.utf8.count <= 128,
              !template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, template.utf8.count <= 8192,
              !customerIDs.isEmpty, customerIDs.count <= 5000,
              Set(customerIDs).count == customerIDs.count else { throw CRMError.invalid }
        return self
    }
    public struct Eligibility: Equatable {
        public let eligible: [CRMCustomer]
        public let skippedNoConsent: Int
        public let skippedMissing: Int
        public let skippedNoPeer: Int
    }
    /// Rechecks consent against the live customer records.
    public func eligibility(customers: [CRMCustomer], at date: Date = Date()) -> Eligibility {
        let byID = Dictionary(uniqueKeysWithValues: customers.map { ($0.id, $0) })
        var eligible: [CRMCustomer] = []
        var noConsent = 0, missing = 0, noPeer = 0
        for id in customerIDs {
            guard let customer = byID[id], customer.accountID == accountID else { missing += 1; continue }
            guard customer.consent[purpose]?.isGranted(at: date) == true else { noConsent += 1; continue }
            guard customer.peerID != nil else { noPeer += 1; continue }
            eligible.append(customer)
        }
        return Eligibility(eligible: eligible, skippedNoConsent: noConsent, skippedMissing: missing, skippedNoPeer: noPeer)
    }
    public func rendered(for customer: CRMCustomer) -> String {
        template.replacingOccurrences(of: "{name}", with: customer.name)
    }
    public func makeJob(customers: [CRMCustomer], at date: Date = Date()) throws -> ToolsJob {
        _ = try validated()
        let eligible = eligibility(customers: customers, at: date).eligible
        guard !eligible.isEmpty else { throw CRMError.invalid }
        let items = eligible.map { customer in
            ToolsJobItem(targetRef: "customer:\(customer.id.uuidString)",
                         idempotencyKey: "campaign-\(id.uuidString)-\(customer.id.uuidString)")
        }
        return ToolsJob(id: id, accountID: accountID, kind: .campaign, items: items,
                        idempotencyKey: "campaign-\(id.uuidString)", purpose: purpose, now: date)
    }
}
public enum CampaignStopReason: String, Codable {
    case userPaused, userCancelled, telegramRestriction, consentRevoked, completed, failed
}
public struct CampaignProgress: Equatable {
    public let total: Int
    public let succeeded: Int
    public let failed: Int
    public let unknown: Int
    public let pending: Int
    public static func from(job: ToolsJob) -> CampaignProgress {
        CampaignProgress(
            total: job.items.count,
            succeeded: job.items.filter { $0.state == .succeeded }.count,
            failed: job.items.filter { $0.state == .failed }.count,
            unknown: job.items.filter { $0.state == .unknown }.count,
            pending: job.items.filter { ![.succeeded, .failed, .unknown, .cancelled].contains($0.state) }.count)
    }
}

/// Task Center presentation model over the job engine.
public struct TaskCenterRow: Equatable, Identifiable {
    public let id: UUID
    public let title: String
    public let state: ToolsState
    public let itemSummary: String
    public let canPause: Bool
    public let canResume: Bool
    public let canCancel: Bool
    public let canRetry: Bool
    public let needsReconciliation: Bool
    public static func from(job: ToolsJob) -> TaskCenterRow {
        let progress = CampaignProgress.from(job: job)
        return TaskCenterRow(
            id: job.id,
            title: job.purpose.isEmpty ? job.kind.rawValue : job.purpose,
            state: job.state,
            itemSummary: "\(progress.succeeded)/\(progress.total)",
            canPause: job.state == .running || job.state == .queued,
            canResume: job.state == .paused,
            canCancel: ![.succeeded, .failed, .cancelled, .unknown].contains(job.state),
            canRetry: job.state == .failed,
            needsReconciliation: job.state == .unknown || progress.unknown > 0)
    }
}

/// Analytics from real recorded outcomes only. Accepted, sent, read and
/// replied are distinct; unknown is never counted as success.
public struct AnalyticsSummary: Equatable {
    public let jobs: Int
    public let items: Int
    public let succeeded: Int
    public let failed: Int
    public let unknown: Int
    public let cancelled: Int
    public var successRateKnown: Double? {
        let known = succeeded + failed
        return known == 0 ? nil : Double(succeeded) / Double(known)
    }
    public static func from(jobs: [ToolsJob]) -> AnalyticsSummary {
        let items = jobs.flatMap(\.items)
        return AnalyticsSummary(
            jobs: jobs.count, items: items.count,
            succeeded: items.filter { $0.state == .succeeded }.count,
            failed: items.filter { $0.state == .failed }.count,
            unknown: items.filter { $0.state == .unknown }.count,
            cancelled: items.filter { $0.state == .cancelled }.count)
    }
    public func csv() -> String {
        var lines = ["metric,value",
                     "jobs,\(jobs)", "items,\(items)", "succeeded,\(succeeded)",
                     "failed,\(failed)", "unknown,\(unknown)", "cancelled,\(cancelled)"]
        if let rate = successRateKnown { lines.append("success_rate_known,\(String(format: "%.4f", rate))") }
        return lines.joined(separator: "\r\n") + "\r\n"
    }
}
public struct ReplyRate: Equatable {
    public let sent: Int
    public let replied: Int
    public var rate: Double? { sent == 0 ? nil : Double(replied) / Double(sent) }
    public init(sent: Int, replied: Int) { self.sent = sent; self.replied = max(0, min(replied, sent)) }
}
