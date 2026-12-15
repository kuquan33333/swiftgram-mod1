import Foundation
import XCTest
@testable import SGToolsCore

final class InboxOverviewProjectionTests: XCTestCase {
    private func row(_ account: Int64, _ peer: Int64, _ seconds: Double, _ status: InboxStatus = .unanswered) -> InboxOverviewConversation {
        InboxOverviewConversation(accountID: account, peerID: peer, status: status, activity: Date(timeIntervalSince1970: seconds), followUp: nil)
    }

    func testAccountAndStatusScopeKeepSamePeerSeparate() {
        let a = row(1, 42, 10), b = row(2, 42, 20, .done), c = row(2, 7, 30)
        XCTAssertEqual(InboxOverviewProjection.recent([a, b, c]), [c, b, a])
        XCTAssertEqual(InboxOverviewProjection.recent([a, b, c], accountID: 2), [c, b])
        XCTAssertEqual(InboxOverviewProjection.recent([a, b, c], status: .unanswered), [c, a])
        XCTAssertEqual(InboxOverviewProjection.recent([a, b, c], accountID: 1, status: .done), [])
    }

    func testStableOrderingAndPagingBounds() {
        let a = row(1, 10, 20), b = row(1, 20, 20), c = row(2, 1, 20)
        XCTAssertEqual(InboxOverviewProjection.recent([c, b, a]), [a, b, c])
        let rows = (0..<41).map { row(1, Int64($0), Double($0)) }
        XCTAssertEqual(InboxOverviewProjection.page(rows, requested: -1).rows.count, 20)
        XCTAssertEqual(InboxOverviewProjection.page(rows, requested: Int.max).index, 2)
        XCTAssertEqual(InboxOverviewProjection.page(rows, requested: Int.max).rows, [rows[40]])
        XCTAssertTrue(InboxOverviewProjection.page([], requested: Int.max).rows.isEmpty)
    }
}
