import Foundation
import XCTest
@testable import SGToolsCore

final class AutomationTests: XCTestCase {
    func testRuleEngineGuards() throws {
        var rule = AutomationRule(accountID: 1, name: "Gia", trigger: .keyword)
        rule.keywords = ["gia bao nhieu"]
        rule.replyText = "Da anh/chi cho em xin mau san pham a"
        rule.enabled = true
        rule.allowAllPrivateChats = true
        var engine = AutomationEngine()
        let event = IncomingEvent(accountID: 1, peerID: 10, messageID: 1, text: "Giá bao nhiêu vậy shop")
        XCTAssertEqual(engine.evaluate(rule: rule, event: event), .reply(rule.replyText))
        XCTAssertEqual(engine.evaluate(rule: rule, event: event), .skip(.duplicate))
        var outgoing = event; outgoing.messageID = 2; outgoing.isOutgoing = true
        XCTAssertEqual(engine.evaluate(rule: rule, event: outgoing), .skip(.outgoing))
        var bot = event; bot.messageID = 3; bot.isBot = true
        XCTAssertEqual(engine.evaluate(rule: rule, event: bot), .skip(.bot))
        var other = event; other.messageID = 4; other.accountID = 2
        XCTAssertEqual(engine.evaluate(rule: rule, event: other), .skip(.wrongAccount))
        engine.manualTakeoverPeers = [10]
        var next = event; next.messageID = 5
        XCTAssertEqual(engine.evaluate(rule: rule, event: next), .skip(.manualTakeover))
        engine.manualTakeoverPeers = []
        engine.emergencyStop = true
        XCTAssertEqual(engine.evaluate(rule: rule, event: next), .skip(.emergencyStop))
        // AI auto-send needs explicit authorization.
        var aiRule = rule; aiRule.replyMode = .aiAutoSend; aiRule.replyText = ""
        engine.emergencyStop = false
        var aiEvent = event; aiEvent.messageID = 6
        XCTAssertEqual(engine.evaluate(rule: aiRule, event: aiEvent), .skip(.aiAutoSendNotAuthorized))
        XCTAssertFalse(AutomationMode.foreground.isReliable24x7)
        XCTAssertFalse(AutomationMode.notificationExtension.isReliable24x7)
    }
    func testStoreAndBotValidation() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AutomationStore(directory: dir, accountID: 1)
        var rule = AutomationRule(accountID: 1, name: "Chao", trigger: .welcome)
        rule.replyText = "Xin chao"
        try store.saveRule(rule)
        XCTAssertEqual(try store.rules().count, 1)
        XCTAssertEqual(try store.mode().cloudEnabled, false)
        try store.appendLog(AutomationLogEntry(ruleID: rule.id, peerID: 10, outcome: "reply"))
        XCTAssertEqual(try store.log().count, 1)
        XCTAssertThrowsError(try ManagedBot(accountID: 1, username: "ab").validated())
        XCTAssertTrue(ManagedBot.isValidBotTokenShape("123456789:AAEabcdefghijklmnopqrstuvwxyz0123456789"))
        XCTAssertFalse(ManagedBot.isValidBotTokenShape("not-a-token"))
    }
}
