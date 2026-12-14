import Foundation
import XCTest
@testable import SGToolsCore

final class CRMRestoreReviewTests: XCTestCase {
    func testRestoreSkipsExistingAndNeverRevivesConsentOrPeer() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = CRMStore(directory: dir, accountID: 1)
        var existing = CRMCustomer(accountID: 1, name: "Existing")
        existing.consent["reply"] = CRMConsent(status: .granted, evidence: "old")
        var missing = CRMCustomer(accountID: 1, name: "Missing")
        missing.peerID = 42
        missing.consent["reply"] = CRMConsent(status: .granted, evidence: "old")
        missing.consent["campaign"] = CRMConsent(status: .revoked, evidence: "withdrawn")
        try store.insert([existing, missing])
        let backup = try store.backupData()
        _ = try store.setConsent(id: existing.id, revision: 0, purpose: "reply",
                                 consent: CRMConsent(status: .revoked, evidence: "new"))
        try store.delete(id: missing.id, revision: 0)
        let preview = try store.previewRestore(backup)
        XCTAssertEqual(preview.readyCount, 1)
        XCTAssertEqual(preview.skippedCount, 1)
        XCTAssertEqual(try store.customers().count, 1)
        try store.confirmRestore(preview)
        let restored = try XCTUnwrap(try store.customers().first { $0.id == missing.id })
        XCTAssertNil(restored.peerID)
        XCTAssertNil(restored.consent["reply"])
        XCTAssertEqual(restored.consent["campaign"]?.status, .revoked)
        XCTAssertEqual(try store.customers().first { $0.id == existing.id }?.consent["reply"]?.status, .revoked)
        XCTAssertEqual(try store.previewRestore(backup).readyCount, 0)
    }

    func testRestoreRejectsWrongAccountAndStalePreview() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = CRMStore(directory: dir, accountID: 1)
        let customer = CRMCustomer(accountID: 1, name: "Backup")
        try store.insert([customer])
        let backup = try store.backupData()
        try store.delete(id: customer.id, revision: 0)
        let preview = try store.previewRestore(backup)
        let other = CRMStore(directory: dir, accountID: 2)
        XCTAssertThrowsError(try other.previewRestore(backup))
        XCTAssertThrowsError(try other.confirmRestore(preview))
        try store.insert([CRMCustomer(accountID: 1, name: "New")])
        XCTAssertThrowsError(try store.confirmRestore(preview))
        XCTAssertEqual(try store.customers().map(\.name), ["New"])
    }
}
