import XCTest
@testable import SGToolsCore

final class CRMImportTests: XCTestCase {
    private func withStore(_ body: (CRMStore) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try body(CRMStore(directory: url, accountID: 1))
    }
    private func candidate(_ name: String, phone: String, account: Int64 = 1) -> CRMCustomer {
        var c = CRMCustomer(accountID: account, name: name)
        c.source = "csv"; c.phone = phone; return c
    }
    func testConfirmedBatchRejectsDuplicateAfterPreviewWithoutPartialWrite() throws {
        try withStore { store in
            let first = candidate("First", phone: "123")
            let second = candidate("Second", phone: "456")
            try store.insert([candidate("Existing", phone: "4 5 6")])
            XCTAssertThrowsError(try store.insertImported([first, second])) { XCTAssertEqual($0 as? CRMError, .duplicate) }
            XCTAssertEqual(try store.customers().map(\.name), ["Existing"])
            try store.insertImported([first])
            XCTAssertEqual(try store.customers().count, 2)
        }
    }
    func testBatchRejectsInternalDuplicateAndWrongAccount() throws {
        try withStore { store in
            let first = candidate("First", phone: "123")
            XCTAssertThrowsError(try store.insertImported([first, candidate("Second", phone: "123")]))
            XCTAssertThrowsError(try store.insertImported([first, candidate("Other", phone: "456", account: 2)])) { XCTAssertEqual($0 as? CRMError, .wrongAccount) }
            XCTAssertTrue(try store.customers().isEmpty)
        }
    }
    func testImportedRecordsCannotGrantConsentOrAttachPeer() throws {
        try withStore { store in
            var c = candidate("First", phone: "123")
            c.consent["marketing"] = CRMConsent(status: .granted, evidence: "synthetic")
            XCTAssertThrowsError(try store.insertImported([c]))
            c.consent = [:]; c.peerID = 42
            XCTAssertThrowsError(try store.insertImported([c]))
            XCTAssertTrue(try store.customers().isEmpty)
        }
    }
}
