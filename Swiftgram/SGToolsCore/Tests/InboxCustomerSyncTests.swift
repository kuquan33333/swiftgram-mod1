import Foundation
import XCTest
@testable import SGToolsCore

final class InboxCustomerSyncTests: XCTestCase {
    private func withStore(_ body: (InboxStore) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(InboxStore(directory: directory, accountID: 1))
    }

    private func customer(_ peer: Int64?, account: Int64 = 1) -> CRMCustomer {
        var value = CRMCustomer(accountID: account, name: "Synthetic customer")
        value.peerID = peer
        return value
    }

    func testNewLinksAreNotInboundMessagesAndRepeatedSyncDoesNotChangeRevision() throws {
        try withStore { store in
            let a = customer(10)
            let unlinked = customer(nil)
            try store.syncCustomers([a, unlinked])
            let first = try store.entries()
            XCTAssertEqual(first.count, 1)
            XCTAssertEqual(first.first?.customerID, a.id)
            XCTAssertEqual(first.first?.status, .inProgress)
            XCTAssertNil(first.first?.lastInboundAt)
            XCTAssertNil(first.first?.lastInboundMessageID)
            try store.syncCustomers([a, unlinked])
            XCTAssertEqual(try store.entries(), first)
        }
    }

    func testDetachPreservesConversationStateAndRealInboundMetadata() throws {
        try withStore { store in
            let a = customer(20)
            let date = Date(timeIntervalSince1970: 100)
            _ = try store.recordInbound(peerID: 20, messageID: 3, at: date)
            try store.syncCustomers([a])
            let before = try XCTUnwrap(store.entries().first)
            _ = try store.update(id: before.id, revision: before.revision, status: .done, labels: ["reviewed"])
            try store.syncCustomers([])
            let after = try XCTUnwrap(store.entries().first)
            XCTAssertNil(after.customerID)
            XCTAssertEqual(after.id, before.id)
            XCTAssertEqual(after.status, .done)
            XCTAssertEqual(after.labels, ["reviewed"])
            XCTAssertEqual(after.lastInboundAt, date)
            XCTAssertEqual(after.lastInboundMessageID, 3)
        }
    }

    func testWrongAccountDoesNotModifySnapshot() throws {
        try withStore { store in
            let a = customer(10)
            try store.syncCustomers([a])
            let before = try store.entries()
            XCTAssertThrowsError(try store.syncCustomers([customer(30, account: 2)])) {
                XCTAssertEqual($0 as? CRMError, .wrongAccount)
            }
            XCTAssertEqual(try store.entries(), before)
        }
    }

    func testDuplicatePeerDoesNotModifySnapshot() throws {
        try withStore { store in
            try store.syncCustomers([customer(10)])
            let before = try store.entries()
            XCTAssertThrowsError(try store.syncCustomers([customer(20), customer(20)])) {
                XCTAssertEqual($0 as? CRMError, .duplicate)
            }
            XCTAssertEqual(try store.entries(), before)
        }
    }
}
