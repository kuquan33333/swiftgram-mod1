import XCTest
@testable import SGBusinessCore

final class CRMOperationsTests: XCTestCase {
    func testParseTXTVariantsAndDedupe() {
        let text = """
        # Danh sách khách
        Chị Lan | +84901234567 | VIP, khách nóng
        Anh Đức - 0912 345 678
        Minh Hằng 0987654321
        0901234567
        Chỉ Có Tên
        Dòng lỗi | 123
        """
        let result = SGImportExport.parseTXT(text)
        XCTAssertEqual(result.customers.count, 4)
        XCTAssertEqual(result.customers[0].displayName, "Chị Lan")
        XCTAssertEqual(result.customers[0].phone, "0901234567")
        XCTAssertEqual(result.customers[0].tags, ["VIP", "khách nóng"])
        XCTAssertEqual(result.customers[1].phone, "0912345678")
        XCTAssertEqual(result.customers[2].displayName, "Minh Hằng")
        XCTAssertEqual(result.customers[3].displayName, "Chỉ Có Tên")
        XCTAssertNil(result.customers[3].phone)
        XCTAssertEqual(result.errors.count, 2)
        XCTAssertTrue(result.errors[0].contains("trùng số điện thoại"))
    }

    func testParseTXTPhoneFirstAndHeader() {
        let result = SGImportExport.parseTXT("""
        name | phone
        0901234567 | Chị Lan
        """)
        XCTAssertEqual(result.customers.count, 1)
        XCTAssertEqual(result.customers[0].displayName, "Chị Lan")
        XCTAssertEqual(result.customers[0].phone, "0901234567")
        XCTAssertTrue(result.errors.isEmpty)
    }

    func testOrderStateTransitionsAndValidation() {
        XCTAssertTrue(SGOrderState.draft.canTransition(to: .awaitingPayment))
        XCTAssertTrue(SGOrderState.awaitingPayment.canTransition(to: .paid))
        XCTAssertTrue(SGOrderState.paid.canTransition(to: .shipped))
        XCTAssertTrue(SGOrderState.shipped.canTransition(to: .delivered))
        XCTAssertFalse(SGOrderState.delivered.canTransition(to: .cancelled))
        XCTAssertFalse(SGOrderState.cancelled.canTransition(to: .draft))
        XCTAssertFalse(SGOrderState.shipped.canTransition(to: .cancelled))

        let empty = SGOrder(customerID: UUID(), items: [], createdAt: Date())
        XCTAssertNotNil(empty.validationError)
        let freeAwaiting = SGOrder(
            customerID: UUID(),
            items: [SGOrderItem(productID: "a", name: "Quà", unitPriceVND: 0, quantity: 1)],
            state: .awaitingPayment, createdAt: Date())
        XCTAssertNotNil(freeAwaiting.validationError)
    }

    func testBankAccountValidationAndVietQRPayload() {
        let order = SGOrder(
            customerID: UUID(),
            items: [SGOrderItem(productID: "a", name: "Áo", unitPriceVND: 250_000, quantity: 2)],
            state: .awaitingPayment, createdAt: Date())
        XCTAssertNil(SGBankAccountConfig(
            bankBIN: "123", accountNumber: "0123456789").vietQRPayload(for: order))
        XCTAssertNotNil(SGBankAccountConfig(
            bankBIN: "970422", accountNumber: "123").validationError)

        let config = SGBankAccountConfig(
            bankBIN: "970 422", accountNumber: "0123 456 789", accountName: "SHOP")
        XCTAssertTrue(config.isConfigured)
        let payload = config.vietQRPayload(for: order)
        XCTAssertNotNil(payload)
        XCTAssertTrue(payload?.contains("5406500000") ?? false)
        XCTAssertTrue(payload?.contains(order.shortCode) ?? false)
        let body = String((payload ?? "").dropLast(4))
        XCTAssertEqual(
            String((payload ?? "").suffix(4)),
            String(format: "%04X", SGVietQR.crc16(body)))
    }

    func testCustomerMergePreviewSafeRules() {
        let account = SGAccountKey(platform: .zalo, localAccountID: "shop")
        var primary = SGCustomer(
            displayName: "Chị Lan", phone: "0901234567", stage: .consulting,
            score: 40, tags: ["VIP"],
            identities: [SGCustomerIdentity(
                platform: .zalo, remoteUserID: "u1", account: account)])
        primary.nextFollowUpAt = Date(timeIntervalSince1970: 2_000)
        var secondary = SGCustomer(
            displayName: "Lan Anh", phone: "0912345678", stage: .purchased,
            score: 80, tags: ["vip", "khách nóng"],
            identities: [SGCustomerIdentity(
                platform: .zalo, remoteUserID: "u2", account: account)])
        secondary.optedOut = true
        secondary.nextFollowUpAt = Date(timeIntervalSince1970: 1_000)

        let preview = SGCustomerMerger.preview(primary: primary, secondary: secondary)
        XCTAssertEqual(preview.merged.id, primary.id)
        XCTAssertEqual(preview.merged.displayName, "Chị Lan")
        XCTAssertEqual(preview.merged.phone, "0901234567")
        XCTAssertEqual(preview.merged.stage, .purchased)
        XCTAssertEqual(preview.merged.score, 80)
        XCTAssertEqual(preview.merged.tags, ["VIP", "khách nóng"])
        XCTAssertEqual(preview.merged.identities.count, 2)
        XCTAssertTrue(preview.merged.optedOut)
        XCTAssertEqual(preview.merged.nextFollowUpAt, Date(timeIntervalSince1970: 1_000))
        XCTAssertGreaterThanOrEqual(preview.warnings.count, 3)
    }

    func testAppointmentReminderAndDecodeDefaults() throws {
        let due = Date(timeIntervalSince1970: 1_700_000_000)
        let appointment = SGAppointment(
            customerID: UUID(), title: " Gọi chốt đơn ", dueAt: due,
            remindMinutesBefore: 15, createdAt: due)
        XCTAssertEqual(appointment.title, "Gọi chốt đơn")
        XCTAssertEqual(appointment.remindAt, due.addingTimeInterval(-900))
        XCTAssertTrue(appointment.isOverdue(now: due.addingTimeInterval(60)))

        let decoded = try JSONDecoder().decode(
            SGAppointment.self, from: JSONEncoder().encode(appointment))
        XCTAssertEqual(decoded, appointment)
    }

    func testOrderDecodeLegacyWithoutNewFields() throws {
        let customerID = UUID()
        let json = """
        {"id":"\(UUID().uuidString)","customerID":"\(customerID.uuidString)",
         "items":[],"shippingVND":0,"discountVND":0,"state":"draft",
         "createdAt":1700000000}
        """
        let order = try JSONDecoder().decode(SGOrder.self, from: Data(json.utf8))
        XCTAssertEqual(order.customerID, customerID)
        XCTAssertEqual(order.updatedAt, order.createdAt)
        XCTAssertFalse(order.stockApplied)
        XCTAssertEqual(order.note, "")
    }
}
