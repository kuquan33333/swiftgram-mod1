import Foundation
import XCTest
@testable import SGToolsCore

final class InboxWorkspaceTests: XCTestCase {
    func testWorkspaceReadAndReviewedReplyDeletion() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = InboxStore(directory: directory, accountID: 1)
        _ = try store.recordInbound(peerID: 1, messageID: 1, at: Date(timeIntervalSince1970: 100))
        _ = try store.recordInbound(peerID: 2, messageID: 1, at: Date(timeIntervalSince1970: 200))
        let reply = QuickReply(title: "Synthetic reply", text: "old")
        try store.saveQuickReply(reply)
        let snapshot = try store.workspaceSnapshot()
        XCTAssertEqual(snapshot.entries.map(\.peerID), [2, 1])
        XCTAssertEqual(snapshot.replies, [reply])
        var newer = reply
        newer.text = "new"
        try store.saveQuickReply(newer)
        XCTAssertThrowsError(try store.deleteReviewedQuickReply(reply)) {
            XCTAssertEqual($0 as? CRMError, .stale)
        }
        XCTAssertEqual(try store.workspaceSnapshot().replies, [newer])
        try store.deleteReviewedQuickReply(newer)
        let after = try store.workspaceSnapshot()
        XCTAssertTrue(after.replies.isEmpty)
        XCTAssertEqual(after.entries, snapshot.entries)
        XCTAssertThrowsError(try store.deleteReviewedQuickReply(newer)) {
            XCTAssertEqual($0 as? CRMError, .missing)
        }
    }

    func testFollowUpAndLabelsRespectRevisionAndAccount() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = InboxStore(directory: directory, accountID: 1)
        let entry = try XCTUnwrap(store.recordInbound(peerID: 1, messageID: 1))
        let date = Date(timeIntervalSince1970: 100)
        let saved = try store.update(id: entry.id, revision: entry.revision,
                                     labels: [" VIP ", "VIP"], followUp: .some(date))
        XCTAssertEqual(saved.labels, ["VIP"])
        XCTAssertEqual(try store.followUpDue(before: date).map(\.id), [entry.id])
        XCTAssertThrowsError(try store.update(id: entry.id, revision: entry.revision, followUp: .some(nil)))
        _ = try store.update(id: saved.id, revision: saved.revision, followUp: .some(nil))
        XCTAssertTrue(try store.followUpDue(before: date).isEmpty)
        XCTAssertTrue(try InboxStore(directory: directory, accountID: 2).workspaceSnapshot().entries.isEmpty)
    }
}
