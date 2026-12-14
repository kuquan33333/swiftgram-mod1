import XCTest
@testable import SGToolsCore

final class CRMReviewPolicyTests: XCTestCase {
    func testMergeDoesNotMoveVerifiedIdentity() {
        XCTAssertTrue(CRMReviewPolicy.allowsMerge(primaryPeerID: nil, duplicatePeerID: nil))
        XCTAssertTrue(CRMReviewPolicy.allowsMerge(primaryPeerID: 42, duplicatePeerID: nil))
        XCTAssertTrue(CRMReviewPolicy.allowsMerge(primaryPeerID: 42, duplicatePeerID: 42))
        XCTAssertFalse(CRMReviewPolicy.allowsMerge(primaryPeerID: nil, duplicatePeerID: 42))
        XCTAssertFalse(CRMReviewPolicy.allowsMerge(primaryPeerID: 42, duplicatePeerID: 43))
    }

    func testUnlinkedGrantIsNeverRetained() {
        XCTAssertFalse(CRMReviewPolicy.retainsPrimaryGrant(peerID: nil))
        XCTAssertFalse(CRMReviewPolicy.retainsPrimaryGrant(peerID: 0))
        XCTAssertTrue(CRMReviewPolicy.retainsPrimaryGrant(peerID: 42))
    }

    func testPageRangeClampsExtremeInputs() {
        XCTAssertEqual(CRMReviewPolicy.pageRange(count: 3, offset: 1, limit: Int.max), 1..<3)
        XCTAssertEqual(CRMReviewPolicy.pageRange(count: 3, offset: Int.max, limit: Int.max), 3..<3)
        XCTAssertEqual(CRMReviewPolicy.pageRange(count: 3, offset: Int.min, limit: 2), 0..<2)
        XCTAssertEqual(CRMReviewPolicy.pageRange(count: 3, offset: 1, limit: Int.min), 1..<1)
        XCTAssertEqual(CRMReviewPolicy.pageRange(count: 0, offset: 1, limit: 2), 0..<0)
    }
}
