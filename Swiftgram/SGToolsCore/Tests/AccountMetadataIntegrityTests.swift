import Foundation
import XCTest
@testable import SGToolsCore

final class AccountMetadataIntegrityTests: XCTestCase {
    func testNonCanonicalIDsAreRejectedWithoutChangingData() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("account-meta.json")
        let data = Data(#"{"version":1,"entries":{"1":{"label":"A","group":""},"01":{"label":"B","group":""}}}"#.utf8)
        try data.write(to: file)
        let store = ToolsAccountMetaStore(directory: root)
        XCTAssertThrowsError(try store.all()) { XCTAssertEqual($0 as? ToolsStoreError, .invalidSnapshot) }
        XCTAssertThrowsError(try store.set(ToolsAccountMeta(label: "C"), for: 2))
        XCTAssertEqual(try Data(contentsOf: file), data)
    }
    func testMetadataRemoveAndIsolation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ToolsAccountMetaStore(directory: root)
        try store.set(ToolsAccountMeta(label: " A ", group: " Team "), for: 1)
        try store.set(ToolsAccountMeta(label: "B"), for: 2)
        XCTAssertEqual(try store.all()[1], ToolsAccountMeta(label: "A", group: "Team"))
        try store.remove(accountID: 1)
        XCTAssertNil(try store.all()[1])
        XCTAssertEqual(try store.all()[2]?.label, "B")
    }
}
