import Foundation
import XCTest
@testable import SGToolsCore

final class AccountMediaLibraryTests: XCTestCase {
    func testImportIsolationAndPurge() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let src = root.appendingPathComponent("example.JPG")
        try Data([1,2,3]).write(to: src)
        let a = AccountMediaLibrary(base: root.appendingPathComponent("media"), accountID: 1)
        let b = AccountMediaLibrary(base: root.appendingPathComponent("media"), accountID: 2)
        let x = try a.importFile(src)
        let y = try b.importFile(src)
        XCTAssertNotEqual(x, y)
        XCTAssertTrue(x.hasSuffix(".jpg"))
        XCTAssertEqual(try Data(contentsOf: a.resolve(x)), Data([1,2,3]))
        XCTAssertThrowsError(try b.resolve(x))
        XCTAssertThrowsError(try a.resolve("../\(x)"))
        try a.purge()
        try a.purge()
        XCTAssertThrowsError(try a.resolve(x))
        XCTAssertEqual(try Data(contentsOf: b.resolve(y)), Data([1,2,3]))
    }
    func testRejectsInvalidInputs() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = AccountMediaLibrary(base: root.appendingPathComponent("media"), accountID: 1)
        let file = root.appendingPathComponent("file")
        try Data([1]).write(to: file)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let empty = root.appendingPathComponent("empty")
        try Data().write(to: empty)
        XCTAssertThrowsError(try a.importFile(root))
        XCTAssertThrowsError(try a.importFile(link))
        XCTAssertThrowsError(try a.importFile(empty))
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(AccountMediaLibrary.maximumFileBytes + 1))
        try handle.close()
        XCTAssertThrowsError(try a.importFile(file))
    }
}
