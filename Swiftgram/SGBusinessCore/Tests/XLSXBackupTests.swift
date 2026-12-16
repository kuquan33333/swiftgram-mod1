import XCTest
@testable import SGBusinessCore

final class XLSXBackupTests: XCTestCase {
    /// XLSX thật (ZIP deflate) tạo bằng zipfile: sharedStrings, ô số
    /// mất số 0 đầu, +84, trùng số, rich text, công thức lấy cached value.
    private let fixture1 = "UEsDBBQAAAAIAIcOkF3NESBSnwAAAPgAAAAPAAAAeGwvd29ya2Jvb2sueG1sjY9JDoMwDEWvEvkABLroAoWw6abqKdJgmggyyE6H4zeCsu/Kw5ff91fjJ6zihcQ+xQG6poVRq3ei5Z7SIqoYeQBXSu6lZOswGG5SxliVOVEwpY70kJwJzcQOsYRVntr2LIPxEXZCT/8w0jx7i5dknwFj2SGEqyn1NXY+M2i1OfCvimgCDnBzxjoQ2+o61RAgqPe1oevUgdRKHlfyCKa/UEsDBBQAAAAIAIcOkF32jWU7hgAAALoAAAAaAAAAeGwvX3JlbHMvd29ya2Jvb2sueG1sLnJlbHNVTkEOgzAM+0qVBzRlhx0mCmeu0z5QQUYR0FZJtLHfr9ppnOzYluO2P/bNvIhlyclDYx30XXunLWgVJC5FTE0k8RBVyw1Rxkh7EJsLpeo8M+9B68kzljCuYSa8OHdF/u+Ac6cZJg88TA2Yx6eQh6OSwDOph3fmVSKRCv6gsfULYNfiaVX3BVBLAwQUAAAACACHDpBda8j1egQBAACdAQAAFAAAAHhsL3NoYXJlZFN0cmluZ3MueG1sZZGxTsMwEIZfxfLAglqnpZSWOqlQB4SEUKVG7CaY2KI+p7aD+g4s5Q1ATLAyoYzui+RNcGgRIoz/9/13NxydrtUSPXBjpYYY97oRnibUWocCBxtj4VxxSojNBFfMdnXBIZg7bRRzIZqc2MJwdmsF504tST+KhkQxCRhlugQX4zFGJchVyWc/ORyQCXVJ6t+BEpdQ0uQdW2w3aZtdCf/6rzgTdfWILhmgA6aKCToD0a5cX8wn98K/ZAKB/4C87cMI2m7q6i1rm8PRYNzrHw2OhyejtkuN/4QcLerq6a8yjT2X/rlEO2H2LOVr90vmomGF0MCdzDo3urMq2V437nsfCS9IvgBQSwMEFAAAAAgAhw6QXeY86+MEAQAAhAIAABgAAAB4bC93b3Jrc2hlZXRzL3NoZWV0MS54bWx1kk1uwyAQRvc9hcWqlaoMxpg4ESaq294gi26Ri+so8Y8AOT1+qeUSQmVWZt7M90Yy/PDdXZJJaXMa+hKlG4wOgl8HfTatUjZxtDclaq0d9wCmblUnzWYYVe9IM+hOWnfVX2BGreTnPNRdgGDMoJOnHgk+196kleKB6+GaaKdx5fr34yVFiS2RcfdJYA6T4FAvrApZes9eQ0Y8A5d/sxBvIUF3FlnIXN3hlGQ0Z9vIE07SFU/mPVnQnUeekLGVJOqTaNAd7VTRuVrQ/zvfp+U+LQ/SiihtYVY72ojj+8fxMX1GGD1xaOa/ssO5O4ytLc3+NBVDy8DWnaIo4gG4PQUO/o2JH1BLAQIUAxQAAAAIAIcOkF3NESBSnwAAAPgAAAAPAAAAAAAAAAAAAACAAQAAAAB4bC93b3JrYm9vay54bWxQSwECFAMUAAAACACHDpBd9o1lO4YAAAC6AAAAGgAAAAAAAAAAAAAAgAHMAAAAeGwvX3JlbHMvd29ya2Jvb2sueG1sLnJlbHNQSwECFAMUAAAACACHDpBda8j1egQBAACdAQAAFAAAAAAAAAAAAAAAgAGKAQAAeGwvc2hhcmVkU3RyaW5ncy54bWxQSwECFAMUAAAACACHDpBd5jzr4wQBAACEAgAAGAAAAAAAAAAAAAAAgAHAAgAAeGwvd29ya3NoZWV0cy9zaGVldDEueG1sUEsFBgAAAAAEAAQADQEAAPoDAAAAAA=="
    /// Không tiêu đề, inlineStr, deflate.
    private let fixture2 = "UEsDBBQAAAAIAIcOkF2Ai1FMkQAAANoAAAAYAAAAeGwvd29ya3NoZWV0cy9zaGVldDEueG1ss7GvyM1RKEstKs7Mz7NVMtQzULK3synPL8ouzkhNLbGzAVMuiSWJdjZF+eV2NskKRbZKjoZKCiW2Spl5OZl5qcElRUp2NpnFdjYldt4Zh7fkpSuEZB5eVapwZMLD3Y02+kBD9EGy+slQ3U6GQPVldgaWBoZAYGRkZKNfhiTtjMvwMM8AVNP0wS7SR3KiPsLlAFBLAQIUAxQAAAAIAIcOkF2Ai1FMkQAAANoAAAAYAAAAAAAAAAAAAACAAQAAAAB4bC93b3Jrc2hlZXRzL3NoZWV0MS54bWxQSwUGAAAAAAEAAQBGAAAAxwAAAAAA"
    /// Không nén (stored).
    private let fixture3 = "UEsDBBQAAAAAAIcOkF2Ai1FM2gAAANoAAAAYAAAAeGwvd29ya3NoZWV0cy9zaGVldDEueG1sPD94bWwgdmVyc2lvbj0iMS4wIj8+PHdvcmtzaGVldD48c2hlZXREYXRhPjxyb3c+PGMgcj0iQTEiIHQ9ImlubGluZVN0ciI+PGlzPjx0Pktow7RuZyBUacOqdSDEkOG7gTwvdD48L2lzPjwvYz48YyByPSJCMSI+PHY+MDkwMTExMTIyMjwvdj48L2M+PGMgcj0iQzEiIHQ9ImlubGluZVN0ciI+PGlzPjx0PlZJUDwvdD48L2lzPjwvYz48L3Jvdz48L3NoZWV0RGF0YT48L3dvcmtzaGVldD5QSwECFAMUAAAAAACHDpBdgItRTNoAAADaAAAAGAAAAAAAAAAAAAAAgAEAAAAAeGwvd29ya3NoZWV0cy9zaGVldDEueG1sUEsFBgAAAAABAAEARgAAABABAAAAAA=="

