import Foundation
import XCTest
@testable import SGToolsCore

final class ContentReviewTests: XCTestCase {
    func testReviewedSaveAndStaleDelete() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ContentStore(directory: dir, accountID: 1)
        let first = try store.saveReviewedDraft(ContentDraft(accountID: 1, title: "Draft", text: "One"), replacing: nil)
        XCTAssertThrowsError(try store.saveReviewedDraft(first, replacing: nil))
        var edited = first
        edited.text = "Two"
        edited.plannedAt = Date(timeIntervalSince1970: 2000)
        let updated = try store.saveReviewedDraft(edited, replacing: first)
        XCTAssertEqual(updated.id, first.id)
        XCTAssertEqual(try store.drafts().count, 1)
        XCTAssertEqual(try store.calendar(from: Date(timeIntervalSince1970: 1000), to: Date(timeIntervalSince1970: 3000)), [updated])
        XCTAssertThrowsError(try store.saveReviewedDraft(first, replacing: first))
        XCTAssertThrowsError(try store.deleteReviewedDraft(first))
        XCTAssertThrowsError(try ContentStore(directory: dir, accountID: 2).deleteReviewedDraft(updated))
        try store.deleteReviewedDraft(updated)
        XCTAssertTrue(try store.drafts().isEmpty)
    }

    func testTemplateReviewedDeleteAndAccountIsolation() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ContentStore(directory: dir, accountID: 1)
        let other = ContentStore(directory: dir, accountID: 2)
        let original = ContentTemplate(name: "Template", text: "One")
        try store.saveTemplate(original)
        try other.saveTemplate(original)
        var edited = original
        edited.text = "Two"
        try store.saveTemplate(edited)
        XCTAssertThrowsError(try store.deleteReviewedTemplate(original))
        try store.deleteReviewedTemplate(edited)
        XCTAssertTrue(try store.templates().isEmpty)
        XCTAssertEqual(try other.templates(), [original])
    }
}
