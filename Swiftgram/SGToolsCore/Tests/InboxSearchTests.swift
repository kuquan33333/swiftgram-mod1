import XCTest
@testable import SGToolsCore

final class InboxSearchTests: XCTestCase {
    func testVietnameseAndMultipleFields() {
        let search = InboxSearch(query: "  NGUYEN   DUY vip ")
        XCTAssertTrue(search.matches(name: "Nguyễn Đức Duy", peerID: 123, labels: ["VIP"]))
        XCTAssertFalse(search.matches(name: "Nguyễn Đức Duy", peerID: 123, labels: ["Mới"]))
        XCTAssertTrue(InboxSearch(query: "duc").matches(name: "Đức", peerID: 123, labels: []))
    }

    func testIDLabelAndEmptyQuery() {
        XCTAssertTrue(InboxSearch(query: "123").matches(name: nil, peerID: 12345, labels: []))
        XCTAssertTrue(InboxSearch(query: "cham soc").matches(name: nil, peerID: 1, labels: ["Chăm sóc"]))
        XCTAssertFalse(InboxSearch(query: "missing").matches(name: nil, peerID: 1, labels: []))
        XCTAssertTrue(InboxSearch(query: " \n ").matches(name: nil, peerID: 1, labels: []))
    }
}
