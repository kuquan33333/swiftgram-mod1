import Foundation
import XCTest
@testable import SGToolsCore

final class CRMPhase3Tests: XCTestCase {
    private func tempDir() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

    func testCSVMappingNotesValidationAndFullExport() throws {
        let longNotes = String(repeating: "a", count: 9000)
        let csv = "ho_ten,sdt,ghi_chu\nAn,0901,ok\nBinh,0902,\(longNotes)\n"
        let preview = try CRMCSV.preview(Data(csv.utf8), accountID: 1, existing: [],
                                          mapping: ["ho_ten": "name", "sdt": "phone", "ghi_chu": "notes"])
        XCTAssertEqual(preview.customers.count, 1)
        XCTAssertEqual(preview.invalidRows, [3])
        var customer = CRMCustomer(accountID: 1, name: "=cmd")
        customer.stage = .vip; customer.labels = ["vip", "hn"]
        customer.followUp = Date(timeIntervalSince1970: 1700000000)
        let exported = try CRMCSV.export([customer], accountID: 1)
        let text = String(decoding: exported, as: UTF8.self)
        XCTAssertTrue(text.contains("stage"))
        XCTAssertTrue(text.contains("'=cmd"))
        let roundTrip = try CRMCSV.preview(exported, accountID: 1, existing: [])
        XCTAssertEqual(roundTrip.customers.first?.stage, .vip)
        XCTAssertEqual(roundTrip.customers.first?.labels, ["hn", "vip"])
        XCTAssertNotNil(roundTrip.customers.first?.followUp)
    }

    func testTXTAndVCardImport() throws {
        let txt = "Nguyen Van A - 0901234567\nTran Thi B\t@tranb\nLe Van C; 0912345678; khach cu\nNguyen Van A - 0901234567\n"
        let preview = try CRMImport.previewTXT(Data(txt.utf8), accountID: 2, existing: [])
        XCTAssertEqual(preview.customers.count, 3)
        XCTAssertEqual(preview.duplicateRows, [4])
        XCTAssertEqual(preview.customers[1].username, "@tranb")
        XCTAssertEqual(preview.customers[2].notes, "khach cu")

        let vcard = """
        BEGIN:VCARD
        VERSION:3.0
        FN:Pham Van D
        TEL;TYPE=CELL:0987654321
        NOTE:Thich san pham X\\, can bao gia
        CATEGORIES:vip,ha-noi
        URL:https://t.me/phamvand
        END:VCARD
        BEGIN:VCARD
        VERSION:4.0
        FN:Hoang Thi E
        TEL:0977777777
        END:VCARD
        """
        let cards = try CRMImport.previewVCard(Data(vcard.utf8), accountID: 2, existing: [])
        XCTAssertEqual(cards.customers.count, 2)
        XCTAssertEqual(cards.customers[0].username, "@phamvand")
        XCTAssertEqual(cards.customers[0].labels, ["vip", "ha-noi"])
        XCTAssertTrue(cards.customers[0].notes.contains("san pham X,"))
        // Imported batch inserts through the general contract, no consent.
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = CRMStore(directory: dir, accountID: 2)
        try store.insertImported(cards.customers)
        XCTAssertEqual(try store.customers().count, 2)
        XCTAssertTrue(try store.customers().allSatisfy { $0.consent.isEmpty })
    }

