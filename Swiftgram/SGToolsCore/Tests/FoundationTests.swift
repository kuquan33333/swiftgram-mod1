import Foundation
import XCTest
@testable import SGToolsCore

final class FoundationTests: XCTestCase {
    private func auth(_ id: Int64 = 1) -> ToolsAuthorization {
        ToolsAuthorization(enabled: true, accountID: id, active: true, capable: true, permitted: true, consent: .granted, reviewed: true, restricted: false)
    }
    private func tempDir() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

    func testFeatureFlagsDefaultOffAndKillSwitch() {
        var flags = ToolsFeatureFlags()
        XCTAssertFalse(flags.isEnabled(.crm))
        flags.masterEnabled = true
        XCTAssertFalse(flags.isEnabled(.crm))
        flags.enabledModules = [.crm, .task]
        XCTAssertTrue(flags.isEnabled(.crm))
        XCTAssertFalse(flags.isEnabled(.ai))
        flags.killSwitch()
        XCTAssertFalse(flags.isEnabled(.crm))
        XCTAssertEqual(flags.enabledModules, [.crm, .task])
    }

    func testJobItemsReceiptAndUnknownItemRules() throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = ToolsLedger(directory: dir, accountID: 7)
        let item = ToolsJobItem(targetRef: "peer:42", idempotencyKey: "item-1")
        let job = ToolsJob(accountID: 7, kind: .campaign, items: [item], idempotencyKey: "job-1", purpose: "campaign")
        try ledger.insert(job)
        // Duplicate idempotency key is rejected even with a different job id.
        XCTAssertThrowsError(try ledger.insert(ToolsJob(accountID: 7, kind: .campaign, idempotencyKey: "job-1")))
        try ledger.apply(id: job.id, event: .validate)
        try ledger.apply(id: job.id, event: .enqueue)
        let running = try ledger.apply(id: job.id, event: .start, authorization: auth(7))
        XCTAssertEqual(running.attempt, 1)
        try ledger.updateItem(jobID: job.id, itemID: item.id, state: .running)
        // Crash recovery: job + item become unknown and cannot be re-queued.
        try ledger.recoverInterrupted()
        let recovered = try XCTUnwrap(try ledger.jobs().first)
        XCTAssertEqual(recovered.state, .unknown)
        XCTAssertEqual(recovered.items.first?.state, .unknown)
        XCTAssertThrowsError(try ledger.updateItem(jobID: job.id, itemID: item.id, state: .queued))
        XCTAssertThrowsError(try ledger.apply(id: job.id, event: .retry))
        // Reconcile with a receipt.
        try ledger.updateItem(jobID: job.id, itemID: item.id, state: .succeeded, receipt: "msg:100")
        let done = try ledger.recordReceipt(id: job.id, receipt: "msg:100", succeeded: true)
        XCTAssertEqual(done.state, .succeeded)
        XCTAssertEqual(done.remoteReceipt, "msg:100")
        XCTAssertEqual(done.items.first?.remoteReceipt, "msg:100")
        XCTAssertEqual(done.items.first?.attempt, 1)
    }

    func testRetryOnlyFromKnownFailure() throws {
        var job = ToolsJob(accountID: 1, kind: .publish, idempotencyKey: "k")
        try job.apply(.validate); try job.apply(.enqueue)
        try job.apply(.start, authorization: auth())
        XCTAssertThrowsError(try job.apply(.retry))
        try job.apply(.fail)
        try job.apply(.retry)
        XCTAssertEqual(job.state, .queued)
        try job.apply(.start, authorization: auth())
        XCTAssertEqual(job.attempt, 2)
        try job.apply(.uncertain)
        XCTAssertThrowsError(try job.apply(.retry))
    }

    func testV1SnapshotMigratesAndBoundEnforced() throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let id = UUID()
        let v1 = #"{"version":1,"accountID":3,"jobs":[{"id":"\#(id.uuidString)","accountID":3,"kind":"story","state":"queued"}]}"#
        let file = dir.appendingPathComponent("account-3.json")
        try Data(v1.utf8).write(to: file)
        let ledger = ToolsLedger(directory: dir, accountID: 3)
        let jobs = try ledger.jobs()
        XCTAssertEqual(jobs.count, 1)
        XCTAssertEqual(jobs.first?.state, .queued)
        XCTAssertEqual(jobs.first?.idempotencyKey, id.uuidString)
        // Next mutation writes v2 without losing the job.
        try ledger.apply(id: id, event: .pause)
        let raw = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(raw.contains("\"version\":2"))
        XCTAssertEqual(try ledger.jobs().first?.state, .paused)
        // Oversized ledger file fails closed and is preserved.
        let big = Data(repeating: 0x20, count: ToolsLedger.maximumBytes + 1)
        try big.write(to: file)
        XCTAssertThrowsError(try ledger.jobs()) { XCTAssertEqual($0 as? ToolsStoreError, .tooLarge) }
        XCTAssertEqual(try Data(contentsOf: file).count, big.count)
    }

    func testRetentionAndPurge() throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = ToolsLedger(directory: dir, accountID: 9)
        let old = Date(timeIntervalSince1970: 1000)
        var done = ToolsJob(accountID: 9, kind: .publish, now: old)
        try done.apply(.validate, now: old); try done.apply(.enqueue, now: old)
        try ledger.insert(ToolsJob(accountID: 9, kind: .publish, now: old))
        // Insert a fresh draft, finish the first via ledger transitions.
        let first = try XCTUnwrap(try ledger.jobs().first)
        try ledger.apply(id: first.id, event: .validate, now: old)
        try ledger.apply(id: first.id, event: .enqueue, now: old)
        try ledger.apply(id: first.id, event: .start, now: old, authorization: auth(9))
        try ledger.apply(id: first.id, event: .acknowledge, now: old)
        let unknown = ToolsJob(accountID: 9, kind: .reply, now: old)
        try ledger.insert(unknown)
        try ledger.apply(id: unknown.id, event: .validate, now: old)
        try ledger.apply(id: unknown.id, event: .enqueue, now: old)
        try ledger.apply(id: unknown.id, event: .start, now: old, authorization: auth(9))
        try ledger.apply(id: unknown.id, event: .uncertain, now: old)
        // Terminal old job pruned; unknown kept.
        XCTAssertEqual(try ledger.pruneTerminal(before: Date(timeIntervalSince1970: 2000)), 1)
        XCTAssertEqual(try ledger.jobs().map(\.state), [.unknown])
        XCTAssertEqual(try ledger.summary()[.unknown], 1)
        try ledger.purgeAccount()
        XCTAssertTrue(try ledger.jobs().isEmpty)
        try ledger.purgeAccount()
    }
}
