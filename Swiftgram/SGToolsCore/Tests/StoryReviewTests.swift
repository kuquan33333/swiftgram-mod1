import Foundation
import XCTest
@testable import SGToolsCore

final class StoryReviewTests: XCTestCase {
    func testReviewedSaveAndDelete() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = StoryPlanStore(directory: dir, accountID: 1)
        let original = StoryPlan(accountID: 1)
        try store.saveReviewed(original, replacing: nil)
        XCTAssertThrowsError(try store.saveReviewed(original, replacing: nil))
        var edited = original
        edited.caption = "Updated"
        try store.saveReviewed(edited, replacing: original)
        XCTAssertEqual(try store.load(), [edited])
        XCTAssertThrowsError(try store.saveReviewed(original, replacing: original))
        XCTAssertThrowsError(try store.deleteReviewed(original))
        XCTAssertThrowsError(try StoryPlanStore(directory: dir, accountID: 2).deleteReviewed(edited))
        try store.deleteReviewed(edited)
        XCTAssertTrue(try store.load().isEmpty)
    }
}
