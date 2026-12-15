import Foundation
import XCTest
@testable import SGToolsCore

final class InboxInboundBatchTests: XCTestCase {
    private func withStore(_ body: (InboxStore) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(InboxStore(directory: directory, accountID: 1))
    }

    private func event(_ peer: Int64, _ id: Int64, _ time: TimeInterval) -> InboxStore.InboundEvent {
        InboxStore.InboundEvent(peerID: peer, messageID: id, date: Date(timeIntervalSince1970: time))
    }

    func testBatchDeduplicationAndIdempotence() throws {
        try withStore { store in
            let events = [event(10, 1, 100), event(10, 2, 200), event(20, 1, 150), event(10, 2, 200)]
            XCTAssertEqual(try store.recordInboundBatch(events), 3)
            let before = try store.entries()
            XCTAssertEqual(before.count, 2)
            XCTAssertEqual(before.first(where: { $0.peerID == 10 })?.lastInboundMessageID, 2)
            XCTAssertEqual(try store.recordInboundBatch(events), 0)
            XCTAssertEqual(try store.entries(), before)
        }
    }

    func testDelayedEventDoesNotReopenCompletedConversation() throws {
        try withStore { store in
            _ = try store.recordInboundBatch([event(10, 2, 200)])
            let entry = try XCTUnwrap(store.entries().first)
            let done = try store.update(id: entry.id, revision: entry.revision, status: .done,
                                        now: Date(timeIntervalSince1970: 250))
            XCTAssertEqual(try store.recordInboundBatch([event(10, 1, 100)]), 1)
            let delayed = try XCTUnwrap(store.entries().first)
            XCTAssertEqual(delayed.status, .done)
            XCTAssertEqual(delayed.lastInboundMessageID, 2)
            XCTAssertEqual(delayed.updatedAt, done.updatedAt)
            _ = try store.recordInboundBatch([event(10, 3, 300)])
            let newer = try XCTUnwrap(store.entries().first)
            XCTAssertEqual(newer.status, .unanswered)
            XCTAssertEqual(newer.lastInboundMessageID, 3)
        }
    }

    func testSingleEventAPIKeepsCustomerLink() throws {
        try withStore { store in
            let customer = UUID()
            _ = try store.recordInbound(peerID: 10, messageID: 1, customerID: customer)
            _ = try store.recordInboundBatch([event(10, 2, 400)])
            XCTAssertEqual(try store.entries().first?.customerID, customer)
            XCTAssertEqual(try store.entries().first?.accountID, 1)
        }
    }

    func testBoundedHistoryAndOversizedBatch() throws {
        try withStore { store in
            let events = (0..<600).map { event(10, Int64($0), Double($0)) }
            XCTAssertEqual(try store.recordInboundBatch(events), 600)
            let before = try store.entries()
            XCTAssertEqual(before.first?.seenMessageIDs.count, 500)
            XCTAssertEqual(try store.recordInboundBatch([]), 0)
            XCTAssertThrowsError(try store.recordInboundBatch(Array(repeating: event(20, 1, 0), count: InboxStore.maximumEntries + 1)))
            XCTAssertEqual(try store.entries(), before)
        }
    }
}
