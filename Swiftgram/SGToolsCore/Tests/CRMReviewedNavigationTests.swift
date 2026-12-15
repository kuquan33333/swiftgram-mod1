import Foundation
import XCTest
@testable import SGToolsCore

final class CRMReviewedNavigationTests: XCTestCase {
    func testReviewedLinkRequiresExactCustomerAndPeer() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CRMStore(directory: directory, accountID: 1)
        let first = CRMCustomer(accountID: 1, name: "First")
        let second = CRMCustomer(accountID: 1, name: "Second")
        try store.insert([first, second])
        let linked = try store.linkReviewedPeer(id: first.id, revision: first.revision, peerID: 10)
        XCTAssertEqual(try store.customerForReviewedLink(id: first.id, peerID: 10), linked)
        XCTAssertThrowsError(try store.customerForReviewedLink(id: second.id, peerID: 10)) {
            XCTAssertEqual($0 as? CRMError, .stale)
        }
        XCTAssertThrowsError(try store.customerForReviewedLink(id: first.id, peerID: 0)) {
            XCTAssertEqual($0 as? CRMError, .invalid)
        }
        let moved = try store.linkReviewedPeer(id: first.id, revision: linked.revision, peerID: 20)
        XCTAssertThrowsError(try store.customerForReviewedLink(id: first.id, peerID: 10)) {
            XCTAssertEqual($0 as? CRMError, .stale)
        }
        XCTAssertEqual(try store.customerForReviewedLink(id: first.id, peerID: 20), moved)
        XCTAssertThrowsError(try CRMStore(directory: directory, accountID: 2).customerForReviewedLink(id: first.id, peerID: 20)) {
            XCTAssertEqual($0 as? CRMError, .missing)
        }
        try store.delete(id: first.id, revision: moved.revision)
        XCTAssertThrowsError(try store.customerForReviewedLink(id: first.id, peerID: 20)) {
            XCTAssertEqual($0 as? CRMError, .missing)
        }
    }

    func testNativePeerLookupIsReadOnlyAndAccountScoped() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CRMStore(directory: directory, accountID: 1)
        XCTAssertNil(try store.customerForPeer(10))
        var linked = CRMCustomer(accountID: 1, name: "Native chat")
        linked.peerID = 10
        try store.insert([linked])
        XCTAssertEqual(try store.customerForPeer(10), linked)
        XCTAssertNil(try store.customerForPeer(20))
        XCTAssertNil(try CRMStore(directory: directory, accountID: 2).customerForPeer(10))
        XCTAssertThrowsError(try store.customerForPeer(0))
        var duplicate = CRMCustomer(accountID: 1, name: "Duplicate")
        duplicate.peerID = 10
        XCTAssertThrowsError(try store.insert([duplicate]))
        XCTAssertEqual(try store.customers(), [linked])
        XCTAssertTrue(try XCTUnwrap(store.customerForPeer(10)).consent.isEmpty)
    }

}
