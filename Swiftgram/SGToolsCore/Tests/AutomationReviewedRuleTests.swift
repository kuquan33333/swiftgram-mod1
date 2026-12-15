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
}
