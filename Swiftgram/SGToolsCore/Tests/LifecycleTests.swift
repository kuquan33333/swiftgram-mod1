import Foundation
import XCTest
@testable import SGToolsCore

final class LifecycleTests: XCTestCase {
    func testFlagsPersistenceAndKillSwitch() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ToolsFlagsStore(directory: dir)
        XCTAssertFalse(store.isEnabled(.crm))
        try store.save(ToolsFeatureFlags(masterEnabled: true, enabledModules: [.crm, .ai]))
        XCTAssertTrue(store.isEnabled(.crm))
        XCTAssertFalse(store.isEnabled(.bot))
        try store.killSwitch()
        XCTAssertFalse(store.isEnabled(.crm))
        XCTAssertEqual(try store.flags().enabledModules, [.crm, .ai])
    }
    func testPurgeOnlyOwnAccount() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dirs = AccountLifecycle.Directories(ledger: dir, crm: dir, inbox: dir, content: dir,
                                                automation: dir, groups: dir, aiUsage: dir)
        try CRMStore(directory: dir, accountID: 1).insert([CRMCustomer(accountID: 1, name: "An")])
        try CRMStore(directory: dir, accountID: 2).insert([CRMCustomer(accountID: 2, name: "Binh")])
        try AccountLifecycle.purge(accountID: 1, directories: dirs)
        XCTAssertTrue(try CRMStore(directory: dir, accountID: 1).customers().isEmpty)
        XCTAssertEqual(try CRMStore(directory: dir, accountID: 2).customers().count, 1)
    }

    func testPurgeIncludesStoryTakeoverAndMetadata() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dirs = AccountLifecycle.Directories(ledger: dir, crm: dir, inbox: dir, content: dir,
                                                automation: dir, groups: dir, aiUsage: dir, metadata: dir)
        let a = StoryPlanStore(directory: dir, accountID: 1)
        let b = StoryPlanStore(directory: dir, accountID: 2)
        let first = StoryPlan(accountID: 1)
        let second = StoryPlan(accountID: 2)
        try a.save(first)
        try b.save(second)
        let ta = TakeoverStore(directory: dir, accountID: 1)
        let tb = TakeoverStore(directory: dir, accountID: 2)
        try ta.set(12, takenOver: true)
        try tb.set(12, takenOver: true)
        let meta = ToolsAccountMetaStore(directory: dir)
        try meta.set(ToolsAccountMeta(label: "A"), for: 1)
        try meta.set(ToolsAccountMeta(label: "B"), for: 2)
        try AccountLifecycle.purge(accountID: 1, directories: dirs)
        XCTAssertTrue(try a.load().isEmpty)
        XCTAssertTrue(try ta.peers().isEmpty)
        XCTAssertNil(try meta.all()[1])
        XCTAssertEqual(try b.load(), [second])
        XCTAssertEqual(try tb.peers(), [12])
        XCTAssertEqual(try meta.all()[2]?.label, "B")
    }
}
