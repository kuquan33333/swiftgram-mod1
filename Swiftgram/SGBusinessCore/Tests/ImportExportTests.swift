import XCTest
@testable import SGBusinessCore

final class ImportExportTests: XCTestCase {
    func testParseCSVWithDedupeAndTags() {
        let csv = """
        name,phone,tags
        Lan Anh,+84901234567,VIP;khách nóng
        Trùng Số,0901234567,
        Đức Nam,0912345678,
        """
        let result = SGImportExport.parseCSV(csv)
        XCTAssertEqual(result.customers.count, 2)
        XCTAssertEqual(result.customers[0].phone, "0901234567")
        XCTAssertEqual(result.customers[0].tags, ["VIP", "khách nóng"])
        XCTAssertEqual(result.errors.count, 1)
    }

    func testExportCSVFormulaInjection() {
        let csv = SGImportExport.exportCSV(customers: [SGCustomer(displayName: "=SUM(A1:A2)", phone: "0901")])
        XCTAssertTrue(csv.contains("'=SUM"))
    }

    func testParseVCard() {
        let vcard = """
        BEGIN:VCARD
        FN:Minh Hằng
        TEL;TYPE=CELL:+84987654321
        END:VCARD
        """
        let result = SGImportExport.parseVCard(vcard)
        XCTAssertEqual(result.customers.count, 1)
        XCTAssertEqual(result.customers[0].phone, "0987654321")
    }

    func testBackupRoundTrip() throws {
        let backup = SGBusinessBackup(
            exportedAt: Date(timeIntervalSince1970: 100_000),
            accounts: [SGBusinessAccount(key: SGAccountKey(platform: .zalo, localAccountID: "shop"), displayName: "Shop")],
            customers: [SGCustomer(displayName: "Lan")],
            flags: SGFeatureFlags(automation: true)
        )
        let decoded = try SGBusinessBackup.decoded(backup.encoded())
        XCTAssertEqual(decoded.accounts.count, 1)
        XCTAssertEqual(decoded.customers.first?.displayName, "Lan")
        XCTAssertTrue(decoded.flags.automation)
    }
}
