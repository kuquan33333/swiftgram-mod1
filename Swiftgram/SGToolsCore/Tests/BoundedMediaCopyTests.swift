import Foundation
import XCTest
@testable import SGToolsCore

final class BoundedMediaCopyTests: XCTestCase {
    func testCopiesAcrossChunkBoundaries() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        let destination = root.appendingPathComponent("destination")
        let data = Data(repeating: 0x5a, count: BoundedMediaCopy.chunkSize * 3 + 17)
        try data.write(to: source)
        try BoundedMediaCopy.copy(source: source, destination: destination, expectedBytes: data.count)
        XCTAssertEqual(try Data(contentsOf: destination), data)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: root.path)), Set(["source", "destination"]))
    }

    func testRejectsShortAndGrownSourcesAndPreservesExistingFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        let destination = root.appendingPathComponent("destination")
        try Data([1, 2, 3]).write(to: source)
        XCTAssertThrowsError(try BoundedMediaCopy.copy(source: source, destination: destination, expectedBytes: 2))
        XCTAssertThrowsError(try BoundedMediaCopy.copy(source: source, destination: destination, expectedBytes: 4))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        try Data([9]).write(to: destination)
        XCTAssertThrowsError(try BoundedMediaCopy.copy(source: source, destination: destination, expectedBytes: 3))
        XCTAssertEqual(try Data(contentsOf: destination), Data([9]))
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: root.path)), Set(["source", "destination"]))
    }
}
