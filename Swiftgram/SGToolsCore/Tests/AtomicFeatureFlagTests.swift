import Foundation
import XCTest
@testable import SGToolsCore

final class AtomicFeatureFlagTests: XCTestCase {
    func testIndependentModuleEditsAndExplicitMasterEnable() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = ToolsFlagsStore(directory: directory)
        let second = ToolsFlagsStore(directory: directory)
        XCTAssertFalse(try first.flags().masterEnabled)
        XCTAssertFalse(try first.setModule(.crm, enabled: true).masterEnabled)
        XCTAssertEqual(try second.setModule(.inbox, enabled: true).enabledModules, [.crm, .inbox])
        XCTAssertEqual(try first.enableMaster().enabledModules, [.crm, .inbox])
        XCTAssertEqual(try second.setModule(.crm, enabled: false).enabledModules, [.inbox])
        try first.killSwitch()
        let stopped = try second.setModule(.task, enabled: true)
        XCTAssertFalse(stopped.masterEnabled)
        XCTAssertEqual(stopped.enabledModules, [.inbox, .task])
        XCTAssertTrue(first.isStoppedInProcess())
        let active = try second.enableMaster()
        XCTAssertTrue(active.masterEnabled)
        XCTAssertEqual(active.enabledModules, [.inbox, .task])
        XCTAssertFalse(first.isStoppedInProcess())
    }

    func testDamagedFlagFileDoesNotPermitEnableOrModuleEdit() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ToolsFlagsStore(directory: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let damaged = Data("broken".utf8)
        let file = directory.appendingPathComponent("flags.json")
        try damaged.write(to: file)
        XCTAssertThrowsError(try store.setModule(.crm, enabled: true))
        XCTAssertThrowsError(try store.enableMaster())
        XCTAssertTrue(store.isStoppedInProcess())
        XCTAssertFalse(store.isEnabled(.crm))
        XCTAssertEqual(try Data(contentsOf: file), damaged)
    }
}
