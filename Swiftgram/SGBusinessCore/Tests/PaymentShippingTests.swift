import XCTest
@testable import SGBusinessCore

final class PaymentShippingTests: XCTestCase {
    private let customerID = UUID()
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func order(
        id: UUID = UUID(), total: Int, state: SGOrderState = .awaitingPayment
    ) -> SGOrder {
        SGOrder(
            id: id, customerID: customerID,
            items: [SGOrderItem(
                productID: "ao", name: "Áo", unitPriceVND: total, quantity: 1)],
            state: state, createdAt: now)
    }

    func testPaymentSummaryPartialPaidOverpaidRefund() {
        let target = order(total: 500_000)
        let deposit = SGPaymentRecord(
            orderID: target.id, amountVND: 200_000, reference: "FT1111",
            receivedAt: now)
        var summary = SGReconciler.summary(order: target, payments: [deposit])
        XCTAssertEqual(summary.status, .partial)
        XCTAssertEqual(summary.remainingVND, 300_000)
        XCTAssertEqual(summary.netVND, 200_000)

        let rest = SGPaymentRecord(
            orderID: target.id, amountVND: 300_000, reference: "FT2222",
            receivedAt: now)
        summary = SGReconciler.summary(order: target, payments: [deposit, rest])
        XCTAssertEqual(summary.status, .paid)
        XCTAssertEqual(summary.remainingVND, 0)

        let extra = SGPaymentRecord(
            orderID: target.id, amountVND: 50_000, reference: "FT3333",
            receivedAt: now)
        summary = SGReconciler.summary(
            order: target, payments: [deposit, rest, extra])
        XCTAssertEqual(summary.status, .overpaid)
        XCTAssertEqual(summary.overpaidVND, 50_000)
        XCTAssertTrue(summary.status.needsAttention)

        // Hoàn phần thừa đưa đối soát về đúng đủ.
        let refund = SGPaymentRecord(
            orderID: target.id, amountVND: 50_000, direction: .refund,
            reference: "FT4444", receivedAt: now)
        summary = SGReconciler.summary(
            order: target, payments: [deposit, rest, extra, refund])
        XCTAssertEqual(summary.status, .paid)
        XCTAssertEqual(summary.refundedVND, 50_000)

        // Đơn huỷ còn giữ tiền: phải hoàn; hoàn quá tay cũng bị chỉ ra.
        let cancelled = order(total: 500_000, state: .cancelled)
        let held = SGPaymentRecord(
            orderID: cancelled.id, amountVND: 500_000, receivedAt: now)
        XCTAssertEqual(
            SGReconciler.summary(order: cancelled, payments: [held]).status,
            .refundDue)
        let overRefund = SGPaymentRecord(
            orderID: cancelled.id, amountVND: 600_000, direction: .refund,
            receivedAt: now)
        XCTAssertEqual(
            SGReconciler.summary(
                order: cancelled, payments: [held, overRefund]).status,
            .overRefunded)

        // Đơn cũ bấm tay đã thanh toán, chưa có bản ghi tiền.
        let legacyPaid = order(total: 500_000, state: .paid)
        XCTAssertEqual(
            SGReconciler.summary(order: legacyPaid, payments: []).status,
            .paidWithoutRecord)
    }

    func testSuggestMatchByCodeAmountAndAmbiguity() {
        let first = order(total: 500_000)
        let second = order(total: 500_000)
        let third = order(total: 700_000)

        // Nội dung có mã đơn: chắc chắn kể cả khi đơn khác cùng số tiền.
        let coded = SGPaymentRecord(
            amountVND: 500_000,
            reference: "FT9999 thanh toan \(first.shortCode.lowercased())",
            receivedAt: now)
        var suggestion = SGReconciler.suggestMatch(
            payment: coded, orders: [first, second, third], payments: [])
        XCTAssertEqual(suggestion.kind, .exactCode)
        XCTAssertEqual(suggestion.candidates.first?.orderID, first.id)

        // Không mã, hai đơn cùng thiếu đúng số tiền: mơ hồ, không tự gán.
        let plain = SGPaymentRecord(amountVND: 500_000, receivedAt: now)
        suggestion = SGReconciler.suggestMatch(
            payment: plain, orders: [first, second, third], payments: [])
        XCTAssertEqual(suggestion.kind, .ambiguous)
        XCTAssertEqual(suggestion.candidates.count, 2)

        // Chỉ một đơn khớp số tiền còn thiếu (đơn kia đã trả một phần).
        let partial = SGPaymentRecord(
            orderID: second.id, amountVND: 200_000, receivedAt: now)
        suggestion = SGReconciler.suggestMatch(
            payment: plain, orders: [first, second, third], payments: [partial])
        XCTAssertEqual(suggestion.kind, .likelyAmount)
        XCTAssertEqual(suggestion.candidates.first?.orderID, first.id)

        // Số tiền không khớp đơn nào.
        let odd = SGPaymentRecord(amountVND: 123_000, receivedAt: now)
        suggestion = SGReconciler.suggestMatch(
            payment: odd, orders: [first, third], payments: [])
        XCTAssertEqual(suggestion.kind, .none)
    }

