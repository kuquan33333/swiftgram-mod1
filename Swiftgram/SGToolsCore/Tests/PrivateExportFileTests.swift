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
        try PrivateExportFile.remove(b, root: root)
    }

    func testExpiryPreservesActiveAndUnrelatedFiles() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let active = try PrivateExportFile.create(Data("active".utf8), fileExtension: "json", root: root)
        let now = Date()
        let old = now.addingTimeInterval(-48 * 3600)
        func fixture(_ name: String, file: String, date: Date) throws -> URL {
            let directory = root.appendingPathComponent(name)
            try fm.createDirectory(at: directory, withIntermediateDirectories: false)
            let item = directory.appendingPathComponent(file)
            try Data("fixture".utf8).write(to: item)
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: item.path)
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: directory.path)
            return item
        }
        let expired = try fixture("sg-export-" + UUID().uuidString, file: "export.csv", date: old)
        let recent = try fixture("sg-export-" + UUID().uuidString, file: "export.xlsx", date: now)
        let unrelated = try fixture("other-" + UUID().uuidString, file: "export.csv", date: old)
        let unexpected = try fixture("sg-export-" + UUID().uuidString, file: "personal.txt", date: old)
        let newChild = try fixture("sg-export-" + UUID().uuidString, file: "export.json", date: old)
        try fm.setAttributes([.modificationDate: now], ofItemAtPath: newChild.path)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: active.path)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: active.deletingLastPathComponent().path)
        XCTAssertEqual(try PrivateExportFile.removeExpired(root: root, now: now), 1)
        XCTAssertFalse(fm.fileExists(atPath: expired.path))
        for file in [active, recent, unrelated, unexpected, newChild] { XCTAssertTrue(fm.fileExists(atPath: file.path)) }
        XCTAssertThrowsError(try PrivateExportFile.remove(unexpected.deletingLastPathComponent().appendingPathComponent("export.json"), root: root))
        XCTAssertTrue(fm.fileExists(atPath: unexpected.path))
        try PrivateExportFile.remove(active, root: root)
    }

    func testPermissionsAndSymlinkRejection() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let file = try PrivateExportFile.create(Data("private".utf8), fileExtension: "csv", root: root)
        let directory = file.deletingLastPathComponent()
        XCTAssertEqual((try fm.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual((try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let symlink = root.appendingPathComponent("sg-export-" + UUID().uuidString)
        try fm.createSymbolicLink(at: symlink, withDestinationURL: directory)
        XCTAssertThrowsError(try PrivateExportFile.remove(symlink.appendingPathComponent("export.csv"), root: root))
        XCTAssertTrue(fm.fileExists(atPath: file.path))
        try PrivateExportFile.remove(file, root: root)
    }
}
