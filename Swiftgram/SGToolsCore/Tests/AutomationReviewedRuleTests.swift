import Foundation
import XCTest
@testable import SGToolsCore

final class AutomationReviewedRuleTests: XCTestCase {
    func testStopRequiresReviewedVersionAndPreservesOtherRules() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AutomationStore(directory: directory, accountID: 1)
        var first = AutomationRule(accountID: 1, name: "First", trigger: .keyword)
        first.keywords = ["test"]
        first.replyText = "Synthetic reply"
        first.peerScope = [10]
        first.enabled = true
        var second = first
        second.id = UUID()
        second.name = "Second"
        try store.saveRule(first)
        try store.saveRule(second)
        try store.stopReviewedRule(first, delete: false)
        var disabled = first
        disabled.enabled = false
        XCTAssertEqual(try store.rules(), [disabled, second])
        XCTAssertThrowsError(try store.stopReviewedRule(first, delete: true)) {
            XCTAssertEqual($0 as? CRMError, .stale)
        }
        try store.stopReviewedRule(disabled, delete: false)
        XCTAssertEqual(try store.rules(), [disabled, second])
        try store.stopReviewedRule(disabled, delete: true)
        XCTAssertEqual(try store.rules(), [second])
        XCTAssertThrowsError(try store.stopReviewedRule(disabled, delete: true)) {
            XCTAssertEqual($0 as? CRMError, .missing)
        }
        XCTAssertThrowsError(try AutomationStore(directory: directory, accountID: 2).stopReviewedRule(second, delete: true)) {
            XCTAssertEqual($0 as? CRMError, .wrongAccount)
        }
        XCTAssertEqual(try store.rules(), [second])
    }

    func testReviewSnapshotBoundsActivityAndKeepsRuleState() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AutomationStore(directory: directory, accountID: 1)
        var rule = AutomationRule(accountID: 1, name: "Test", trigger: .keyword)
        rule.keywords = ["test"]
        rule.replyText = "Synthetic"
        rule.peerScope = [10]
        try store.saveRule(rule)
        let empty = try store.reviewSnapshot()
        XCTAssertEqual(empty.rules, [rule])
        XCTAssertTrue(empty.recent.isEmpty)
        XCTAssertEqual(empty.total, 0)
        for i in 0..<25 {
            try store.appendLog(AutomationLogEntry(ruleID: rule.id, peerID: Int64(i + 1), outcome: "claimed"))
        }
        let snapshot = try store.reviewSnapshot()
        XCTAssertEqual(snapshot.rules, [rule])
        XCTAssertEqual(snapshot.total, 25)
        XCTAssertEqual(snapshot.recent.map(\.peerID), (6...25).reversed().map { Int64($0) })
        XCTAssertTrue(snapshot.recent.allSatisfy { $0.outcome == "claimed" })
        let separate = try AutomationStore(directory: directory, accountID: 2).reviewSnapshot()
        XCTAssertEqual(separate.total, 0)
        XCTAssertTrue(separate.rules.isEmpty)
    }

}
