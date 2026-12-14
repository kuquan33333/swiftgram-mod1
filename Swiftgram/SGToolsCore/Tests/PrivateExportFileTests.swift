import Foundation
import XCTest
@testable import SGToolsCore

final class PrivateExportFileTests: XCTestCase {
    func testIndependentExportsAndCleanup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try PrivateExportFile.create(Data("one".utf8), fileExtension: "csv", root: root)
        let b = try PrivateExportFile.create(Data("two".utf8), fileExtension: "csv", root: root)
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(try Data(contentsOf: a), Data("one".utf8))
        XCTAssertEqual(try Data(contentsOf: b), Data("two".utf8))
        try PrivateExportFile.remove(a, root: root)
        try PrivateExportFile.remove(a, root: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: b.path))
        XCTAssertThrowsError(try PrivateExportFile.remove(b, root: root.appendingPathComponent("wrong")))
        XCTAssertThrowsError(try PrivateExportFile.create(Data(), fileExtension: "../bad", root: root))
    }
}
