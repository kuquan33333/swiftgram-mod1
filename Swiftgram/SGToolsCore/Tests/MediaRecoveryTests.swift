import Foundation
import XCTest
@testable import SGToolsCore

final class MediaRecoveryTests: XCTestCase {
    func testRecoveryOnlyRemovesReservedStagingInCurrentAccount() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("file.sgpart")
        try Data([1, 2, 3]).write(to: source)
        let a = AccountMediaLibrary(base: root, accountID: 1)
        let b = AccountMediaLibrary(base: root, accountID: 2)
        let legacy = try a.importFile(source)
        let other = try b.importFile(source)
        let staging = ".sg-import-" + UUID().uuidString + ".sgpart"
        let abandoned = root.appendingPathComponent("account-1").appendingPathComponent(staging)
        let foreign = root.appendingPathComponent("account-2").appendingPathComponent(staging)
        try Data([9]).write(to: abandoned)
        try Data([8]).write(to: foreign)
        XCTAssertThrowsError(try a.resolve(staging))
        let fresh = try a.importFile(source)
        XCTAssertFalse(FileManager.default.fileExists(atPath: abandoned.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: foreign.path))
        XCTAssertEqual(try Data(contentsOf: a.resolve(legacy)), Data([1, 2, 3]))
        XCTAssertEqual(try Data(contentsOf: a.resolve(fresh)), Data([1, 2, 3]))
        XCTAssertEqual(try Data(contentsOf: b.resolve(other)), Data([1, 2, 3]))
    }

    func testDoesNotFollowStagingSymlink() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("file")
        try Data([1]).write(to: source)
        let a = AccountMediaLibrary(base: root, accountID: 1)
        _ = try a.importFile(source)
        let staging = root.appendingPathComponent("account-1").appendingPathComponent(".sg-import-" + UUID().uuidString + ".sgpart")
        try FileManager.default.createSymbolicLink(at: staging, withDestinationURL: source)
        XCTAssertThrowsError(try a.importFile(source))
        XCTAssertEqual(try Data(contentsOf: source), Data([1]))
    }
}
