import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SGBusinessCore
@testable import SGZaloWeb

private final class AuditHTTPClient: SGZaloHTTPClient, @unchecked Sendable {
    var handler: @Sendable (URLRequest) throws -> SGZaloHTTPResponse
    init(handler: @escaping @Sendable (URLRequest) throws -> SGZaloHTTPResponse) {
        self.handler = handler
    }
    func perform(_ request: URLRequest, followRedirects: Bool) async throws -> SGZaloHTTPResponse {
        try handler(request)
    }
}

private struct AuditCrypto: SGZaloCrypto {
    var decrypted: Data
    func encryptParams(_ json: Data, secretKeyBase64: String) throws -> String { "enc" }
    func decryptResponse(_ base64: String, secretKeyBase64: String) throws -> Data { decrypted }
    func decryptEvent(data: String, encryptType: Int, cipherKeyBase64: String?) throws -> Data { decrypted }
}

final class ZaloAuditRegressionTests: XCTestCase {
    private let account = SGAccountKey(platform: .zalo, localAccountID: "shop1")

    func testSendTextProxyGateStaysNotConnected() async {
        // Cần secretKey để tới bước gửi: nạp qua secret store lúc init.
        let store = SGZaloInMemorySecretStore()
        try? store.setZaloSecret(
            Data("a2V5".utf8), forRef: "zalo.shop1.secret-key.v1")
        let session = SGZaloWebSession(
            account: account, imei: "imei", userAgent: "ua",
            cookieRef: "zalo.shop1.cookies",
            serviceMap: ["chat": ["https://wpa.chat.zalo.me"]])
        let transport = SGZaloWebTransport(
            session: session,
            proxyGate: { throw SGZaloTransportError.notConnected },
            httpClient: AuditHTTPClient { _ in
                SGZaloHTTPResponse(data: Data(), statusCode: 200)
            },
            secretStore: store,
            crypto: AuditCrypto(decrypted: Data(#"{"data":{"msgId":"m1"}}"#.utf8)))
        do {
            _ = try await transport.sendText(conversationID: "u1", isGroup: false, text: "hi")
            XCTFail("expected notConnected")
        } catch let error as SGZaloTransportError {
            XCTAssertEqual(error, .notConnected)
        } catch { XCTFail("sai lỗi \(error)") }
    }

    func testSendTextWithoutMsgIDIsAmbiguous() async {
        let store = SGZaloInMemorySecretStore()
        try? store.setZaloSecret(Data("a2V5".utf8), forRef: "zalo.shop1.secret-key.v1")
        let session = SGZaloWebSession(
            account: account, imei: "imei", userAgent: "ua",
            cookieRef: "zalo.shop1.cookies",
            serviceMap: ["chat": ["https://wpa.chat.zalo.me"]])
        let transport = SGZaloWebTransport(
            session: session, proxyGate: {},
            httpClient: AuditHTTPClient { _ in
                SGZaloHTTPResponse(data: Data(#"{"error_code":0,"data":"x"}"#.utf8), statusCode: 200)
            },
            secretStore: store,
            crypto: AuditCrypto(decrypted: Data(#"{"data":{}}"#.utf8)))
        do {
            _ = try await transport.sendText(conversationID: "u1", isGroup: false, text: "hi")
            XCTFail("expected ambiguous")
        } catch let error as SGZaloTransportError {
            if case .ambiguous = error {} else { XCTFail("sai lỗi \(error)") }
        } catch { XCTFail("sai lỗi \(error)") }
    }

    func testAPIURLRejectsPlaintext() {
        XCTAssertNil(SGZaloWebEndpoint.apiURL(
            "http://wpa.chat.zalo.me/api/message/sms", apiType: 30, apiVersion: 695))
        XCTAssertNil(SGZaloWebEndpoint.apiURL(
            "ws://chat.zalo.me/ws", apiType: 30, apiVersion: 695))
        XCTAssertNotNil(SGZaloWebEndpoint.apiURL(
            "wss://chat.zalo.me/ws", apiType: 30, apiVersion: 695))
    }

    func testCookiePathMatch() {
        let jar = SGZaloCookieJar(records: [
            SGZaloCookieRecord(name: "a", value: "1", domain: "chat.zalo.me", path: "/api"),
        ])
        XCTAssertNil(jar.cookieHeader(for: URL(string: "https://chat.zalo.me/apix")!))
        XCTAssertNotNil(jar.cookieHeader(for: URL(string: "https://chat.zalo.me/api/x")!))
    }

    func testAuthorizedAfterQRExpiryRejectedAndTransientPollKeepsState() async {
        let client = SGZaloWebClient(accountKey: account)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(client.apply(.qrIssued(payload: "x", expiresAt: now.addingTimeInterval(60)), now: now))
        XCTAssertFalse(client.apply(
            .authorized(remoteAccountID: "u1"), now: now.addingTimeInterval(120)))
        if case .expired = client.qrState {} else { XCTFail("expected expired, got \(client.qrState)") }

        struct FailingTransport: SGZaloTransport {
            func requestQR() async throws -> (payload: String, expiresAt: Date) {
                ("x", Date().addingTimeInterval(60))
            }
            func pollQR() async throws -> SGZaloQREvent {
                throw SGZaloTransportError.ambiguous("network")
            }
            func sendText(conversationID: String, isGroup: Bool, text: String) async throws -> String { "m" }
        }
        let client2 = SGZaloWebClient(accountKey: account)
        XCTAssertTrue(client2.apply(
            .qrIssued(payload: "x", expiresAt: Date().addingTimeInterval(3600))))
        do {
            try await client2.pollQRLogin(transport: FailingTransport())
            XCTFail("expected throw")
        } catch {}
        if case .waitingScan = client2.qrState {} else {
            XCTFail("poll rớt mạng không được giết QR, got \(client2.qrState)")
        }
    }

    func testScriptURLsHostValidation() {
        let html = """
        <script src="https://zalo-chat-static.evil.com/app.js"></script>
        <script src='https://zalo-chat-static.zdn.vn/app.js'></script>
        """
        let urls = SGZaloWebTransport.scriptURLs(fromHTML: html)
        XCTAssertEqual(urls.map(\.absoluteString), ["https://zalo-chat-static.zdn.vn/app.js"])
    }
}
