import Foundation
import XCTest
@testable import SGToolsCore

final class FeatureStopTests: XCTestCase {
    func testStaleModuleSaveCannotEnableMaster() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = ToolsFlagsStore(directory: directory)
        let second = ToolsFlagsStore(directory: directory)
        let enabled = ToolsFeatureFlags(masterEnabled: true, enabledModules: [.crm])
        try first.save(enabled)
        let stale = try second.flags()
        try first.killSwitch()
        XCTAssertTrue(second.isStoppedInProcess())
        XCTAssertFalse(second.isEnabled(.crm))
        var edit = stale
        edit.enabledModules.insert(.ai)
        XCTAssertFalse(try second.save(edit, allowEnable: false).masterEnabled)
        XCTAssertFalse(first.isEnabled(.ai))
        XCTAssertEqual(try first.flags().enabledModules, [.crm, .ai])
        try first.save(edit, allowEnable: true)
        XCTAssertFalse(second.isStoppedInProcess())
        XCTAssertTrue(second.isEnabled(.ai))
    }

    func testCorruptStopRemainsFailClosed() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ToolsFlagsStore(directory: directory)
        let enabled = ToolsFeatureFlags(masterEnabled: true, enabledModules: [.crm])
        try store.save(enabled)
        let file = directory.appendingPathComponent("flags.json")
        let broken = Data("invalid".utf8)
        try broken.write(to: file)
        XCTAssertThrowsError(try store.killSwitch())
        XCTAssertTrue(store.isStoppedInProcess())
        XCTAssertFalse(store.isEnabled(.crm))
        XCTAssertEqual(try Data(contentsOf: file), broken)
        XCTAssertThrowsError(try store.save(enabled, allowEnable: false))
        XCTAssertFalse(store.isEnabled(.crm))
    }
}
