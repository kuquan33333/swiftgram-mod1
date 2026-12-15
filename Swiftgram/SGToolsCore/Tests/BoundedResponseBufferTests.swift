import Foundation
import XCTest
@testable import SGToolsCore

final class BoundedResponseBufferTests: XCTestCase {
    func testUnknownLengthAndExactLimit() {
        var buffer = BoundedResponseBuffer(maximumBytes: 4)
        XCTAssertTrue(buffer.accept(statusCode: 200, expectedBytes: -1))
        XCTAssertTrue(buffer.append(Data([1, 2])))
        XCTAssertTrue(buffer.append(Data([3, 4])))
        XCTAssertEqual(buffer.completedBody(), Data([1, 2, 3, 4]))
    }

    func testOverLimitDiscardsAndCannotResume() {
        var buffer = BoundedResponseBuffer(maximumBytes: 3)
        XCTAssertTrue(buffer.accept(statusCode: 200, expectedBytes: -1))
        XCTAssertTrue(buffer.append(Data([1, 2])))
        XCTAssertFalse(buffer.append(Data([3, 4])))
        XCTAssertTrue(buffer.rejected)
        XCTAssertNil(buffer.completedBody())
        XCTAssertFalse(buffer.append(Data([1])))
    }

    func testRejectsLargeDeclaredBodyAndNonSuccessStatus() {
        var oversized = BoundedResponseBuffer(maximumBytes: 10)
        XCTAssertFalse(oversized.accept(statusCode: 200, expectedBytes: 11))
        XCTAssertNil(oversized.completedBody())
        var unauthorized = BoundedResponseBuffer(maximumBytes: 10)
        XCTAssertFalse(unauthorized.accept(statusCode: 401, expectedBytes: 1))
        XCTAssertNil(unauthorized.completedBody())
    }
}
