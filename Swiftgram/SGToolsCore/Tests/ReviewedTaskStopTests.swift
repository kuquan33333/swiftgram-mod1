import Foundation
import XCTest
@testable import SGToolsCore

final class ReviewedTaskStopTests: XCTestCase {
    private func withLedger(_ body: (ToolsLedger) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(ToolsLedger(directory: directory, accountID: 1))
    }

    private func queued(_ ledger: ToolsLedger) throws -> ToolsJob {
        let job = ToolsJob(accountID: 1, kind: .publish)
        try ledger.insert(job)
        _ = try ledger.apply(id: job.id, event: .validate)
        return try ledger.apply(id: job.id, event: .enqueue)
    }

    func testOnlyReviewedJobIsPausedAndStaleReviewRejected() throws {
        try withLedger { ledger in
            let selected = try queued(ledger)
            let other = try queued(ledger)
            let paused = try ledger.stopReviewedJob(id: selected.id, revision: selected.revision, pause: true)
            XCTAssertEqual(paused.state, .paused)
            XCTAssertThrowsError(try ledger.stopReviewedJob(id: selected.id, revision: selected.revision, pause: false))
            XCTAssertEqual(try ledger.jobs().first(where: { $0.id == other.id }), other)
            XCTAssertEqual(try ledger.jobs().first(where: { $0.id == selected.id }), paused)
            let cancelled = try ledger.stopReviewedJob(id: paused.id, revision: paused.revision, pause: false)
            XCTAssertEqual(cancelled.state, .cancelled)
            XCTAssertThrowsError(try ledger.stopReviewedJob(id: cancelled.id, revision: cancelled.revision, pause: false))
        }
    }

    func testRunningCancelIsNotRemoteAcknowledgement() throws {
        try withLedger { ledger in
            let job = try queued(ledger)
            let authorization = ToolsAuthorization(enabled: true, accountID: 1, active: true, capable: true,
                permitted: true, consent: .unknown, reviewed: true, restricted: false)
            let running = try ledger.apply(id: job.id, event: .start, authorization: authorization)
            let stopped = try ledger.stopReviewedJob(id: running.id, revision: running.revision, pause: false)
            XCTAssertEqual(stopped.state, .cancelRequested)
            XCTAssertNil(stopped.remoteReceipt)
        }
    }

    func testUnknownAndMissingJobsCannotBeStoppedOrRetried() throws {
        try withLedger { ledger in
            let job = try queued(ledger)
            let authorization = ToolsAuthorization(enabled: true, accountID: 1, active: true, capable: true,
                permitted: true, consent: .unknown, reviewed: true, restricted: false)
            _ = try ledger.apply(id: job.id, event: .start, authorization: authorization)
            let uncertain = try ledger.apply(id: job.id, event: .uncertain)
            XCTAssertThrowsError(try ledger.stopReviewedJob(id: uncertain.id, revision: uncertain.revision, pause: false))
            XCTAssertThrowsError(try ledger.stopReviewedJob(id: UUID(), revision: 0, pause: true))
            XCTAssertEqual(try ledger.jobs().first, uncertain)
        }
    }
}
