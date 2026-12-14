import Foundation
import XCTest
@testable import SGToolsCore

final class P0RegressionTests: XCTestCase {
    func testCRMSyncDoesNotReopenDoneConversation() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let inbox = InboxStore(directory: dir, accountID: 1)
        let customerID = UUID()
        let entry = try XCTUnwrap(inbox.recordInbound(peerID: 100, messageID: 10, customerID: customerID))
        _ = try inbox.update(id: entry.id, revision: entry.revision, status: .done)
        // CRM sync linking again must not fabricate inbound or reopen.
        let linked = try inbox.linkCustomer(peerID: 100, customerID: customerID)
        XCTAssertEqual(linked.status, .done)
        XCTAssertEqual(linked.lastInboundMessageID, 10)
        // Duplicate real message is deduplicated.
        XCTAssertNil(try inbox.recordInbound(peerID: 100, messageID: 10))
        XCTAssertEqual(try inbox.entries().first?.status, .done)
        // A genuinely new message reopens.
        let reopened = try XCTUnwrap(inbox.recordInbound(peerID: 100, messageID: 11))
        XCTAssertEqual(reopened.status, .unanswered)
    }
}
extension P0RegressionTests {
    func testEnqueueIsNotSentAndAggregateUnknown() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = ToolsLedger(directory: dir, accountID: 1)
        let item = ToolsJobItem(targetRef: "customer:x", idempotencyKey: "k1")
        let job = ToolsJob(accountID: 1, kind: .campaign, items: [item], idempotencyKey: "job1", purpose: "promo")
        try ledger.insert(job)
        let policy = AuthorizationPolicy(flags: ToolsFeatureFlags(masterEnabled: true, enabledModules: [.campaign]),
                                         module: .campaign, accountID: 1, isPrimaryAccount: true,
                                         previewConfirmed: false, consentGranted: true, restricted: false)
        XCTAssertThrowsError(try ledger.startJob(id: job.id, authorization: policy.authorization(kind: .campaign)))
        let confirmed = AuthorizationPolicy(flags: policy.flags, module: .campaign, accountID: 1,
                                            isPrimaryAccount: true, previewConfirmed: true,
                                            consentGranted: true, restricted: false)
        _ = try ledger.startJob(id: job.id, authorization: confirmed.authorization(kind: .campaign))
        _ = try ledger.updateItem(jobID: job.id, itemID: item.id, state: .running)
        try ledger.recordSendOutcome(jobID: job.id, itemID: item.id, outcome: .enqueuedLocally)
        let finalized = try ledger.finalizeJob(id: job.id)
        XCTAssertEqual(finalized.state, .unknown)
        XCTAssertEqual(finalized.items.first?.state, .unknown)
    }
}
extension P0RegressionTests {
    func testPauseRunningAndRefreshDoesNotRecover() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = ToolsLedger(directory: dir, accountID: 1)
        let job = ToolsJob(accountID: 1, kind: .campaign, items: [ToolsJobItem(targetRef: "c", idempotencyKey: "k")],
                           idempotencyKey: "j", purpose: "p")
        try ledger.insert(job)
        let auth = ToolsAuthorization(enabled: true, accountID: 1, active: true, capable: true,
                                      permitted: true, consent: .granted, reviewed: true, restricted: false)
        _ = try ledger.startJob(id: job.id, authorization: auth)
        // Reading jobs (refresh) must not change running state.
        XCTAssertEqual(try ledger.jobs().first?.state, .running)
        try ledger.pauseJob(id: job.id)
        XCTAssertEqual(try ledger.jobs().first?.state, .paused)
    }
}
extension P0RegressionTests {
    func testAutomationScopeClosedByDefault() {
        var rule = AutomationRule(accountID: 1, name: "x", trigger: .keyword)
        rule.keywords = ["gia"]; rule.replyText = "hi"; rule.enabled = true
        var engine = AutomationEngine()
        let event = IncomingEvent(accountID: 1, peerID: 10, messageID: 1, text: "gia")
        XCTAssertEqual(engine.evaluate(rule: rule, event: event), .skip(.peerScope))
        rule.allowAllPrivateChats = true
        XCTAssertEqual(engine.evaluate(rule: rule, event: event), .reply("hi"))
    }
}
extension P0RegressionTests {
    func testCancelRunningIsTwoPhase() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let ledger = ToolsLedger(directory: dir, accountID: 1)
        let auth = ToolsAuthorization(enabled: true, accountID: 1, active: true, capable: true,
                                      permitted: true, consent: .granted, reviewed: true, restricted: false)
        let job = ToolsJob(accountID: 1, kind: .campaign,
                           items: [ToolsJobItem(targetRef: "1", idempotencyKey: "i1")],
                           idempotencyKey: "k1", purpose: "campaign")
        try ledger.insert(job)
        _ = try ledger.startJob(id: job.id, authorization: auth)
        try ledger.cancelJob(id: job.id)
        XCTAssertEqual(try ledger.jobs().first?.state, .cancelRequested)
        try ledger.confirmCancelJob(id: job.id)
        XCTAssertEqual(try ledger.jobs().first?.state, .cancelled)
    }
}
extension P0RegressionTests {
    func testConfirmCancelWaitsForInFlightAndCancelsPending() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let ledger = ToolsLedger(directory: dir, accountID: 1)
        let auth = ToolsAuthorization(enabled: true, accountID: 1, active: true, capable: true,
                                      permitted: true, consent: .granted, reviewed: true, restricted: false)
        let item1 = ToolsJobItem(targetRef: "1", idempotencyKey: "i1")
        let item2 = ToolsJobItem(targetRef: "2", idempotencyKey: "i2")
        let job = ToolsJob(accountID: 1, kind: .campaign, items: [item1, item2],
                           idempotencyKey: "k2", purpose: "campaign")
        try ledger.insert(job)
        _ = try ledger.startJob(id: job.id, authorization: auth)
        _ = try ledger.updateItem(jobID: job.id, itemID: item1.id, state: .running)
        try ledger.cancelJob(id: job.id)
        try ledger.confirmCancelJob(id: job.id)
        XCTAssertEqual(try ledger.jobs().first?.state, .cancelRequested)
        _ = try ledger.updateItem(jobID: job.id, itemID: item1.id, state: .unknown)
        try ledger.confirmCancelJob(id: job.id)
        let final = try XCTUnwrap(try ledger.jobs().first)
        XCTAssertEqual(final.state, .unknown)
        XCTAssertEqual(final.items.first { $0.id == item2.id }?.state, .cancelled)
    }
}
extension P0RegressionTests {
    func testTakeoverPersistsAndIsolatesAccounts() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try TakeoverStore(directory: dir, accountID: 1).set(42, takenOver: true)
        XCTAssertEqual(try TakeoverStore(directory: dir, accountID: 1).peers(), [42])
        XCTAssertEqual(try TakeoverStore(directory: dir, accountID: 2).peers(), [])
        try TakeoverStore(directory: dir, accountID: 1).set(42, takenOver: false)
        XCTAssertEqual(try TakeoverStore(directory: dir, accountID: 1).peers(), [])
    }
}
extension P0RegressionTests {
    func testAccountGateIsolation() {
        let gate = AccountGate()
        XCTAssertTrue(gate.allows(accountID: 1))
        gate.invalidate(accountID: 1)
        gate.invalidate(accountID: 1)
        XCTAssertFalse(gate.allows(accountID: 1))
        XCTAssertTrue(gate.allows(accountID: 2))
        gate.reactivate(accountID: 1)
        XCTAssertTrue(gate.allows(accountID: 1))
    }
}
extension P0RegressionTests {
    func testPollValidation() {
        XCTAssertTrue(PollPlan(question: "Q?", options: ["A", "B"]).isValid)
        XCTAssertFalse(PollPlan(question: "", options: ["A", "B"]).isValid)
        XCTAssertFalse(PollPlan(question: "Q?", options: ["A"]).isValid)
    }
}
extension P0RegressionTests {
    func testAlbumValidation() {
        XCTAssertTrue(AlbumPlan.isValid(mediaRefs: ["a.jpg", "b.jpg"]))
        XCTAssertFalse(AlbumPlan.isValid(mediaRefs: ["a.jpg"]))
        XCTAssertFalse(AlbumPlan.isValid(mediaRefs: ["../a.jpg", "b.jpg"]))
    }
}
