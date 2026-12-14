import Foundation
import XCTest
@testable import SGToolsCore

final class ToolsCoreTests: XCTestCase {
    private func auth(_ id: Int64 = 1, enabled: Bool = true, active: Bool = true, capable: Bool = true, permitted: Bool = true, consent: ToolsConsent = .granted, reviewed: Bool = true, restricted: Bool = false) -> ToolsAuthorization {
        ToolsAuthorization(enabled: enabled, accountID: id, active: active, capable: capable, permitted: permitted, consent: consent, reviewed: reviewed, restricted: restricted)
    }
    func testPolicyDenials() throws {
        let cases: [(ToolsAuthorization, ToolsBlock)] = [(auth(enabled: false), .disabled), (auth(2), .wrongAccount), (auth(active: false), .inactive), (auth(capable: false), .capability), (auth(permitted: false), .permission), (auth(consent: .unknown), .consent), (auth(consent: .revoked), .consent), (auth(reviewed: false), .review), (auth(restricted: true), .restricted)]
        for (value, expected) in cases { XCTAssertThrowsError(try value.check(accountID: 1, kind: .campaign)) { XCTAssertEqual($0 as? ToolsBlock, expected) } }
        for kind in [ToolsKind.invitation, .reply] { XCTAssertThrowsError(try auth(consent: .unknown).check(accountID: 1, kind: kind)) }
        try auth().check(accountID: 1, kind: .campaign)
        try auth(consent: .unknown).check(accountID: 1, kind: .publish)
    }
    func testStartRequiresAuthorization() throws {
        var job = ToolsJob(accountID: 1, kind: .campaign)
        XCTAssertThrowsError(try job.apply(.start))
        try job.apply(.validate); try job.apply(.enqueue)
        XCTAssertThrowsError(try job.apply(.start))
        XCTAssertThrowsError(try job.apply(.start, authorization: auth(consent: .revoked)))
        XCTAssertEqual(job.state, .queued)
        try job.apply(.start, authorization: auth()); try job.apply(.acknowledge)
        XCTAssertEqual(job.state, .succeeded); XCTAssertThrowsError(try job.apply(.start, authorization: auth()))
    }
    func testSchedulePauseResume() throws {
        let now = Date(timeIntervalSince1970: 100)
        var job = ToolsJob(accountID: 1, kind: .story)
        try job.apply(.validate)
        XCTAssertThrowsError(try job.apply(.schedule(now), now: now))
        try job.apply(.schedule(now.addingTimeInterval(10)), now: now)
        try job.apply(.pause); try job.apply(.resume)
        XCTAssertEqual(job.state, .scheduled)
        XCTAssertThrowsError(try job.apply(.start, now: now, authorization: auth()))
        try job.apply(.start, now: now.addingTimeInterval(10), authorization: auth())
        XCTAssertEqual(job.state, .running)
    }
    func testCancellationAndUnknown() throws {
        var job = ToolsJob(accountID: 1, kind: .reply)
        try job.apply(.validate); try job.apply(.enqueue); try job.apply(.start, authorization: auth())
        try job.apply(.cancel); XCTAssertEqual(job.state, .cancelRequested)
        try job.apply(.recover); XCTAssertEqual(job.state, .unknown)
        XCTAssertThrowsError(try job.apply(.resume)); XCTAssertThrowsError(try job.apply(.start, authorization: auth()))
        try job.apply(.reconcileSucceeded); XCTAssertEqual(job.state, .succeeded)
        var other = ToolsJob(accountID: 1, kind: .reply)
        try other.apply(.cancel); XCTAssertEqual(other.state, .cancelled)
    }
    func testLedgerPersistenceIsolationAndRecovery() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = ToolsLedger(directory: dir, accountID: 1), b = ToolsLedger(directory: dir, accountID: 2)
        let job = ToolsJob(accountID: 1, kind: .campaign)
        XCTAssertTrue(try a.jobs().isEmpty); try a.insert(job)
        XCTAssertThrowsError(try a.insert(job)); XCTAssertThrowsError(try b.insert(job)); XCTAssertTrue(try b.jobs().isEmpty)
        try a.apply(id: job.id, event: .validate); try a.apply(id: job.id, event: .enqueue)
        XCTAssertThrowsError(try a.apply(id: job.id, event: .start, authorization: auth(2)))
        try a.apply(id: job.id, event: .start, authorization: auth())
        let reopened = ToolsLedger(directory: dir, accountID: 1)
        XCTAssertEqual(try reopened.jobs().first?.state, .running)
        try reopened.recoverInterrupted(); XCTAssertEqual(try a.jobs().first?.state, .unknown)
        XCTAssertThrowsError(try a.apply(id: job.id, event: .start, authorization: auth()))
    }
    func testCorruptStoreNotOverwritten() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("account-1.json"), bytes = Data("bad".utf8)
        try bytes.write(to: file)
        let ledger = ToolsLedger(directory: dir, accountID: 1)
        XCTAssertThrowsError(try ledger.jobs()); XCTAssertThrowsError(try ledger.insert(ToolsJob(accountID: 1, kind: .story)))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }
}