    func testSuggestMatchShortCodeCollisionNeedsAmount() {
        // Hai đơn trùng 8 ký tự đầu UUID nên trùng mã ngắn DH…
        let first = order(
            id: UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!,
            total: 500_000)
        let second = order(
            id: UUID(uuidString: "AAAAAAAA-1111-1111-1111-111111111111")!,
            total: 700_000)
        XCTAssertEqual(first.shortCode, second.shortCode)

        let ambiguous = SGPaymentRecord(
            amountVND: 100_000, reference: first.shortCode, receivedAt: now)
        XCTAssertEqual(
            SGReconciler.suggestMatch(
                payment: ambiguous, orders: [first, second], payments: []).kind,
            .ambiguous)

        let disambiguated = SGPaymentRecord(
            amountVND: 700_000, reference: first.shortCode, receivedAt: now)
        let suggestion = SGReconciler.suggestMatch(
            payment: disambiguated, orders: [first, second], payments: [])
        XCTAssertEqual(suggestion.kind, .exactCode)
        XCTAssertEqual(suggestion.candidates.first?.orderID, second.id)
    }

    func testDuplicateReferenceDetection() {
        let first = SGPaymentRecord(
            amountVND: 500_000, reference: "FT 123-456", receivedAt: now)
        let again = SGPaymentRecord(
            amountVND: 500_000, reference: "ft123456", receivedAt: now)
        XCTAssertTrue(first.isDuplicate(of: again))
        XCTAssertEqual(
            SGReconciler.duplicateGroups(payments: [first, again]).count, 1)

        // Khác số tiền hoặc mã quá ngắn thì không coi là trùng.
        let differentAmount = SGPaymentRecord(
            amountVND: 400_000, reference: "FT123456", receivedAt: now)
        XCTAssertFalse(first.isDuplicate(of: differentAmount))
        let shortRef = SGPaymentRecord(
            amountVND: 500_000, reference: "1", receivedAt: now)
        let shortRef2 = SGPaymentRecord(
            amountVND: 500_000, reference: "1", receivedAt: now)
        XCTAssertFalse(shortRef.isDuplicate(of: shortRef2))
        // Hoàn tiền cùng mã/số tiền với khoản nhận không phải trùng.
        let refund = SGPaymentRecord(
            amountVND: 500_000, direction: .refund, reference: "FT123456",
            receivedAt: now)
        XCTAssertFalse(first.isDuplicate(of: refund))
    }

    func testReconciliationReportCODAndUnassigned() {
        let codOrder = order(total: 600_000, state: .delivered)
        let transitOrder = order(total: 400_000, state: .awaitingPayment)
        let delivered = SGShipment(
            orderID: codOrder.id, carrier: .ghn, trackingCode: "GHN12345",
            status: .delivered, codAmountVND: 600_000,
            carrierFeeVND: 30_000, createdAt: now)
        let inTransit = SGShipment(
            orderID: transitOrder.id, carrier: .ghtk, trackingCode: "GHTK999",
            status: .inTransit, codAmountVND: 400_000,
            carrierFeeVND: 25_000, createdAt: now)
        let codCollected = SGPaymentRecord(
            orderID: codOrder.id, amountVND: 600_000, method: .cod,
            receivedAt: now)
        let unassigned = SGPaymentRecord(
            amountVND: 150_000, reference: "FT7777", receivedAt: now)

        var report = SGReconciler.report(
            orders: [codOrder, transitOrder],
            payments: [codCollected, unassigned],
            shipments: [delivered, inTransit])
        XCTAssertEqual(report.codOutstandingVND, 0)
        XCTAssertEqual(report.codInTransitVND, 400_000)
        XCTAssertEqual(report.activeShipmentCount, 1)
        XCTAssertEqual(report.unassignedCount, 1)
        XCTAssertEqual(report.unassignedVND, 150_000)
        XCTAssertEqual(report.outstandingVND, 400_000)
        XCTAssertEqual(report.carrierFeeTotalVND, 55_000)

        // Chưa ghi thu COD: toàn bộ COD kiện đã giao là chưa thu.
        report = SGReconciler.report(
            orders: [codOrder, transitOrder], payments: [unassigned],
            shipments: [delivered, inTransit])
        XCTAssertEqual(report.codOutstandingVND, 600_000)
        XCTAssertEqual(report.paidWithoutRecordCount, 1)
    }

