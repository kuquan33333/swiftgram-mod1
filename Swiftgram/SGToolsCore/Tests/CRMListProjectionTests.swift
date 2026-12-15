import XCTest
@testable import SGToolsCore

final class CRMListProjectionTests: XCTestCase {
    private func customer(_ name: String, stage: CRMStage = .new) -> CRMCustomer {
        var customer = CRMCustomer(accountID: 1, name: name)
        customer.stage = stage
        return customer
    }

    func testEmptyAndExtremePageRequests() {
        let empty = CRMListProjection.page(records: [], stage: nil, sort: .original, requestedPage: Int.max)
        XCTAssertEqual(empty.total, 0)
        XCTAssertEqual(empty.index, 0)
        XCTAssertTrue(empty.rows.isEmpty)
        XCTAssertFalse(empty.hasPrevious)
        XCTAssertFalse(empty.hasNext)
    }

    func testFilterAndSortDoNotMutateRecords() {
        let records = [customer("Zoe", stage: .vip), customer("Bob", stage: .new), customer("Amy", stage: .vip)]
        let result = CRMListProjection.page(records: records, stage: .vip, sort: .ascending, requestedPage: 0)
        XCTAssertEqual(result.rows.map(\.name), ["Amy", "Zoe"])
        XCTAssertEqual(result.total, 2)
        XCTAssertEqual(records.map(\.name), ["Zoe", "Bob", "Amy"])
        let reverse = CRMListProjection.page(records: records, stage: .vip, sort: .descending, requestedPage: 0)
        XCTAssertEqual(reverse.rows.map(\.name), ["Zoe", "Amy"])
    }

    func testPaginationClampsAfterFiltering() {
        let records = (0..<65).map { customer("Customer \($0)", stage: $0 == 0 ? .vip : .new) }
        let first = CRMListProjection.page(records: records, stage: nil, sort: .original, requestedPage: Int.min)
        XCTAssertEqual(first.rows.count, 30)
        XCTAssertFalse(first.hasPrevious)
        XCTAssertTrue(first.hasNext)
        let last = CRMListProjection.page(records: records, stage: nil, sort: .original, requestedPage: Int.max)
        XCTAssertEqual(last.index, 2)
        XCTAssertEqual(last.rows.count, 5)
        XCTAssertTrue(last.hasPrevious)
        XCTAssertFalse(last.hasNext)
        let filtered = CRMListProjection.page(records: records, stage: .vip, sort: .original, requestedPage: 2)
        XCTAssertEqual(filtered.index, 0)
        XCTAssertEqual(filtered.rows.count, 1)
    }

    func testDuplicateNamesHaveDeterministicOrder() {
        let a = customer("Same")
        let b = customer("Same")
        let first = CRMListProjection.page(records: [a, b], stage: nil, sort: .ascending, requestedPage: 0)
        let second = CRMListProjection.page(records: [b, a], stage: nil, sort: .ascending, requestedPage: 0)
        XCTAssertEqual(first.rows.map(\.id), second.rows.map(\.id))
    }
}
