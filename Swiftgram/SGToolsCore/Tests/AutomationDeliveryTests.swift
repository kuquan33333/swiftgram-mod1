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