    func testXLSXDeflatedFixtureAndRoundTrip() throws {
        // Real deflated XLSX generated with Python zipfile (shared strings).
        let base64 = "UEsDBBQAAAAIANiCjl0G8pnQggAAAKEAAAATAAAAW0NvbnRlbnRfVHlwZXNdLnhtbCWOSQ7CMAxFrxJlTx1YsEBJuqDcgAtYkTuITEoMKrcnoUv7/e9nPe7Biw+VuqVo5HlQcrT6+c1URSOxGrky5xtAdSsFrEPKFBuZUwnIbSwLZHQvXAguSl3BpcgU+cT9hrR6ohnfnsVjb+vD0upS3I9cVxmJOfvNITcMnYLV8H/C/gBQSwMEFAAAAAgA2IKOXbR3VlTBAAAASwEAABQAAAB4bC9zaGFyZWRTdHJpbmdzLnhtbGWQwWpCMRBFf2XIuphoW2tLXsR2VQTpQtyHdGoCZvLMzCvt3xvRUngu7zl3ZmDs8icf4Bsrp0Kdmk6MWjrLLNA4caeiSP+iNYeI2fOk9EjNfJWavbRY95r7iv6TI6Lkg54ZM9fZJ1IQykDSqYWCgdJxwLe/3A4kZ8WRz2i1OKvP+cL6WOgGbvbDLxLsPMFq7Myzmc7uHx7nT2Ozra2/jQleb2euI4uxoSLIY7iOPkTYvX/cQWgrQ/QZuIT/mm4PcydQSwMEFAAAAAgA2IKOXS9Ml4uwAAAAmAEAABgAAAB4bC93b3Jrc2hlZXRzL3NoZWV0MS54bWxtkG0OwiAMhq9COMDKNp2JYSx+XIRMdIsDFiCbxxcXQyrxX9un7ZO8vHvpiSzK+dGalpYFo53gq3VPPygVSKTGt3QIYT4C+H5QWvrCzspEcrdOyxBb9wA/OyVv25GeoGKsAS1HQwXfZlcZpODOrsRFS5z2n+JUUhJa6mO/CMZhERz6LztjVv6yC2ZNYhD/J0mVJBVarjIJZnUmwezwX1InSY2Wd5kEs332CFA8kHIXb1BLAQIUAxQAAAAIANiCjl0G8pnQggAAAKEAAAATAAAAAAAAAAAAAACAAQAAAABbQ29udGVudF9UeXBlc10ueG1sUEsBAhQDFAAAAAgA2IKOXbR3VlTBAAAASwEAABQAAAAAAAAAAAAAAIABswAAAHhsL3NoYXJlZFN0cmluZ3MueG1sUEsBAhQDFAAAAAgA2IKOXS9Ml4uwAAAAmAEAABgAAAAAAAAAAAAAAIABpgEAAHhsL3dvcmtzaGVldHMvc2hlZXQxLnhtbFBLBQYAAAAAAwADAMkAAACMAgAAAAA="
        let data = try XCTUnwrap(Data(base64Encoded: base64))
        let preview = try CRMImport.previewXLSX(data, accountID: 3, existing: [])
        XCTAssertEqual(preview.customers.count, 2)
        XCTAssertEqual(preview.customers[0].name, "Nguyen Van A")
        XCTAssertEqual(preview.customers[0].notes, "Khach VIP, can cham soc")
        XCTAssertEqual(preview.customers[0].source, "xlsx")
        // Export then re-import.
        var customer = CRMCustomer(accountID: 3, name: "Vu Van F")
        customer.phone = "0966666666"; customer.stage = .purchased
        let exported = try CRMImport.exportXLSX([customer], accountID: 3)
        let again = try CRMImport.previewXLSX(exported, accountID: 3, existing: [])
        XCTAssertEqual(again.customers.first?.name, "Vu Van F")
        XCTAssertEqual(again.customers.first?.stage, .purchased)
        // Corrupt / traversal archives are rejected.
        XCTAssertThrowsError(try CRMImport.previewXLSX(Data("not zip".utf8), accountID: 3, existing: []))
    }

