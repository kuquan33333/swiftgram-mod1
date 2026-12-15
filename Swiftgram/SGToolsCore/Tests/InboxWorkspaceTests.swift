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

    func testReviewedQuickReplyCreateUpdateAndRejectStaleEditor() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = InboxStore(directory: directory, accountID: 1)
        let reply = QuickReply(title: "Synthetic", text: "old")
        try store.saveReviewedQuickReply(reply, reviewed: nil)
        XCTAssertThrowsError(try store.saveReviewedQuickReply(reply, reviewed: nil)) {
            XCTAssertEqual($0 as? CRMError, .duplicate)
        }
        var newer = reply
        newer.text = "new"
        try store.saveReviewedQuickReply(newer, reviewed: reply)
        XCTAssertThrowsError(try store.saveReviewedQuickReply(reply, reviewed: reply)) {
            XCTAssertEqual($0 as? CRMError, .stale)
        }
        XCTAssertEqual(try store.quickReplies(), [newer])
        var blank = newer
        blank.text = "  "
        XCTAssertThrowsError(try store.saveReviewedQuickReply(blank, reviewed: newer)) {
            XCTAssertEqual($0 as? CRMError, .invalid)
        }
        try store.deleteReviewedQuickReply(newer)
        XCTAssertThrowsError(try store.saveReviewedQuickReply(newer, reviewed: newer)) {
            XCTAssertEqual($0 as? CRMError, .missing)
        }
        XCTAssertTrue(try store.quickReplies().isEmpty)
        XCTAssertTrue(try InboxStore(directory: directory, accountID: 2).quickReplies().isEmpty)
    }

    func testWorkflowCountsAreLocalAndDoNotChangeEntries() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = InboxStore(directory: directory, accountID: 1)
        let empty = try store.workflowCounts()
        XCTAssertEqual(empty.total, 0)
        _ = try store.recordInbound(peerID: 10, messageID: 1)
        let working = try XCTUnwrap(store.recordInbound(peerID: 20, messageID: 1))
        let done = try XCTUnwrap(store.recordInbound(peerID: 30, messageID: 1))
        _ = try store.update(id: working.id, revision: working.revision, status: .inProgress)
        _ = try store.update(id: done.id, revision: done.revision, status: .done)
        let before = try store.workspaceSnapshot()
        let counts = try store.workflowCounts()
        XCTAssertEqual(counts.total, 3)
        XCTAssertEqual(counts.unanswered, 1)
        XCTAssertEqual(counts.inProgress, 1)
        XCTAssertEqual(counts.done, 1)
        XCTAssertEqual(try store.workspaceSnapshot().entries, before.entries)
        XCTAssertEqual(try InboxStore(directory: directory, accountID: 2).workflowCounts().total, 0)
    }

}
