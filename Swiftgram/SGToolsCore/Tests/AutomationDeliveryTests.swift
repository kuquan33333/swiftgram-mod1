import Foundation
import XCTest
@testable import SGToolsCore

final class AutomationDeliveryTests: XCTestCase {
    func testClaimJournalReplayAndTimeBounds() throws {
        let now = Date(timeIntervalSince1970: 1000)
        var claims = AutomationDeliveryClaims()
        XCTAssertTrue(claims.claim(peerID: 1, namespace: 0, messageID: 1, eventDate: now, now: now))
        var restored = try JSONDecoder().decode(AutomationDeliveryClaims.self, from: JSONEncoder().encode(claims))
        XCTAssertFalse(restored.claim(peerID: 1, namespace: 0, messageID: 1, eventDate: now, now: now))
        XCTAssertTrue(restored.claim(peerID: 1, namespace: 1, messageID: 1, eventDate: now, now: now))
        XCTAssertTrue(restored.claim(peerID: 2, namespace: 0, messageID: 1, eventDate: now, now: now))
        XCTAssertFalse(restored.claim(peerID: 1, namespace: 0, messageID: 2, eventDate: now.addingTimeInterval(-301), now: now))
        XCTAssertFalse(restored.claim(peerID: 1, namespace: 0, messageID: 2, eventDate: now.addingTimeInterval(1), now: now))
        let later = now.addingTimeInterval(301)
        XCTAssertTrue(restored.claim(peerID: 1, namespace: 0, messageID: 2, eventDate: later, now: later))
        XCTAssertFalse(restored.claim(peerID: 1, namespace: 0, messageID: 1, eventDate: now, now: now))
        XCTAssertFalse(restored.claim(peerID: 1, namespace: 0, messageID: 1, eventDate: now, now: later))
    }

    func testStoreClaimSurvivesReopenAndIsAccountScoped() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date(timeIntervalSince1970: 1000)
        XCTAssertTrue(try AutomationStore(directory: dir, accountID: 1).claimDelivery(peerID: 5, namespace: 0, messageID: 10, eventDate: now, now: now))
        XCTAssertFalse(try AutomationStore(directory: dir, accountID: 1).claimDelivery(peerID: 5, namespace: 0, messageID: 10, eventDate: now, now: now))
        XCTAssertTrue(try AutomationStore(directory: dir, accountID: 2).claimDelivery(peerID: 5, namespace: 0, messageID: 10, eventDate: now, now: now))
    }

    func testReviewedClaimRejectsEditedDisabledAndWrongScopeRules() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AutomationStore(directory: dir, accountID: 1)
        let now = Date(timeIntervalSince1970: 1000)
        var rule = AutomationRule(accountID: 1, name: "Test", trigger: .keyword)
        rule.keywords = ["hello"]; rule.replyText = "Reply"; rule.peerScope = [10]; rule.enabled = true
        try store.saveRule(rule)
        try store.editReviewedKeywordRule(rule, keyword: "new", reply: "New reply")
        let changed = try XCTUnwrap(store.rules().first)
        XCTAssertFalse(try store.claimReviewedDelivery(rule, peerID: 10, namespace: 0, messageID: 1, eventDate: now, now: now))
        XCTAssertFalse(try store.claimReviewedDelivery(changed, peerID: 11, namespace: 0, messageID: 1, eventDate: now, now: now))
        XCTAssertFalse(try AutomationStore(directory: dir, accountID: 2).claimReviewedDelivery(changed, peerID: 10, namespace: 0, messageID: 1, eventDate: now, now: now))
        XCTAssertTrue(try store.claimReviewedDelivery(changed, peerID: 10, namespace: 0, messageID: 1, eventDate: now, now: now))
        let reopened = AutomationStore(directory: dir, accountID: 1)
        XCTAssertFalse(try reopened.claimReviewedDelivery(changed, peerID: 10, namespace: 0, messageID: 1, eventDate: now, now: now))
        try store.stopReviewedRule(changed, delete: false)
        XCTAssertFalse(try reopened.claimReviewedDelivery(changed, peerID: 10, namespace: 0, messageID: 2, eventDate: now, now: now))
        let snapshot = try reopened.reviewSnapshot()
        XCTAssertEqual(snapshot.total, 1)
        XCTAssertEqual(snapshot.recent.first?.date, now)
        XCTAssertEqual(snapshot.recent.first?.ruleID, changed.id)
        XCTAssertEqual(snapshot.recent.first?.outcome, "claimed")
        XCTAssertEqual(snapshot.rules.first?.enabled, false)
    }

    func testLegacyUnscopedRuleDecodesDisabled() throws {
        var rule = AutomationRule(accountID: 1, name: "Legacy", trigger: .keyword)
        rule.keywords = ["test"]
        rule.replyText = "test"
        rule.enabled = true
        rule.allowAllPrivateChats = true
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(rule)) as? [String: Any])
        object.removeValue(forKey: "allowAllPrivateChats")
        object.removeValue(forKey: "priority")
        let decoded = try JSONDecoder().decode(AutomationRule.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertFalse(decoded.enabled)
        XCTAssertFalse(decoded.allowAllPrivateChats)
        XCTAssertEqual(decoded.priority, 0)
    }
}
