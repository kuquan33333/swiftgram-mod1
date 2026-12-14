import Foundation
import XCTest
@testable import SGToolsCore

final class CRMReviewedLinkTests: XCTestCase {
    func testLinkChangeRevokesOldGrantsAndRejectsConflicts() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CRMStore(directory: directory, accountID: 1)
        var original = CRMCustomer(accountID: 1, name: "Reviewed")
        original.peerID = 5
        original.consent["reply"] = CRMConsent(status: .granted, evidence: "previous identity")
        original.consent["campaign"] = CRMConsent(status: .revoked, evidence: "withdrawn")
        var other = CRMCustomer(accountID: 1, name: "Other")
        other.peerID = 7
        try store.insert([original, other])
        XCTAssertThrowsError(try store.linkReviewedPeer(id: original.id, revision: 0, peerID: 7))
        let unchanged = try store.linkReviewedPeer(id: original.id, revision: 0, peerID: 5)
        XCTAssertNotNil(unchanged.consent["reply"])
        let changed = try store.linkReviewedPeer(id: original.id, revision: 0, peerID: 9)
        XCTAssertEqual(changed.peerID, 9)
        XCTAssertNil(changed.consent["reply"])
        XCTAssertEqual(changed.consent["campaign"]?.status, .revoked)
        XCTAssertThrowsError(try store.linkReviewedPeer(id: original.id, revision: 0, peerID: 10))
        XCTAssertThrowsError(try CRMStore(directory: directory, accountID: 2).linkReviewedPeer(id: original.id, revision: 1, peerID: 10))
    }
}
