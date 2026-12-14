import XCTest
@testable import SGToolsCore

final class CRMTests: XCTestCase {
    private func withStore(_ body: (URL, CRMStore) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try body(url, CRMStore(directory: url, accountID: 1))
    }
    func testCRUDAndIsolation() throws {
        try withStore { url, store in
            XCTAssertTrue(try store.customers().isEmpty)
            var c = CRMCustomer(accountID: 1, name: " Nguyễn An "); c.labels = ["VIP", "VIP"]; c.stage = .vip
            try store.insert([c]); let loaded = try XCTUnwrap(store.customers(query: "nguyen", stage: .vip, label: "VIP").first)
            XCTAssertEqual(loaded.name, "Nguyễn An"); XCTAssertEqual(loaded.labels, ["VIP"])
            XCTAssertTrue(try CRMStore(directory: url, accountID: 2).customers().isEmpty)
            var edited = loaded; edited.notes = "note"; let saved = try store.update(edited)
            XCTAssertEqual(saved.revision, 1); XCTAssertThrowsError(try store.update(loaded))
            XCTAssertThrowsError(try store.delete(id: saved.id, revision: 0)); try store.delete(id: saved.id, revision: 1)
            XCTAssertTrue(try store.customers().isEmpty)
        }
    }
    func testAtomicBatchAndPeerUniqueness() throws {
        try withStore { _, store in
            var a = CRMCustomer(accountID: 1, name: "A"); a.peerID = 42
            var b = CRMCustomer(accountID: 1, name: "B"); b.peerID = 42
            XCTAssertThrowsError(try store.insert([a, b])); XCTAssertTrue(try store.customers().isEmpty)
            XCTAssertThrowsError(try store.insert([a, CRMCustomer(accountID: 2, name: "C")]))
            XCTAssertTrue(try store.customers().isEmpty); try store.insert([a]); XCTAssertThrowsError(try store.insert([b]))
        }
    }
    func testCorruptAndFutureSnapshotPreserved() throws {
        try withStore { url, store in
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let file = url.appendingPathComponent("crm-1.json")
            for raw in ["bad", "{\"version\":2,\"accountID\":1,\"customers\":[]}"] {
                let data = Data(raw.utf8); try data.write(to: file)
                XCTAssertThrowsError(try store.insert([CRMCustomer(accountID: 1, name: "A")]))
                XCTAssertEqual(try Data(contentsOf: file), data)
            }
        }
    }
    func testConsentIsPurposeScopedAndExpires() {
        let t = Date(timeIntervalSince1970: 100)
        var c = CRMCustomer(accountID: 1, name: "A", now: t)
        c.consent["support"] = CRMConsent(status: .granted, evidence: "request", recordedAt: t, expiresAt: t.addingTimeInterval(10))
        XCTAssertTrue(c.consent["support"]!.isGranted(at: t)); XCTAssertNil(c.consent["marketing"])
        XCTAssertFalse(c.consent["support"]!.isGranted(at: t.addingTimeInterval(10)))
        XCTAssertFalse(CRMConsent(status: .revoked, evidence: "request", recordedAt: t).isGranted(at: t))
    }
    func testCSVPreviewQuotesDuplicatesAndInvalidRows() throws {
        let csv = "\u{FEFF}name,phone,notes\r\n\"A, B\",123,\"line1\r\nline2 \"\"quoted\"\"\"\r\nC,123,n\r\n,555,n\r\nD,777"
        let result = try CRMCSV.preview(Data(csv.utf8), accountID: 1, existing: [])
        XCTAssertEqual(result.customers.count, 1); XCTAssertEqual(result.customers.first?.notes, "line1\r\nline2 \"quoted\"")
        XCTAssertEqual(result.duplicateRows, [3]); XCTAssertEqual(result.invalidRows, [4, 5]); XCTAssertTrue(result.customers[0].consent.isEmpty)
    }
    func testCSVInvalidAndFormulaExport() throws {
        for csv in ["name,name\nA,B", "name\n\"unclosed", "name\n\"A\"oops"] { XCTAssertThrowsError(try CRMCSV.preview(Data(csv.utf8), accountID: 1, existing: [])) }
        XCTAssertThrowsError(try CRMCSV.preview(Data(count: CRMCSV.maximumBytes + 1), accountID: 1, existing: []))
        var c = CRMCustomer(accountID: 1, name: "=1+2"); c.phone = "+123"; c.notes = "  @cmd"
        let csv = String(decoding: try CRMCSV.export([c], accountID: 1), as: UTF8.self)
        XCTAssertTrue(csv.contains("\"'=1+2\"")); XCTAssertTrue(csv.contains("\"'+123\"")); XCTAssertTrue(csv.contains("\"'  @cmd\""))
        XCTAssertThrowsError(try CRMCSV.export([c], accountID: 2))
    }
}
