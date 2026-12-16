import XCTest
@testable import SGBusinessCore

final class ExternalConnectorTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func bankConfig() -> SGExternalConnectorConfig {
        SGExternalConnectorConfig(
            kind: .bank, mode: .restPoll, displayName: "Relay ngân hàng",
            baseURLString: "https://relay.example.com/api",
            authScheme: .bearer, createdAt: now)
    }

    private func carrierConfig() -> SGExternalConnectorConfig {
        SGExternalConnectorConfig(
            kind: .carrier, mode: .restPoll, displayName: "Relay vận chuyển",
            baseURLString: "https://relay.example.com/api",
            authScheme: .apiKeyHeader, authHeaderName: "X-Api-Key",
            carrier: .ghn, createdAt: now)
    }

    // MARK: Cấu hình

    func testValidationRejectsHTTPAndEmbeddedPassword() {
        var config = bankConfig()
        XCTAssertNil(config.validationError)
        config.baseURLString = "http://relay.example.com/api"
        XCTAssertNotNil(config.validationError)
        config.baseURLString = "https://user:pass@relay.example.com/api"
        XCTAssertNotNil(config.validationError)
        config.baseURLString = "https://relay.example.com/api"
        config.displayName = "  "
        XCTAssertNotNil(config.validationError)
    }

    func testValidationCarrierTrackingPathAndStatusMapping() {
        var config = carrierConfig()
        XCTAssertNil(config.validationError)
        config.trackingPath = "shipments"
        XCTAssertNotNil(config.validationError)
        config.trackingPath = "shipments/{trackingCode}"
        config.statusMapping = [:]
        XCTAssertNotNil(config.validationError)
    }

    func testStatusMappingTextRoundTripSkipsBadLines() {
        let parsed = SGExternalConnectorConfig.parseStatusMappingText("""
            Delivered = delivered
            dang_giao=outForDelivery
            dong-sai
            la=khongCoTrangThaiNay
            """)
        XCTAssertEqual(parsed.mapping["delivered"], "delivered")
        XCTAssertEqual(parsed.mapping["dang_giao"], "outForDelivery")
        XCTAssertEqual(parsed.skippedLines, 2)
    }

    func testConfigCodableRoundTripHasNoSecretField() throws {
        let config = carrierConfig()
        let data = try JSONEncoder().encode(config)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.lowercased().contains("secret"))
        XCTAssertFalse(text.lowercased().contains("password"))
        let decoded = try JSONDecoder().decode(
            SGExternalConnectorConfig.self, from: data)
        XCTAssertEqual(decoded, config)
    }

    func testSummaryReadiness() {
        let config = bankConfig()
        XCTAssertNotNil(
            SGConnectorSummary(config: config, hasSecret: false)
                .readinessMessage)
        XCTAssertNil(
            SGConnectorSummary(config: config, hasSecret: true)
                .readinessMessage)
        var webhook = bankConfig()
        webhook.mode = .webhookInbox
        XCTAssertNotNil(
            SGConnectorSummary(
                config: webhook, hasSecret: true, hasWebhookSecret: false)
                .readinessMessage)
    }

    // MARK: Dựng yêu cầu / xác thực

    private struct MockTransport: SGConnectorTransport {
        var status: Int = 200
        var body: String = "{}"
        var captured: (@Sendable (SGConnectorHTTPRequest) -> Void)?

        func perform(
            _ request: SGConnectorHTTPRequest
        ) async throws -> SGConnectorHTTPResponse {
            captured?(request)
            return SGConnectorHTTPResponse(
                statusCode: status, data: Data(body.utf8))
        }
    }

    func testBearerAndApiKeyAndBasicHeaders() async throws {
        let box = RequestBox()
        let client = SGConnectorClient(transport: MockTransport(
            body: #"{"data":[]}"#, captured: { box.request = $0 }))
        _ = try await client.fetchBankTransactions(
            config: bankConfig(), secret: "tok-123", since: now)
        XCTAssertEqual(
            box.request?.headers["Authorization"], "Bearer tok-123")
        XCTAssertTrue(
            box.request?.url.absoluteString.hasPrefix(
                "https://relay.example.com/api/transactions?since=") ?? false)

        let carrierBox = RequestBox()
        let carrierClient = SGConnectorClient(transport: MockTransport(
            body: #"{"data":{"status":"delivered"}}"#,
            captured: { carrierBox.request = $0 }))
        _ = try await carrierClient.fetchShipmentUpdate(
            config: carrierConfig(), secret: "key-9",
            trackingCode: "abc 123")
        XCTAssertEqual(carrierBox.request?.headers["X-Api-Key"], "key-9")
        XCTAssertEqual(
            carrierBox.request?.url.absoluteString,
            "https://relay.example.com/api/shipments/ABC123")

        var basic = bankConfig()
        basic.authScheme = .basic
        basic.username = "shop"
        let request = try client.makeRequest(
            config: basic, path: "transactions", secret: "pw")
        XCTAssertEqual(
            request.headers["Authorization"],
            "Basic \(Data("shop:pw".utf8).base64EncodedString())")
    }

    func testMissingSecretAndHTTPErrorMapping() async {
        let client = SGConnectorClient(transport: MockTransport())
        do {
            _ = try await client.fetchBankTransactions(
                config: bankConfig(), secret: nil, since: nil)
            XCTFail("Thiếu khoá phải báo lỗi")
        } catch let error as SGConnectorError {
            XCTAssertEqual(error, .missingSecret)
        } catch { XCTFail("Sai loại lỗi: \(error)") }

        let denied = SGConnectorClient(
            transport: MockTransport(status: 403, body: "{}"))
        do {
            _ = try await denied.fetchBankTransactions(
                config: bankConfig(), secret: "x", since: nil)
            XCTFail("HTTP 403 phải báo lỗi")
        } catch let error as SGConnectorError {
            XCTAssertEqual(error, .httpStatus(403))
            XCTAssertTrue(error.userMessage.contains("quyền"))
        } catch { XCTFail("Sai loại lỗi: \(error)") }
    }

    // MARK: Phân tích JSON

    func testParseBankTransactionsDefaultMapping() async throws {
        let body = """
            {"data":[
              {"id":"FT001","amount":500000,"content":"DH12345678 thanh toan",
               "date":"2023-11-14T22:13:20Z"},
              {"id":"FT002","amount":"-200.000","content":"Hoan tien",
               "date":1700000000},
              {"id":"FT003","amount":0,"content":"bo qua","date":1700000000},
              {"amount":1000,"date":1700000000}
            ]}
            """
        let client = SGConnectorClient(
            transport: MockTransport(body: body))
        let transactions = try await client.fetchBankTransactions(
            config: bankConfig(), secret: "x", since: nil)
        XCTAssertEqual(transactions.count, 2)
        XCTAssertEqual(transactions[0].signedAmountVND, 500_000)
        XCTAssertEqual(transactions[1].signedAmountVND, -200_000)
    }

    func testParseBankTransactionsCustomFieldMapping() throws {
        var config = bankConfig()
        config.fieldMapping = SGConnectorFieldMapping(
            itemsPath: "result.items", transactionIDPath: "ref",
            amountPath: "value", contentPath: "desc", datePath: "time")
        let json = try JSONSerialization.jsonObject(with: Data("""
            {"result":{"items":[{"ref":"R1","value":"1,500,000đ",
             "desc":"DH999","time":"14/11/2023 22:13:20"}]}}
            """.utf8))
        let transactions = try SGConnectorClient.parseBankTransactions(
            json: json, config: config)
        XCTAssertEqual(transactions.count, 1)
        XCTAssertEqual(transactions[0].signedAmountVND, 1_500_000)
        XCTAssertEqual(transactions[0].externalID, "R1")
    }

    func testAmountParsing() {
        XCTAssertEqual(SGConnectorClient.amountValue("1.500.000"), 1_500_000)
        XCTAssertEqual(SGConnectorClient.amountValue("-200000"), -200_000)
        XCTAssertEqual(SGConnectorClient.amountValue("1500000.00"), 1_500_000)
        XCTAssertNil(SGConnectorClient.amountValue("khong phai so"))
        XCTAssertNil(SGConnectorClient.amountValue(nil))
    }

    func testParseShipmentUpdate() async throws {
        let client = SGConnectorClient(transport: MockTransport(body: """
            {"data":{"trackingCode":"ABC123","status":"out_for_delivery",
             "codAmount":350000,"carrierFee":30000}}
            """))
        let update = try await client.fetchShipmentUpdate(
            config: carrierConfig(), secret: "x", trackingCode: "ABC123")
        XCTAssertEqual(update.rawStatus, "out_for_delivery")
        XCTAssertEqual(update.codAmountVND, 350_000)
        XCTAssertEqual(update.carrierFeeVND, 30_000)
    }

    // MARK: Webhook qua relay

    func testWebhookSignatureVerifiedAndBadSignatureRejected() throws {
        var config = bankConfig()
        config.mode = .webhookInbox
        let secret = "webhook-secret-for-test"
        let payload = """
            {"id":"FT100","amount":700000,"content":"DH12345678","date":1700000000}
            """
        let good = SGBackupCrypto.hmacSHA256(
            key: Data(secret.utf8), message: Data(payload.utf8))
            .map { String(format: "%02x", $0) }.joined()
        let unknownSigned = SGBackupCrypto.hmacSHA256(
            key: Data(secret.utf8), message: Data("{}".utf8))
            .map { String(format: "%02x", $0) }.joined()
        let body = """
            {"data":[
              {"type":"bank.transaction","payload":\(jsonString(payload)),
               "signature":"\(good)"},
              {"type":"bank.transaction","payload":\(jsonString(payload)),
               "signature":"00\(String(good.dropFirst(2)))"},
              {"type":"la","payload":"{}","signature":"\(unknownSigned)"}
            ]}
            """
        let json = try JSONSerialization.jsonObject(with: Data(body.utf8))
        let result = try SGConnectorClient.parseWebhookEvents(
            json: json, config: config, webhookSecret: secret)
        XCTAssertEqual(result.bankTransactions.count, 1)
        XCTAssertEqual(result.bankTransactions[0].signedAmountVND, 700_000)
        XCTAssertEqual(result.rejectedSignatures, 1)
        XCTAssertEqual(result.invalidEvents, 1)
    }

    private func jsonString(_ raw: String) -> String {
        let data = try! JSONSerialization.data(
            withJSONObject: [raw])
        let text = String(decoding: data, as: UTF8.self)
        return String(text.dropFirst().dropLast())
    }

    // MARK: Kế hoạch nhập tiền vào đối soát

    func testBankImportPlanDedupAndUnassigned() {
        let existing = SGPaymentRecord(
            amountVND: 500_000, reference: "FT001", receivedAt: now)
        let transactions = [
            SGExternalBankTransaction(
                externalID: "FT001", signedAmountVND: 500_000,
                content: "DH12345678", occurredAt: now),
            SGExternalBankTransaction(
                externalID: "FT002", signedAmountVND: 300_000,
                content: "DH87654321 thanh toan", occurredAt: now),
            SGExternalBankTransaction(
                externalID: "FT002", signedAmountVND: 300_000,
                content: "DH87654321 thanh toan", occurredAt: now),
            SGExternalBankTransaction(
                externalID: "FT003", signedAmountVND: -50_000,
                content: "Hoan mot phan", occurredAt: now),
            SGExternalBankTransaction(
                externalID: "FT004", signedAmountVND: 10_000,
                content: "Tuong lai",
                occurredAt: now.addingTimeInterval(3 * 24 * 3600)),
        ]
        let plan = SGConnectorSyncPlanner.planBankImport(
            transactions: transactions, existingPayments: [existing],
            connectorName: "Relay ngân hàng", now: now)
        XCTAssertEqual(plan.paymentsToImport.count, 2)
        XCTAssertEqual(plan.skippedDuplicates, 2)
        XCTAssertEqual(plan.skippedInvalid, 1)
        // Không tự gán đơn; nội dung chứa mã đơn nằm ở ghi chú để
        // gợi ý đối soát hiện có tìm thấy.
        XCTAssertNil(plan.paymentsToImport[0].orderID)
        XCTAssertTrue(plan.paymentsToImport[0].note.contains("DH87654321"))
        XCTAssertEqual(plan.paymentsToImport[1].direction, .refund)
        XCTAssertEqual(plan.paymentsToImport[1].amountVND, 50_000)
    }

    // MARK: Kế hoạch cập nhật vận đơn

    func testCarrierUpdatePlanRespectsTransitions() {
        let orderID = UUID()
        let shipment = SGShipment(
            orderID: orderID, carrier: .ghn, trackingCode: "ABC123",
            status: .inTransit, codAmountVND: 350_000, createdAt: now)
        let mapping = SGExternalConnectorConfig.defaultStatusMapping

        let delivered = SGConnectorSyncPlanner.planCarrierUpdate(
            shipment: shipment,
            update: SGExternalShipmentUpdate(
                trackingCode: "ABC123", rawStatus: "Delivered",
                codAmountVND: 0, carrierFeeVND: 32_000),
            statusMapping: mapping, now: now)
        guard case .updated(let updated) = delivered else {
            return XCTFail("Phải cập nhật được sang đã giao")
        }
        XCTAssertEqual(updated.status, .delivered)
        // COD máy chủ báo 0 không xoá COD người bán đã ghi.
        XCTAssertEqual(updated.codAmountVND, 350_000)
        XCTAssertEqual(updated.carrierFeeVND, 32_000)

        XCTAssertEqual(
            SGConnectorSyncPlanner.planCarrierUpdate(
                shipment: shipment,
                update: SGExternalShipmentUpdate(
                    trackingCode: "ABC123", rawStatus: "in_transit"),
                statusMapping: mapping, now: now),
            .unchanged)
        XCTAssertEqual(
            SGConnectorSyncPlanner.planCarrierUpdate(
                shipment: shipment,
                update: SGExternalShipmentUpdate(
                    trackingCode: "ABC123", rawStatus: "trang_thai_la"),
                statusMapping: mapping, now: now),
            .unmappedStatus("trang_thai_la"))

        var returned = shipment
        returned.status = .returned
        XCTAssertEqual(
            SGConnectorSyncPlanner.planCarrierUpdate(
                shipment: returned,
                update: SGExternalShipmentUpdate(
                    trackingCode: "ABC123", rawStatus: "in_transit"),
                statusMapping: mapping, now: now),
            .invalidTransition(from: .returned, to: .inTransit))
    }

    func testShipmentsToSyncFiltersCarrierAndActive() {
        let orderID = UUID()
        let shipments = [
            SGShipment(orderID: orderID, carrier: .ghn,
                       trackingCode: "A1111", status: .inTransit,
                       createdAt: now),
            SGShipment(orderID: orderID, carrier: .ghtk,
                       trackingCode: "B2222", status: .inTransit,
                       createdAt: now),
            SGShipment(orderID: orderID, carrier: .ghn,
                       trackingCode: "C3333", status: .delivered,
                       createdAt: now),
            SGShipment(orderID: orderID, carrier: .ghn,
                       trackingCode: "", status: .preparing,
                       createdAt: now),
        ]
        let selected = SGConnectorSyncPlanner.shipmentsToSync(
            shipments: shipments, config: carrierConfig())
        XCTAssertEqual(selected.map(\.trackingCode), ["A1111"])
    }
}

private final class RequestBox: @unchecked Sendable {
    var request: SGConnectorHTTPRequest?
}
