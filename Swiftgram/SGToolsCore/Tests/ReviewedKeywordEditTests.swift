import Foundation
import XCTest
@testable import SGToolsCore

final class ReviewedKeywordEditTests: XCTestCase {
    func testEditPreservesScopeAndActivationAndRejectsStaleReview() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AutomationStore(directory: root, accountID: 42)
        var rule = AutomationRule(accountID: 42, name: "old", trigger: .keyword)
        rule.keywords = ["old"]; rule.replyText = "old reply"; rule.peerScope = [123]; rule.enabled = true
        try store.saveRule(rule)
        try store.editReviewedKeywordRule(rule, keyword: " new ", reply: " new reply ")
        let changed = try XCTUnwrap(store.rules().first)
        XCTAssertEqual(changed.id, rule.id)
        XCTAssertEqual(changed.peerScope, [123])
        XCTAssertTrue(changed.enabled)
        XCTAssertEqual(changed.keywords, ["new"])
        XCTAssertEqual(changed.replyText, "new reply")
        XCTAssertThrowsError(try store.editReviewedKeywordRule(rule, keyword: "stale", reply: "stale"))
        XCTAssertThrowsError(try store.editReviewedKeywordRule(changed, keyword: "", reply: "invalid"))
        XCTAssertEqual(try store.rules(), [changed])
    }

    func testRejectsOtherAccountAndUnsupportedRule() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AutomationStore(directory: root, accountID: 42)
        var rule = AutomationRule(accountID: 42, name: "welcome", trigger: .welcome)
        rule.replyText = "hello"; rule.peerScope = [123]
        try store.saveRule(rule)
        XCTAssertThrowsError(try store.editReviewedKeywordRule(rule, keyword: "x", reply: "y"))
        let other = AutomationRule(accountID: 43, name: "x", trigger: .keyword)
        XCTAssertThrowsError(try store.editReviewedKeywordRule(other, keyword: "x", reply: "y"))
        XCTAssertEqual(try store.rules(), [rule])
    }
}