    func testMergeHistoryConsentBackupFollowUp() throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = CRMStore(directory: dir, accountID: 5)
        var a = CRMCustomer(accountID: 5, name: "An")
        a.phone = "0901"; a.labels = ["hn"]; a.stage = .lead
        a.followUp = Date(timeIntervalSince1970: 1000)
        var b = CRMCustomer(accountID: 5, name: "An Nguyen")
        b.username = "@an"; b.labels = ["vip"]; b.stage = .vip; b.notes = "ghi chu b"
        try store.insert([a, b])
        let granted = CRMConsent(status: .granted, evidence: "form 2026-12-01")
        let afterConsent = try store.setConsent(id: a.id, revision: 0, purpose: "campaign", consent: granted)
        XCTAssertTrue(afterConsent.consent["campaign"]?.isGranted(at: Date()) == true)
        let revoked = CRMConsent(status: .revoked, evidence: "opt-out message")
        _ = try store.setConsent(id: b.id, revision: 0, purpose: "campaign", consent: revoked)
        let withHistory = try store.appendHistory(id: a.id, revision: afterConsent.revision,
                                                  entry: CRMHistoryEntry(kind: "call", text: "da goi"))
        XCTAssertEqual(withHistory.history.count, 2)
        let preview = try CRMStore.mergePreview(primary: withHistory, duplicate: try XCTUnwrap(try store.customers().first { $0.id == b.id }))
        XCTAssertEqual(preview.labels, ["hn", "vip"])
        XCTAssertEqual(preview.stage, .vip)
        XCTAssertEqual(preview.consent["campaign"]?.status, .revoked)
        let duplicate = try XCTUnwrap(try store.customers().first { $0.id == b.id })
        let merged = try store.merge(primaryID: a.id, duplicateID: b.id,
                                     primaryRevision: withHistory.revision, duplicateRevision: duplicate.revision)
        XCTAssertEqual(try store.customers().count, 1)
        XCTAssertEqual(merged.username, "@an")
        XCTAssertEqual(try store.allLabels(), ["hn", "vip"])
        XCTAssertEqual(try store.followUpDue(before: Date(timeIntervalSince1970: 2000)).count, 1)
        XCTAssertEqual(try store.customers(sort: .nameAsc, offset: 0, limit: 1).count, 1)
        // Backup / restore round-trip, wrong account rejected, bad data preserved.
        let backup = try store.backupData()
        let other = CRMStore(directory: dir, accountID: 6)
        XCTAssertThrowsError(try other.restoreBackup(backup))
        try store.delete(id: merged.id, revision: merged.revision)
        XCTAssertTrue(try store.customers().isEmpty)
        try store.restoreBackup(backup)
        XCTAssertEqual(try store.customers().count, 1)
        XCTAssertThrowsError(try store.restoreBackup(Data("bad".utf8)))
        XCTAssertEqual(try store.customers().count, 1)
    }

    func testInboxWorkflowAndQuickReplies() throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let inbox = InboxStore(directory: dir, accountID: 8)
        let entry = try XCTUnwrap(inbox.recordInbound(peerID: 100, messageID: 1, at: Date(timeIntervalSince1970: 1000)))
        XCTAssertEqual(entry.status, .unanswered)
        let replied = try inbox.recordOutbound(peerID: 100, at: Date(timeIntervalSince1970: 1100))
        XCTAssertEqual(replied?.status, .inProgress)
        let done = try inbox.update(id: entry.id, revision: replied?.revision ?? 0, status: .done,
                                    labels: ["vip"], followUp: Date(timeIntervalSince1970: 500))
        XCTAssertEqual(done.status, .done)
        XCTAssertTrue(try inbox.followUpDue(before: Date(timeIntervalSince1970: 2000)).isEmpty)
        let reopened = try XCTUnwrap(inbox.recordInbound(peerID: 100, messageID: 2, at: Date(timeIntervalSince1970: 1200)))
        XCTAssertEqual(reopened.status, .unanswered)
        XCTAssertEqual(try inbox.entries(status: .unanswered, label: "vip").count, 1)
        // Account isolation.
        XCTAssertTrue(try InboxStore(directory: dir, accountID: 9).entries().isEmpty)
        let reply = QuickReply(title: "Chao", text: "Xin chao {name}, em ho tro anh/chi a")
        try inbox.saveQuickReply(reply)
        XCTAssertEqual(try inbox.quickReplies().first?.rendered(name: "An"), "Xin chao An, em ho tro anh/chi a")
        try inbox.deleteQuickReply(id: reply.id)
        XCTAssertTrue(try inbox.quickReplies().isEmpty)
    }
}
