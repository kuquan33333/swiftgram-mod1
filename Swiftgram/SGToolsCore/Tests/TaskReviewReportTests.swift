import XCTest
@testable import SGToolsCore

final class TaskReviewReportTests: XCTestCase {
    func testClassifiesLocalAndUnverifiedEvidenceSeparately() {
        let rows = [
            TaskReviewRow(state: .unknown, attempt: 1, receipt: "enqueued-local", errorRecorded: false),
            TaskReviewRow(state: .succeeded, attempt: 1, receipt: nil, errorRecorded: false),
            TaskReviewRow(state: .succeeded, attempt: 2, receipt: "enqueued-local", errorRecorded: false),
            TaskReviewRow(state: .succeeded, attempt: 1, receipt: "private-receipt", errorRecorded: false),
            TaskReviewRow(state: .failed, attempt: 1, receipt: " \n ", errorRecorded: true)
        ]
        let report = TaskReviewReport(rows: rows)
        XCTAssertEqual(report.count(state: .unknown), 1)
        XCTAssertEqual(report.count(state: .succeeded), 3)
        XCTAssertEqual(report.count(evidence: .localEnqueue), 2)
        XCTAssertEqual(report.count(evidence: .recordedUnverified), 1)
        XCTAssertEqual(report.count(evidence: .none), 2)
        XCTAssertEqual(report.succeededWithoutRemoteEvidence, 2)
    }

    func testCSVDoesNotExposeRawReceiptOrInjectFormula() {
        let report = TaskReviewReport(rows: [TaskReviewRow(state: .failed, attempt: -1,
            receipt: "=private-token,\nsecond line", errorRecorded: true)])
        XCTAssertEqual(report.csv(), "item,state,attempt,receipt_evidence,error_recorded\n1,failed,0,recorded_unverified,1\n")
        XCTAssertFalse(report.csv().contains("private-token"))
        XCTAssertEqual(TaskReviewReport(rows: []).csv(), "item,state,attempt,receipt_evidence,error_recorded\n")
    }
}
