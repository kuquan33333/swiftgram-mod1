import Foundation
import XCTest
@testable import SGToolsCore

final class WorkerTests: XCTestCase {
    func testWorkerStopsAndRestriction() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = ToolsLedger(directory: dir, accountID: 1)
        let item = ToolsJobItem(targetRef: "customer:x", idempotencyKey: "k1")
        let job = ToolsJob(accountID: 1, kind: .campaign, items: [item], idempotencyKey: "job1", purpose: "promo")
        try ledger.insert(job)
        let auth = ToolsAuthorization(enabled: true, accountID: 1, active: true, capable: true,
                                      permitted: true, consent: .granted, reviewed: true, restricted: false)
        let running = try ledger.startJob(id: job.id, authorization: auth)
        XCTAssertEqual(running.state, .running)
        var worker = CampaignWorker()
        XCTAssertEqual(worker.nextItem(job: running).item?.id, item.id)
        worker.cancelRequested = true
        XCTAssertEqual(worker.nextItem(job: running).stop, .cancelled)
        XCTAssertTrue(CampaignWorker.isRestriction(errorText: "PEER_FLOOD"))
        XCTAssertFalse(CampaignWorker.isRestriction(errorText: "network timeout"))
        try ledger.cancelJob(id: job.id)
        XCTAssertEqual(try ledger.jobs().first?.state, .cancelRequested)
        try ledger.confirmCancelJob(id: job.id)
        XCTAssertEqual(try ledger.jobs().first?.state, .cancelled)
    }
}