    func testShipmentValidationAndTransitions() {
        let target = order(total: 500_000)
        let preparing = SGShipment(orderID: target.id, createdAt: now)
        XCTAssertNil(preparing.validationError)

        // Đã bàn giao mà chưa có mã vận đơn: chặn.
        let noCode = SGShipment(
            orderID: target.id, status: .handedOver, createdAt: now)
        XCTAssertNotNil(noCode.validationError)

        let normalized = SGShipment(
            orderID: target.id, trackingCode: " ghn 123-abc ",
            status: .inTransit, createdAt: now)
        XCTAssertEqual(normalized.trackingCode, "GHN123-ABC")
        XCTAssertNil(normalized.validationError)

        // Hãng khác phải có tên hãng.
        let other = SGShipment(
            orderID: target.id, carrier: .other, trackingCode: "XYZ123",
            status: .inTransit, createdAt: now)
        XCTAssertNotNil(other.validationError)
        let named = SGShipment(
            orderID: target.id, carrier: .other, carrierName: "Xe khách Phương Trang",
            trackingCode: "XYZ123", status: .inTransit, createdAt: now)
        XCTAssertNil(named.validationError)
        XCTAssertEqual(named.carrierTitle, "Xe khách Phương Trang")

        XCTAssertTrue(SGShipmentStatus.preparing.canTransition(to: .handedOver))
        XCTAssertTrue(SGShipmentStatus.deliveryFailed.canTransition(to: .outForDelivery))
        XCTAssertTrue(SGShipmentStatus.delivered.canTransition(to: .returned))
        XCTAssertFalse(SGShipmentStatus.returned.canTransition(to: .inTransit))
        XCTAssertFalse(SGShipmentStatus.cancelled.canTransition(to: .preparing))
        XCTAssertFalse(SGShipmentStatus.delivered.canTransition(to: .inTransit))
    }

    func testPaymentShipmentDecodeToleratesUnknownValues() throws {
        let paymentJSON = """
        {"id":"\(UUID().uuidString)","amountVND":100000,"method":"futurePay",
         "direction":"sideways","reference":"FT1","note":"",
         "receivedAt":0,"createdAt":0,"updatedAt":0}
        """
        let payment = try JSONDecoder().decode(
            SGPaymentRecord.self, from: Data(paymentJSON.utf8))
        XCTAssertEqual(payment.method, .other)
        XCTAssertEqual(payment.direction, .received)
        XCTAssertNil(payment.orderID)

        let shipmentJSON = """
        {"id":"\(UUID().uuidString)","orderID":"\(UUID().uuidString)",
         "carrier":"futureCarrier","carrierName":"","trackingCode":"abc 123",
         "status":"teleported","codAmountVND":-5,"carrierFeeVND":0,
         "note":"","createdAt":0,"updatedAt":0}
        """
        let shipment = try JSONDecoder().decode(
            SGShipment.self, from: Data(shipmentJSON.utf8))
        XCTAssertEqual(shipment.carrier, .other)
        XCTAssertEqual(shipment.status, .preparing)
        XCTAssertEqual(shipment.trackingCode, "ABC123")
        XCTAssertEqual(shipment.codAmountVND, 0)
    }

    func testOrderPaidAtRevenueDateAndLegacyDecode() throws {
        var paid = order(total: 500_000, state: .paid)
        paid.updatedAt = now.addingTimeInterval(86_400)
        XCTAssertEqual(paid.revenueDate, paid.updatedAt)
        paid.paidAt = now
        XCTAssertEqual(paid.revenueDate, now)

        // Đơn cũ trong DB/backup chưa có paidAt vẫn decode được.
        let legacyJSON = """
        {"id":"\(UUID().uuidString)","customerID":"\(customerID.uuidString)",
         "items":[],"shippingVND":0,"discountVND":0,"state":"paid",
         "createdAt":0,"updatedAt":100,"stockApplied":true,"note":""}
        """
        let legacy = try JSONDecoder().decode(
            SGOrder.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacy.paidAt)
        XCTAssertEqual(legacy.revenueDate, Date(timeIntervalSinceReferenceDate: 100))
    }

