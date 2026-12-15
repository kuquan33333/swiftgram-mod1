import Foundation

/// Evidence recorded in the local ledger, never proof of delivery or read.
public enum TaskReceiptEvidence: String, Equatable {
    case none, localEnqueue = "local_enqueue", recordedUnverified = "recorded_unverified"

    public init(receipt: String?) {
        let value = receipt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if value.isEmpty { self = .none }
        else if value == "enqueued-local" { self = .localEnqueue }
        else { self = .recordedUnverified }
    }
}

public struct TaskReviewRow {
    public let state: ToolsState
    public let attempt: Int
    public let evidence: TaskReceiptEvidence
    public let errorRecorded: Bool

    public init(state: ToolsState, attempt: Int, receipt: String?, errorRecorded: Bool) {
        self.state = state
        self.attempt = max(0, attempt)
        self.evidence = TaskReceiptEvidence(receipt: receipt)
        self.errorRecorded = errorRecorded
    }
}

public struct TaskReviewReport {
    public let rows: [TaskReviewRow]
    public init(rows: [TaskReviewRow]) { self.rows = rows }

    public func count(state: ToolsState) -> Int { rows.filter { $0.state == state }.count }
    public func count(evidence: TaskReceiptEvidence) -> Int { rows.filter { $0.evidence == evidence }.count }
    public var succeededWithoutRemoteEvidence: Int {
        rows.filter { $0.state == .succeeded && $0.evidence != .recordedUnverified }.count
    }

    /// Fixed ASCII columns and values only. No target identifiers, message
    /// bodies, raw receipts, free-form errors or credentials enter this report.
    public func csv() -> String {
        var lines = ["item,state,attempt,receipt_evidence,error_recorded"]
        lines.reserveCapacity(rows.count + 1)
        for (index, row) in rows.enumerated() {
            lines.append("\(index + 1),\(row.state.rawValue),\(row.attempt),\(row.evidence.rawValue),\(row.errorRecorded ? 1 : 0)")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
