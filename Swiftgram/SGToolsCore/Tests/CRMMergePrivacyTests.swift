import Foundation
import XCTest
@testable import SGToolsCore

final class CRMMergePrivacyTests: XCTestCase {
    func testMergeNeverMovesDuplicateGrantOrLosesRevocation() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = CRMStore(directory: dir, accountID: 1)
        var primary = CRMCustomer(accountID: 1, name: "Primary")
        primary.peerID = 42
        primary.consent["reply"] = CRMConsent(status: .granted, evidence: "original")
        primary.consent["support"] = CRMConsent(status: .revoked, evidence: "withdrawn")
        var duplicate = CRMCustomer(accountID: 1, name: "Duplicate")
        duplicate.consent["support"] = CRMConsent(status: .granted, evidence: "other")
        duplicate.consent["marketing"] = CRMConsent(status: .granted, evidence: "other")
        duplicate.consent["reply"] = CRMConsent(status: .revoked, evidence: "withdrawn")
        try store.insert([primary, duplicate])
        let merged = try store.merge(primaryID: primary.id, duplicateID: duplicate.id,
                                     primaryRevision: 0, duplicateRevision: 0)
        XCTAssertEqual(merged.peerID, 42)
        XCTAssertEqual(merged.consent["reply"]?.status, .revoked)
        XCTAssertEqual(merged.consent["support"]?.status, .revoked)
        XCTAssertNil(merged.consent["marketing"])
        XCTAssertEqual(try store.customers().count, 1)
    }

    func testMergeRejectsDifferentLinkedIdentityAndLeavesStoreUnchanged() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = CRMStore(directory: dir, accountID: 1)
        var a = CRMCustomer(accountID: 1, name: "A")
        a.peerID = 42
        var b = CRMCustomer(accountID: 1, name: "B")
        b.peerID = 43
        let c = CRMCustomer(accountID: 1, name: "C")
        try store.insert([a, b, c])
        let before = try store.customers()
        XCTAssertThrowsError(try store.merge(primaryID: a.id, duplicateID: b.id, primaryRevision: 0, duplicateRevision: 0))
        XCTAssertThrowsError(try store.merge(primaryID: c.id, duplicateID: b.id, primaryRevision: 0, duplicateRevision: 0))
        XCTAssertEqual(try store.customers(), before)
        XCTAssertEqual(try store.customers(sort: .nameAsc, offset: 1, limit: Int.max).count, 2)
    }

    func testUnlinkedPrimaryDropsLegacyGrant() throws {
        var a = CRMCustomer(accountID: 1, name: "A")
        a.consent["reply"] = CRMConsent(status: .granted, evidence: "legacy")
        let b = CRMCustomer(accountID: 1, name: "B")
        let merged = try CRMStore.mergePreview(primary: a, duplicate: b)
        XCTAssertNil(merged.peerID)
        XCTAssertNil(merged.consent["reply"])
    }
}
