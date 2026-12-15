import XCTest
import SGBusinessCore
@testable import SGZaloWeb
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class ZaloNetworkTransportTests: XCTestCase {
    final class MockHTTP: SGZaloHTTPClient, @unchecked Sendable {
        var handler: @Sendable (URLRequest) throws -> SGZaloHTTPResponse
        private(set) var requests: [URLRequest] = []
        private let lock = NSLock()
        init(handler: @escaping @Sendable (URLRequest) throws -> SGZaloHTTPResponse) {
            self.handler = handler
        }
        private func record(_ request: URLRequest) {
            lock.lock(); requests.append(request); lock.unlock()
        }
        func perform(_ request: URLRequest, followRedirects: Bool) async throws -> SGZaloHTTPResponse {
            record(request)
            return try handler(request)
        }
        var urls: [String] { requests.compactMap { $0.url?.absoluteString } }
    }

    final class MockWSConnection: SGZaloWebSocketConnection, @unchecked Sendable {
        var frames: [Data]
        var closeCode: Int
        private(set) var sent: [Data] = []
        private(set) var closedWith: Int?
        private let lock = NSLock()
        init(frames: [Data], closeCode: Int = 1006) {
            self.frames = frames; self.closeCode = closeCode
        }
        private func recordSent(_ data: Data) {
            lock.lock(); sent.append(data); lock.unlock()
        }
        func send(_ data: Data) async throws { recordSent(data) }
        private func nextFrame() throws -> Data {
            lock.lock(); defer { lock.unlock() }
            if frames.isEmpty { throw SGZaloWSClose(code: closeCode) }
            return frames.removeFirst()
        }
        func receive() async throws -> Data { try nextFrame() }
        func close(code: Int) { lock.lock(); closedWith = code; lock.unlock() }
    }

    final class MockWSClient: SGZaloWebSocketClient, @unchecked Sendable {
        var connections: [MockWSConnection]
        private(set) var requests: [URLRequest] = []
        private let lock = NSLock()
        init(connections: [MockWSConnection]) { self.connections = connections }
        func connect(_ request: URLRequest) throws -> any SGZaloWebSocketConnection {
            lock.lock(); defer { lock.unlock() }
            requests.append(request)
            return connections.isEmpty ? MockWSConnection(frames: []) : connections.removeFirst()
        }
    }

    private func makeSession() -> SGZaloWebSession {
        SGZaloWebSession(
            account: SGAccountKey(platform: .zalo, localAccountID: "shop1"),
            imei: "imei-1", userAgent: "UA", apiType: 30, apiVersion: 695,
            cookieRef: "cookies", secretKeyRef: "secret")
    }

    private static func json(_ object: [String: Any], status: Int = 200,
                      cookies: [String] = []) -> SGZaloHTTPResponse {
        SGZaloHTTPResponse(
            data: try! JSONSerialization.data(withJSONObject: object),
            statusCode: status, capturedSetCookies: cookies)
    }

    /// Mock đủ luồng QR -> checksession -> userinfo -> getLoginInfo ->
    /// getServerInfo. getLoginInfo trả data mã hoá bằng encryptKey suy từ
    /// query zcid/zcid_ext như server thật.
    private func makeFullMock(secretKey: String) -> MockHTTP {
        let crypto = SGZaloWebCrypto()
        return MockHTTP { request in
            let url = request.url?.absoluteString ?? ""
            if url.contains("id.zalo.me/account?continue") {
                return SGZaloHTTPResponse(
                    data: Data("<script src=\"https://stc-zlogin.zdn.vn/main-2.0.js\"></script>".utf8),
                    statusCode: 200,
                    capturedSetCookies: ["zpsid=abc; Domain=.zalo.me; Path=/; Secure; HttpOnly"])
            }
            if url.contains("/account/logininfo") || url.contains("/account/verify-client") {
                return Self.json(["error_code": 0])
            }
            if url.contains("/qr/generate") {
                return Self.json(["error_code": 0, "data": [
                    "code": "qr-code-1", "image": "data:image/png;base64,iVBORw0KGgo="]])
            }
            if url.contains("/qr/waiting-scan") {
                // Kiểm tra cookie jar gửi kèm request sau.
                XCTAssertTrue((request.value(forHTTPHeaderField: "Cookie") ?? "").contains("zpsid=abc"))
                return Self.json(["error_code": 0, "data": ["display_name": "Shop Một"]])
            }
            if url.contains("/qr/waiting-confirm") {
                return Self.json(["error_code": 0])
            }
            if url.contains("/account/checksession") {
                return SGZaloHTTPResponse(
                    data: Data(), statusCode: 302,
                    capturedSetCookies: ["zpw_sek=sek1; Domain=.chat.zalo.me; Path=/; Secure"])
            }
            if url.contains("jr.chat.zalo.me/jr/userinfo") {
                return Self.json(["data": ["logged": true, "info": ["displayName": "Shop Một"]]])
            }
            if url.contains("chat.zalo.me/") && !url.contains("wpa.") {
                return SGZaloHTTPResponse(data: Data("<html></html>".utf8), statusCode: 200)
            }
            if url.contains("/api/login/getLoginInfo") {
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                    .queryItems ?? []
                let params = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
                XCTAssertEqual(params["zpw_type"], "30")
                XCTAssertNotNil(params["signkey"])
                let encryptKey = try SGZaloParamsEncryptor.deriveEncryptKey(
                    zcid: params["zcid"] ?? "", zcidExt: params["zcid_ext"] ?? "")
                let inner: [String: Any] = ["error_code": 0, "data": [
                    "uid": "12345", "zpw_enk": secretKey,
                    "zpw_service_map_v3": ["chat": ["https://chat.example"],
                                           "group": ["https://group.example"]],
                    "zpw_ws": ["wss://ws.example/ws"],
                ]]
                let encrypted = try SGZaloAES.cbcEncrypt(
                    JSONSerialization.data(withJSONObject: inner),
                    key: Data(encryptKey.utf8)).base64EncodedString()
                return Self.json(["error_code": 0, "data": encrypted])
            }
            if url.contains("/api/login/getServerInfo") {
                return Self.json(["error_code": 0, "data": [
                    "setttings": ["features": ["socket": [
                        "ping_interval": 5000,
                        "close_and_retry_codes": [1006],
                        "rotate_error_codes": [1006],
                        "retries": ["1006": ["times": [10, 20], "max": 2]],
                    ]]],
                    "extra_ver": 1,
                ]])
            }
            if url.contains("chat.example/api/message/sms")
                || url.contains("group.example/api/group/sendmsg") {
                let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                XCTAssertTrue(body.hasPrefix("params="))
                let encrypted = String(body.dropFirst("params=".count))
                    .removingPercentEncoding ?? ""
                let plain = try crypto.decryptResponse(encrypted, secretKeyBase64: secretKey)
                let params = SGZaloWebTransport.jsonObject(plain) ?? [:]
                XCTAssertEqual(params["message"] as? String, "Xin chào")
                if url.contains("group.example") {
                    XCTAssertEqual(params["grid"] as? String, "g1")
                } else {
                    XCTAssertEqual(params["toid"] as? String, "u1")
                    XCTAssertEqual(params["imei"] as? String, "imei-1")
                }
                let inner: [String: Any] = ["error_code": 0, "data": ["msgId": "m-99"]]
                let encryptedInner = try crypto.encryptParams(
                    JSONSerialization.data(withJSONObject: inner), secretKeyBase64: secretKey)
                return Self.json(["error_code": 0, "data": encryptedInner])
            }
            XCTFail("URL không mong đợi: \(url)")
            return SGZaloHTTPResponse(data: Data(), statusCode: 404)
        }
    }

    func testFullQRLoginSendAndPersist() async throws {
        let secretKey = Data(repeating: 7, count: 32).base64EncodedString()
        let mock = makeFullMock(secretKey: secretKey)
        let store = SGZaloInMemorySecretStore()
        let transport = SGZaloWebTransport(
            session: makeSession(), proxyGate: {}, httpClient: mock, secretStore: store)

        let issued = try await transport.requestQR()
        XCTAssertEqual(issued.payload, "iVBORw0KGgo=")
        let scanned = try await transport.pollQR()
        XCTAssertEqual(scanned, .scanned)
        let authorized = try await transport.pollQR()
        XCTAssertEqual(authorized, .authorized(remoteAccountID: "12345"))
        XCTAssertEqual(transport.displayName, "Shop Một")
        XCTAssertEqual(transport.socketSettings.pingIntervalMs, 5000)
        XCTAssertEqual(transport.session.webSocketURLs, ["wss://ws.example/ws"])

        // Cookie + secretKey + metadata đã vào secret store (Keychain ở app).
        XCTAssertNotNil(try store.zaloSecret(forRef: "cookies"))
        XCTAssertEqual(
            String(data: try store.zaloSecret(forRef: "secret") ?? Data(), encoding: .utf8),
            secretKey)
        let cookieNames = transport.cookieJar.allRecords.map(\.name)
        XCTAssertTrue(cookieNames.contains("zpsid"))
        XCTAssertTrue(cookieNames.contains("zpw_sek"))

        let messageID = try await transport.sendText(
            conversationID: "u1", isGroup: false, text: "Xin chào")
        XCTAssertEqual(messageID, "m-99")
        let groupID = try await transport.sendText(
            conversationID: "g1", isGroup: true, text: "Xin chào")
        XCTAssertEqual(groupID, "m-99")

        // Transport mới cùng store khôi phục cookie/session metadata.
        let restored = SGZaloWebTransport(
            session: makeSession(), proxyGate: {}, httpClient: mock, secretStore: store)
        XCTAssertEqual(restored.remoteAccountID, "12345")
        XCTAssertEqual(restored.session.serviceMap["chat"], ["https://chat.example"])
        XCTAssertTrue(restored.cookieJar.allRecords.map(\.name).contains("zpsid"))
        let uid = try await restored.restoreSession()
        XCTAssertEqual(uid, "12345")
    }

    func testQRWaitingAndDeclined() async throws {
        let scanCounter = EventBox.Counter()
        let mock = MockHTTP { request in
            let url = request.url?.absoluteString ?? ""
            if url.contains("id.zalo.me/account?continue") {
                return SGZaloHTTPResponse(
                    data: Data("https://stc-zlogin.zdn.vn/main-2.0.js".utf8), statusCode: 200)
            }
            if url.contains("/qr/generate") {
                return Self.json(["data": ["code": "c", "image": "abc"]])
            }
            if url.contains("/qr/waiting-scan") {
                return scanCounter.next() == 1
                    ? Self.json(["error_code": 8])
                    : Self.json(["error_code": 0, "data": ["display_name": "A"]])
            }
            if url.contains("/qr/waiting-confirm") {
                return Self.json(["error_code": -13])
            }
            return Self.json(["error_code": 0])
        }
        let transport = SGZaloWebTransport(
            session: makeSession(), proxyGate: {}, httpClient: mock)
        _ = try await transport.requestQR()
        let waiting = try await transport.pollQR()
        XCTAssertEqual(waiting, .waiting)
        let scanned = try await transport.pollQR()
        XCTAssertEqual(scanned, .scanned)
        let declined = try await transport.pollQR()
        XCTAssertEqual(declined, .authFailed(reason: "qr-declined"))
    }

    func testProxyGateBlocksEveryNetworkPath() async {
        struct GateError: Error {}
        let mock = MockHTTP { _ in SGZaloHTTPResponse(data: Data(), statusCode: 200) }
        let transport = SGZaloWebTransport(
            session: makeSession(), proxyGate: { throw GateError() }, httpClient: mock)
        do {
            _ = try await transport.requestQR()
            XCTFail("gate phải chặn")
        } catch let error as SGZaloTransportError {
            XCTAssertEqual(error, .notConnected)
        } catch { XCTFail("sai lỗi") }
        XCTAssertTrue(mock.requests.isEmpty)
    }

    func testNoHTTPClientFailsClosed() async {
        let transport = SGZaloWebTransport(session: makeSession(), proxyGate: {})
        do {
            _ = try await transport.requestQR()
            XCTFail("không client phải fail-closed")
        } catch let error as SGZaloTransportError {
            XCTAssertEqual(error, .notConnected)
        } catch { XCTFail("sai lỗi") }
    }

    func testCookieJarDomainPathExpiry() {
        let jar = SGZaloCookieJar()
        let url = URL(string: "https://id.zalo.me/account")!
        jar.capture(setCookieHeaders: [
            "a=1; Domain=.zalo.me; Path=/; Secure",
            "b=2; Domain=chat.zalo.me; Path=/private",
            "c=3; Domain=.zalo.me; Path=/; Expires=Wed, 01 Jan 2020 00:00:00 GMT",
        ], responseURL: url, now: Date(timeIntervalSince1970: 1_700_000_000))
        let header = jar.cookieHeader(
            for: URL(string: "https://wpa.chat.zalo.me/api/login")!,
            now: Date(timeIntervalSince1970: 1_700_000_000)) ?? ""
        XCTAssertTrue(header.contains("a=1"))
        XCTAssertFalse(header.contains("b=2"))
        XCTAssertFalse(header.contains("c=3"))
        XCTAssertNil(jar.cookieHeader(for: URL(string: "https://example.com/")!))
    }

    func testListenerCipherPingMessageReconnectRotate() async throws {
        let cipherFrame = SGZaloWSFrame.encode(
            cmd: 1, subCmd: 1, payloadJSON: Data("{\"key\":\"a2V5\"}".utf8))
        let messagePayload: [String: Any] = ["data": "{\"msgs\":[{\"msgId\":\"m1\",\"uidFrom\":\"u9\",\"idTo\":\"12345\",\"content\":\"hi\",\"ts\":1700000000000,\"dName\":\"Khách\"}]}", "encrypt": 0]
        let messageFrame = SGZaloWSFrame.encode(
            cmd: 501, subCmd: 0,
            payloadJSON: try JSONSerialization.data(withJSONObject: messagePayload))
        let first = MockWSConnection(frames: [cipherFrame, messageFrame], closeCode: 1006)
        let second = MockWSConnection(frames: [], closeCode: 3000)
        let wsClient = MockWSClient(connections: [first, second])
        let settings = SGZaloSocketSettings(
            pingIntervalMs: 60_000, closeAndRetryCodes: [1006],
            rotateErrorCodes: [1006], retries: ["1006": .init(timesMs: [1], max: 2)])
        let events = EventBox()
        let listener = SGZaloWebListener(
            account: SGAccountKey(platform: .zalo, localAccountID: "shop1"),
            urls: ["wss://ws1.example/ws", "wss://ws2.example/ws"],
            settings: settings, userAgent: "UA", apiType: 30, apiVersion: 695,
            selfUID: "12345", cookieHeaderProvider: { "zpsid=abc" },
            proxyGate: {}, webSocketClient: wsClient,
            sleepMs: { _ in }, onEvent: { events.append($0) })
        listener.start()
        // Chờ listener chạy hết hai kết nối (mock không chờ mạng thật).
        for _ in 0..<200 where !events.hasDuplicate {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        listener.stop()
        XCTAssertTrue(events.hasCipherKey)
        XCTAssertEqual(events.messages.first?.text, "hi")
        XCTAssertEqual(events.messages.first?.conversationID, "u9")
        XCTAssertTrue(events.hasDuplicate)
        XCTAssertEqual(wsClient.requests.count, 2)
        XCTAssertTrue(wsClient.requests[1].url?.absoluteString.contains("ws2.example") == true)
        XCTAssertEqual(wsClient.requests[0].value(forHTTPHeaderField: "Cookie"), "zpsid=abc")
        // Ping frame cmd 2/1 đã gửi sau cipherKey.
        XCTAssertTrue(first.sent.contains {
            SGZaloWSFrame.decodeHeader($0)?.cmd == 2
        })
    }

    final class EventBox: @unchecked Sendable {
        final class Counter: @unchecked Sendable {
            private var value = 0
            private let lock = NSLock()
            func next() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
        }
        private var events: [SGZaloListenerEvent] = []
        private let lock = NSLock()
        func append(_ event: SGZaloListenerEvent) {
            lock.lock(); events.append(event); lock.unlock()
        }
        var hasCipherKey: Bool {
            lock.lock(); defer { lock.unlock() }
            return events.contains { if case .cipherKeyReceived = $0 { return true }; return false }
        }
        var hasDuplicate: Bool {
            lock.lock(); defer { lock.unlock() }
            return events.contains { if case .duplicateConnection = $0 { return true }; return false }
        }
        var messages: [SGZaloRawMessage] {
            lock.lock(); defer { lock.unlock() }
            return events.compactMap { if case .message(let raw) = $0 { return raw }; return nil }
        }
    }
}