    func testBackupMergePaymentsShipmentsSafely() throws {
        let target = order(total: 500_000, state: .paid)
        let currentPayment = SGPaymentRecord(
            orderID: target.id, amountVND: 500_000, reference: "FT5555",
            receivedAt: now)
        let currentShipment = SGShipment(
            orderID: target.id, carrier: .ghn, trackingCode: "GHN111",
            status: .inTransit, createdAt: now)
        // Backup: cùng giao dịch ghi ở máy khác (khác id), một khoản
        // chưa gán, một khoản trỏ đơn không tồn tại, vận đơn trùng mã
        // và một vận đơn mới thật.
        let duplicatePayment = SGPaymentRecord(
            orderID: target.id, amountVND: 500_000, reference: "ft-5555",
            receivedAt: now)
        let unassigned = SGPaymentRecord(
            amountVND: 80_000, reference: "FT6666", receivedAt: now)
        let orphan = SGPaymentRecord(
            orderID: UUID(), amountVND: 90_000, reference: "FT8888",
            receivedAt: now)
        let duplicateShipment = SGShipment(
            orderID: target.id, carrier: .ghn, trackingCode: "GHN111",
            status: .delivered, createdAt: now)
        let newShipment = SGShipment(
            orderID: target.id, carrier: .ghtk, trackingCode: "GHTK222",
            status: .preparing, createdAt: now)
        let orphanShipment = SGShipment(
            orderID: UUID(), trackingCode: "XXX999", status: .inTransit,
            createdAt: now)

        let customer = SGCustomer(id: customerID, displayName: "Chị Lan")
        let backup = SGBusinessBackup(
            exportedAt: now, accounts: [], customers: [customer],
            flags: SGFeatureFlags(), orders: [target],
            payments: [duplicatePayment, unassigned, orphan],
            shipments: [duplicateShipment, newShipment, orphanShipment])
        let merged = backup.mergedSafely(
            currentAccounts: [], currentCustomers: [customer],
            currentFlags: SGFeatureFlags(), currentOrders: [target],
            currentPayments: [currentPayment],
            currentShipments: [currentShipment])
        XCTAssertEqual(merged.payments.count, 2)
        XCTAssertTrue(merged.payments.contains { $0.id == currentPayment.id })
        XCTAssertTrue(merged.payments.contains { $0.id == unassigned.id })
        XCTAssertEqual(merged.shipments.count, 2)
        XCTAssertTrue(merged.shipments.contains { $0.id == newShipment.id })

        // File backup cũ không có payments/shipments vẫn đọc được.
        let encoded = try backup.encoded()
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "payments")
        object.removeValue(forKey: "shipments")
        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let decoded = try SGBusinessBackup.decoded(legacyData)
        XCTAssertTrue(decoded.payments.isEmpty)
        XCTAssertTrue(decoded.shipments.isEmpty)
        XCTAssertEqual(decoded.orders.count, 1)
    }

    func testExportReconciliationCSVAndXLSX() {
        let target = order(total: 500_000)
        let customer = SGCustomer(id: customerID, displayName: "=Khách, Lan")
        let payment = SGPaymentRecord(
            orderID: target.id, amountVND: 200_000, reference: "FT123456",
            receivedAt: now)
        let unassigned = SGPaymentRecord(
            amountVND: 80_000, reference: "FT999999", receivedAt: now)
        let shipment = SGShipment(
            orderID: target.id, carrier: .ghn, trackingCode: "GHN12345",
            status: .inTransit, codAmountVND: 300_000, createdAt: now)
        let csv = SGReconciler.exportCSV(
            orders: [target], payments: [payment, unassigned],
            shipments: [shipment], customers: [customer])
        XCTAssertTrue(csv.hasPrefix("\u{FEFF}"))
        XCTAssertTrue(csv.contains(target.shortCode))
        XCTAssertTrue(csv.contains("GHN12345"))
        XCTAssertTrue(csv.contains("300000"))
        XCTAssertTrue(csv.contains("Tiền chưa gán đơn"))
        XCTAssertTrue(csv.contains("FT999999"))
        // Tên khách bắt đầu bằng "=" không thành công thức Excel.
        XCTAssertTrue(csv.contains("'=Khách, Lan"))
        let xlsx = SGReconciler.exportXLSX(
            orders: [target], payments: [payment], shipments: [shipment],
            customers: [customer])
        XCTAssertGreaterThan(xlsx.count, 100)
        XCTAssertEqual(Array(xlsx.prefix(2)), [0x50, 0x4B]) // "PK" ZIP
    }
}
