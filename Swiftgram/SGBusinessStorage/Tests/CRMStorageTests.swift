import XCTest
import SGBusinessCore
@testable import SGBusinessStorage

final class CRMStorageTests: XCTestCase {
    private var directory: String!
    private var path: String!

    override func setUpWithError() throws {
        directory = NSTemporaryDirectory() + "sg-crm-storage-\(UUID().uuidString)"
        path = directory + "/business.sqlite"
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: directory)
    }

    private func makeStore() throws -> SGBusinessSQLiteStore {
        let store = SGBusinessSQLiteStore(path: path)
        try store.openAndMigrate()
        return store
    }

    func testOrdersAppointmentsProductsPersistAndReopen() throws {
        let customer = SGCustomer(displayName: "Chị Lan", phone: "0901234567")
        let order = SGOrder(
            customerID: customer.id,
            items: [SGOrderItem(productID: "ao", name: "Áo", unitPriceVND: 250_000, quantity: 2)],
            shippingVND: 25_000, state: .awaitingPayment,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        let appointment = SGAppointment(
            customerID: customer.id, title: "Gọi chốt đơn",
            dueAt: Date(timeIntervalSince1970: 1_700_100_000),
            createdAt: Date(timeIntervalSince1970: 1_700_000_000))

        do {
            let store = try makeStore()
            store.upsertCustomer(customer)
            XCTAssertTrue(store.upsertOrder(order))
            XCTAssertTrue(store.upsertAppointment(appointment))
            XCTAssertTrue(store.syncCatalogProducts([
                SGCRMProductRecord(id: "ao", name: "Áo", priceVND: 250_000, stock: 3),
                SGCRMProductRecord(id: "quan", name: "Quần", priceVND: 400_000, stock: nil),
            ]))
            // Đơn/lịch của khách không tồn tại không thành bản ghi mồ côi.
            XCTAssertFalse(store.upsertOrder(SGOrder(
                customerID: UUID(), items: order.items, createdAt: Date())))
            XCTAssertFalse(store.upsertAppointment(SGAppointment(
                customerID: UUID(), title: "Mồ côi", dueAt: Date())))
            XCTAssertNil(store.lastError)
            store.close()
        }

        let reopened = try makeStore()
        XCTAssertEqual(reopened.order(id: order.id), order)
        XCTAssertEqual(reopened.orders(customerID: customer.id), [order])
        XCTAssertEqual(reopened.appointment(id: appointment.id), appointment)
        XCTAssertEqual(reopened.allAppointments(), [appointment])
        XCTAssertEqual(reopened.catalogProducts().map(\.id), ["ao", "quan"])
        XCTAssertEqual(reopened.catalogProducts().first?.stock, 3)

        // Đồng bộ catalog bỏ sản phẩm đã xoá khỏi bảng products.
        XCTAssertTrue(reopened.syncCatalogProducts([
            SGCRMProductRecord(id: "ao", name: "Áo thun", priceVND: 260_000, stock: 2),
        ]))
        XCTAssertEqual(reopened.catalogProducts().map(\.id), ["ao"])
        XCTAssertEqual(reopened.catalogProducts().first?.name, "Áo thun")

        XCTAssertTrue(reopened.deleteOrder(id: order.id))
        XCTAssertTrue(reopened.deleteAppointment(id: appointment.id))
        XCTAssertTrue(reopened.allOrders().isEmpty)
        XCTAssertTrue(reopened.allAppointments().isEmpty)
        reopened.close()
    }

    func testMergeCustomersMovesCRMDataAndConsentRevocationWins() throws {
        let account = SGAccountKey(platform: .zalo, localAccountID: "shop")
        let primary = SGCustomer(
            displayName: "Chị Lan", phone: "0901234567",
            identities: [SGCustomerIdentity(
                platform: .zalo, remoteUserID: "u1", account: account)])
        var secondary = SGCustomer(
            displayName: "Lan Anh", phone: "0901234567", stage: .purchased,
            identities: [SGCustomerIdentity(
                platform: .facebookPage, remoteUserID: "psid1",
                account: SGAccountKey(platform: .facebookPage, localAccountID: "page"))])
        secondary.optedOut = true
        let order = SGOrder(
            customerID: secondary.id,
            items: [SGOrderItem(productID: "ao", name: "Áo", unitPriceVND: 250_000, quantity: 1)],
            state: .paid, createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        let appointment = SGAppointment(
            customerID: secondary.id, title: "Chăm sóc sau mua",
            dueAt: Date(timeIntervalSince1970: 1_700_100_000))
        let conversation = SGConversationSummary(
            key: SGConversationKey(account: account, remoteConversationID: "u1"),
            title: "Chị Lan", lastMessageAt: Date(timeIntervalSince1970: 1_700_000_000),
            customerID: secondary.id)

        let store = try makeStore()
        store.upsertAccount(SGBusinessAccount(key: account, displayName: "Shop"))
        store.upsertCustomer(primary)
        store.upsertCustomer(secondary)
        XCTAssertTrue(store.upsertOrder(order))
        XCTAssertTrue(store.upsertAppointment(appointment))
        store.upsertConversation(conversation)
        // Đồng ý của hồ sơ chính, thu hồi của hồ sơ phụ cùng nick/mục đích.
        store.setSafetyValue([
            SGConsentRecord(
                customerID: primary.id, purpose: .campaign, granted: true,
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000), account: account),
            SGConsentRecord(
                customerID: secondary.id, purpose: .campaign, granted: false,
                updatedAt: Date(timeIntervalSince1970: 1_699_000_000), account: account),
        ], forKey: "consent.records.v1")

        let merged = store.mergeCustomers(primaryID: primary.id, secondaryID: secondary.id)
        XCTAssertEqual(merged?.id, primary.id)
        XCTAssertEqual(merged?.identities.count, 2)
        XCTAssertTrue(merged?.optedOut ?? false)
        XCTAssertNil(store.customer(id: secondary.id))
        XCTAssertEqual(store.allCustomers().count, 1)
        XCTAssertEqual(store.order(id: order.id)?.customerID, primary.id)
        XCTAssertEqual(store.appointment(id: appointment.id)?.customerID, primary.id)
        XCTAssertEqual(
            store.conversations(platform: .zalo).first?.customerID, primary.id)
        let records = store.safetyValue(
            [SGConsentRecord].self, forKey: "consent.records.v1") ?? []
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.customerID, primary.id)
        XCTAssertEqual(records.first?.granted, false)
        XCTAssertNil(store.mergeCustomers(primaryID: primary.id, secondaryID: primary.id))
        store.close()
    }

    func testPaymentsShipmentsPersistCascadeAndWipe() throws {
        let customer = SGCustomer(displayName: "Chị Lan", phone: "0901234567")
        let order = SGOrder(
            customerID: customer.id,
            items: [SGOrderItem(productID: "ao", name: "Áo", unitPriceVND: 500_000, quantity: 1)],
            state: .awaitingPayment,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        let payment = SGPaymentRecord(
            orderID: order.id, amountVND: 200_000, reference: "FT123456",
            receivedAt: Date(timeIntervalSince1970: 1_700_010_000),
            createdAt: Date(timeIntervalSince1970: 1_700_010_000))
        let unassigned = SGPaymentRecord(
            amountVND: 80_000, reference: "FT999999",
            receivedAt: Date(timeIntervalSince1970: 1_700_020_000),
            createdAt: Date(timeIntervalSince1970: 1_700_020_000))
        let shipment = SGShipment(
            orderID: order.id, carrier: .ghn, trackingCode: "GHN12345",
            status: .inTransit, codAmountVND: 300_000, carrierFeeVND: 30_000,
            createdAt: Date(timeIntervalSince1970: 1_700_030_000))

        do {
            let store = try makeStore()
            store.upsertCustomer(customer)
            XCTAssertTrue(store.upsertOrder(order))
            XCTAssertTrue(store.upsertPayment(payment))
            XCTAssertTrue(store.upsertPayment(unassigned))
            XCTAssertTrue(store.upsertShipment(shipment))
            // Tiền/vận đơn gán vào đơn không tồn tại không thành mồ côi.
            XCTAssertFalse(store.upsertPayment(SGPaymentRecord(
                orderID: UUID(), amountVND: 1_000, receivedAt: Date())))
            XCTAssertFalse(store.upsertShipment(SGShipment(
                orderID: UUID(), trackingCode: "XXX123", status: .inTransit)))
            XCTAssertNil(store.lastError)
            store.close()
        }

        let reopened = try makeStore()
        XCTAssertEqual(reopened.payment(id: payment.id), payment)
        XCTAssertEqual(reopened.payments(orderID: order.id), [payment])
        XCTAssertEqual(reopened.allPayments().count, 2)
        XCTAssertEqual(reopened.shipment(id: shipment.id), shipment)
        XCTAssertEqual(reopened.shipments(orderID: order.id), [shipment])

        // Xoá đơn kéo theo tiền/vận đơn của đơn, khoản chưa gán giữ lại.
        XCTAssertTrue(reopened.deleteOrder(id: order.id))
        XCTAssertTrue(reopened.payments(orderID: order.id).isEmpty)
        XCTAssertTrue(reopened.shipments(orderID: order.id).isEmpty)
        XCTAssertEqual(reopened.allPayments(), [unassigned])

        // Xoá khách cũng xoá tiền/vận đơn theo đơn của khách.
        XCTAssertTrue(reopened.upsertOrder(order))
        XCTAssertTrue(reopened.upsertPayment(payment))
        XCTAssertTrue(reopened.upsertShipment(shipment))
        reopened.deleteCustomer(id: customer.id)
        XCTAssertTrue(reopened.allOrders().isEmpty)
        XCTAssertTrue(reopened.allShipments().isEmpty)
        XCTAssertEqual(reopened.allPayments(), [unassigned])

        // Xoá toàn bộ dữ liệu Business không để lại tiền/vận đơn.
        XCTAssertTrue(reopened.wipeAllBusinessData())
        XCTAssertTrue(reopened.allPayments().isEmpty)
        XCTAssertTrue(reopened.allShipments().isEmpty)
        reopened.close()
    }
}
