import Foundation
import XCTest
@testable import SGToolsCore

final class StudioWorkspaceTests: XCTestCase {
    private func withStore(_ body: (ContentStore) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(ContentStore(directory: directory, accountID: 1))
    }

    func testWorkspaceReadsDraftsAndTemplatesTogether() throws {
        try withStore { store in
            XCTAssertTrue(try store.workspaceSnapshot().drafts.isEmpty)
            let draft = ContentDraft(accountID: 1, title: "Draft", text: "Synthetic")
            let template = ContentTemplate(name: "Template", text: "Synthetic")
            try store.saveDraft(draft)
            try store.saveTemplate(template)
            let snapshot = try store.workspaceSnapshot()
            XCTAssertEqual(snapshot.drafts.map(\.id), [draft.id])
            XCTAssertEqual(snapshot.templates, [template])
        }
    }

    func testReviewedTemplateUpdateKeepsIdentityAndRejectsStaleReview() throws {
        try withStore { store in
            let initial = ContentTemplate(name: "Initial", text: "Old")
            let other = ContentTemplate(name: "Other", text: "Unchanged")
            try store.saveTemplate(initial)
            try store.saveTemplate(other)
            var edited = initial
            edited.text = "New"
            XCTAssertEqual(try store.saveReviewedTemplate(edited, replacing: initial), edited)
            XCTAssertThrowsError(try store.saveReviewedTemplate(initial, replacing: initial)) {
                XCTAssertEqual($0 as? CRMError, .stale)
            }
            XCTAssertEqual(try store.workspaceSnapshot().templates, [edited, other])
            var invalid = edited
            invalid.name = " "
            XCTAssertThrowsError(try store.saveReviewedTemplate(invalid, replacing: edited))
            let different = ContentTemplate(name: "Different", text: "Different")
            XCTAssertThrowsError(try store.saveReviewedTemplate(different, replacing: edited))
            try store.deleteReviewedTemplate(edited)
            XCTAssertThrowsError(try store.saveReviewedTemplate(edited, replacing: edited))
            XCTAssertEqual(try store.workspaceSnapshot().templates, [other])
        }
    }
}