    func testParseXLSXSharedStringsNumericPhoneDedupe() throws {
        let data = try XCTUnwrap(Data(base64Encoded: fixture1))
        let result = SGImportExport.parseXLSX(data)
        XCTAssertEqual(result.customers.count, 3, "\(result.errors)")
        XCTAssertEqual(result.customers[0].displayName, "Chị Lan & Anh")
        XCTAssertEqual(result.customers[0].phone, "0901234567")
        XCTAssertEqual(result.customers[0].tags, ["VIP", "khách nóng"])
        XCTAssertEqual(result.customers[1].phone, "0912345678")
        XCTAssertEqual(result.customers[2].displayName, "Giàu Text")
        XCTAssertEqual(result.customers[2].phone, "0905555666")
        XCTAssertEqual(result.errors.count, 2)
    }

    func testParseXLSXNoHeaderInlineAndStored() throws {
        for fixture in [fixture2, fixture3] {
            let data = try XCTUnwrap(Data(base64Encoded: fixture))
            let result = SGImportExport.parseXLSX(data)
            XCTAssertEqual(result.customers.count, 1, "\(result.errors)")
            XCTAssertEqual(result.customers.first?.displayName, "Không Tiêu Đề")
            XCTAssertEqual(result.customers.first?.phone, "0901111222")
            XCTAssertEqual(result.customers.first?.tags, ["VIP"])
        }
    }

    func testParseXLSXRejectsNonXLSX() {
        let result = SGImportExport.parseXLSX(Data("khong phai excel".utf8))
        XCTAssertTrue(result.customers.isEmpty)
        XCTAssertEqual(result.errors.count, 1)
    }

    func testCSVWithoutHeaderKeepsFirstRow() {
        let result = SGImportExport.parseCSV("Lan,0901234567,VIP\nĐức,0912345678,")
        XCTAssertEqual(result.customers.count, 2)
        XCTAssertEqual(result.customers.first?.phone, "0901234567")
    }

    // MARK: - Backup v2

