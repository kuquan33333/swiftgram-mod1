import Foundation
import XCTest
@testable import SGToolsCore

final class AccountQuiescenceTests: XCTestCase {
    private func auth(_ accountID: Int64) -> ToolsAuthorization {
        ToolsAuthorization(enabled: true, accountID: accountID, active: true, capable: true,
                           permitted: true, consent: .granted, reviewed: true, restricted: false)
    }
    func testPausedCancelKeepsUncertainTransport() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = ToolsLedger(directory: dir, accountID: 1)
        let first = ToolsJobItem(targetRef: "one", idempotencyKey: "one")
        let second = ToolsJobItem(targetRef: "two", idempotencyKey: "two")
        let job = ToolsJob(accountID: 1, kind: .campaign, items: [first, second])
        try ledger.insert(job)
        _ = try ledger.startJob(id: job.id, authorization: auth(1))
        _ = try ledger.updateItem(jobID: job.id, itemID: first.id, state: .running)
        XCTAssertThrowsError(try ledger.updateItem(jobID: job.id, itemID: second.id, state: .running))
        try ledger.pauseJob(id: job.id)
        XCTAssertThrowsError(try ledger.updateItem(jobID: job.id, itemID: second.id, state: .running))
        try ledger.cancelJob(id: job.id)
        XCTAssertFalse(try ledger.confirmCancellation(id: job.id))
        XCTAssertThrowsError(try ledger.apply(id: job.id, event: .confirmCancelled))
        try ledger.recordSendOutcome(jobID: job.id, itemID: first.id, outcome: .enqueuedLocally)
        XCTAssertTrue(try ledger.confirmCancellation(id: job.id))
        let result = try XCTUnwrap(try ledger.jobs().first)
        XCTAssertEqual(result.state, .unknown)
        XCTAssertEqual(result.items.map(\.state), [.unknown, .cancelled])
    }
    func testQuiescenceIsAccountScopedAndIdempotent() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = ToolsLedger(directory: dir, accountID: 1)
        let other = ToolsLedger(directory: dir, accountID: 2)
        let item = ToolsJobItem(targetRef: "one", idempotencyKey: "one")
        let job = ToolsJob(accountID: 1, kind: .campaign, items: [item])
        let pending = ToolsJob(accountID: 1, kind: .publish, items: [ToolsJobItem(targetRef: "two", idempotencyKey: "two")])
        try ledger.insert(job)
        try ledger.insert(pending)
        try other.insert(ToolsJob(accountID: 2, kind: .publish))
        _ = try ledger.startJob(id: job.id, authorization: auth(1))
        _ = try ledger.updateItem(jobID: job.id, itemID: item.id, state: .running)
        XCTAssertEqual(try ledger.quiesceAccount(), 2)
        XCTAssertEqual(try ledger.quiesceAccount(), 0)
        let jobs = try ledger.jobs()
        XCTAssertEqual(jobs.first(where: { $0.id == job.id })?.state, .unknown)
        XCTAssertEqual(jobs.first(where: { $0.id == job.id })?.items.first?.state, .unknown)
        XCTAssertEqual(jobs.first(where: { $0.id == pending.id })?.state, .cancelled)
        XCTAssertEqual(jobs.first(where: { $0.id == pending.id })?.items.first?.state, .cancelled)
        XCTAssertEqual(try other.jobs().first?.state, .draft)
    }
}