    private func sampleBackup() -> (SGBusinessBackup, SGCustomer, SGOrder) {
        let customer = SGCustomer(displayName: "Lan", phone: "0901234567")
        let order = SGOrder(
            customerID: customer.id,
            items: [SGOrderItem(productID: "p1", name: "Áo", unitPriceVND: 100_000, quantity: 2)],
            state: .paid, createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            stockApplied: true)
        let backup = SGBusinessBackup(
            exportedAt: Date(timeIntervalSince1970: 1_700_100_000),
            accounts: [], customers: [customer], flags: SGFeatureFlags(),
            orders: [order],
            appointments: [SGAppointment(
                customerID: customer.id, title: "Gọi lại",
                dueAt: Date(timeIntervalSince1970: 1_800_000_000))],
            catalog: SGBackupCatalog(
                products: [SGBackupProduct(id: "p1", name: "Áo", priceVND: 100_000, stock: 5)],
                knowledge: [SGBackupKnowledgeItem(id: "k1", title: "Ship", content: "30k")],
                knownFeesVND: [30_000], knownDiscountPercents: [10]),
            bankAccount: SGBankAccountConfig(
                bankBIN: "970436", accountNumber: "0123456789", accountName: "SHOP"))
        return (backup, customer, order)
    }

    func testBackupV2RoundTripAndPreviewCounts() throws {
        let (backup, _, order) = sampleBackup()
        let decoded = try SGBusinessBackup.decoded(try backup.encoded())
        XCTAssertEqual(decoded.version, 2)
        XCTAssertEqual(decoded.orders.first?.id, order.id)
        XCTAssertEqual(decoded.orders.first?.stockApplied, true)
        XCTAssertEqual(decoded.appointments.count, 1)
        XCTAssertEqual(decoded.catalog.products.first?.stock, 5)
        XCTAssertEqual(decoded.bankAccount?.bankBIN, "970436")

        let encrypted = try backup.encryptedExport(
            password: "mat-khau-123", iterations: SGBusinessBackup.minimumKDFIterations)
        let preview = try SGBusinessBackup.previewEncrypted(
            encrypted, password: "mat-khau-123")
        XCTAssertEqual(preview.orderCount, 1)
        XCTAssertEqual(preview.appointmentCount, 1)
        XCTAssertEqual(preview.productCount, 1)
        XCTAssertTrue(preview.hasBankAccount)
    }

    func testBackupV1StillDecodes() throws {
        let (backup, _, _) = sampleBackup()
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: backup.encoded()) as? [String: Any])
        object["version"] = 1
        for key in ["orders", "appointments", "catalog", "bankAccount"] {
            object.removeValue(forKey: key)
        }
        let data = try JSONSerialization.data(withJSONObject: object)
        let decoded = try SGBusinessBackup.decoded(data)
        XCTAssertEqual(decoded.version, 1)
        XCTAssertTrue(decoded.orders.isEmpty)
        XCTAssertNil(decoded.bankAccount)
    }

    func testMergedSafelyCurrentWinsOrdersBankCatalog() {
        let (backup, customer, order) = sampleBackup()
        var currentOrder = order
        currentOrder.state = .delivered
        let currentBank = SGBankAccountConfig(
            bankBIN: "970415", accountNumber: "9876543210", accountName: "HIEN TAI")
        let merged = backup.mergedSafely(
            currentAccounts: [], currentCustomers: [customer],
            currentFlags: SGFeatureFlags(),
            currentOrders: [currentOrder],
            currentCatalog: SGBackupCatalog(products: [
                SGBackupProduct(id: "p1", name: "Áo bản máy này", priceVND: 120_000),
            ]),
            currentBankAccount: currentBank)
        XCTAssertEqual(merged.orders.count, 1)
        XCTAssertEqual(merged.orders.first?.state, .delivered)
        XCTAssertEqual(merged.bankAccount, currentBank)
        XCTAssertEqual(merged.catalog.products.first?.name, "Áo bản máy này")
        XCTAssertEqual(merged.catalog.knowledge.count, 1)
        XCTAssertEqual(merged.appointments.count, 1)
    }

    func testMergedSafelyDropsOrphanOrdersAndFillsBankWhenEmpty() {
        let (backup, _, _) = sampleBackup()
        var orphan = backup
        orphan.customers = []
        let merged = orphan.mergedSafely(
            currentAccounts: [], currentCustomers: [], currentFlags: SGFeatureFlags())
        XCTAssertTrue(merged.orders.isEmpty)
        XCTAssertTrue(merged.appointments.isEmpty)
        XCTAssertEqual(merged.bankAccount?.bankBIN, "970436")
    }
}
