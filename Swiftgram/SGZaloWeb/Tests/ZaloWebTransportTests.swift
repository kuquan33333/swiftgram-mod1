import XCTest
import SGBusinessCore
@testable import SGZaloWeb

final class ZaloWebTransportTests: XCTestCase {
    func testAPIURLAddsZpwParams() {
        let url = SGZaloWebEndpoint.apiURL(
            "https://wpa.chat.zalo.me/api/login/getLoginInfo",
            apiType: 30, apiVersion: 695, extra: ["nretry": "0"])
        let text = url?.absoluteString ?? ""
        XCTAssertTrue(text.contains("zpw_ver=695"))
        XCTAssertTrue(text.contains("zpw_type=30"))
        XCTAssertTrue(text.contains("nretry=0"))
    }

    func testLoginVersionExtraction() {
        let html = "<script src=\"https://stc-zlogin.zdn.vn/main-1.2.3.js\"></script>"
        XCTAssertEqual(SGZaloWebEndpoint.loginVersion(fromHTML: html), "1.2.3")
        XCTAssertNil(SGZaloWebEndpoint.loginVersion(fromHTML: "<html></html>"))
    }

    func testQRForms() {
        XCTAssertEqual(
            SGZaloWebEndpoint.qrForm(step: "waiting-confirm", version: "1.0", code: "abc").map { $0.0 },
            ["code", "gToken", "gAction", "continue", "v"])
        XCTAssertTrue(SGZaloWebEndpoint.qrForm(step: "unknown", version: "1.0").isEmpty)
    }

    func testWSFrameRoundTrip() {
        let payload = Data("{\"eventId\":1}".utf8)
        let frame = SGZaloWSFrame.encode(cmd: 501, subCmd: 0, payloadJSON: payload)
        let decoded = SGZaloWSFrame.decodeHeader(frame)
        XCTAssertEqual(decoded?.version, 1)
        XCTAssertEqual(decoded?.cmd, 501)
        XCTAssertEqual(decoded?.subCmd, 0)
        XCTAssertEqual(decoded?.payload, payload)
        XCTAssertNil(SGZaloWSFrame.decodeHeader(Data([1, 2])))
    }

    func testWSEventKinds() {
        XCTAssertEqual(SGZaloWSFrame.eventKind(cmd: 1, subCmd: 1), .cipherKey)
        XCTAssertEqual(SGZaloWSFrame.eventKind(cmd: 521, subCmd: 0), .groupMessage)
        XCTAssertEqual(SGZaloWSFrame.eventKind(cmd: 3000, subCmd: 0), .duplicateConnection)
        XCTAssertEqual(SGZaloWSFrame.eventKind(cmd: 9999, subCmd: 0), .unknown)
    }

    func testSendTextURLFromServiceMap() {
        let session = SGZaloWebSession(
            account: SGAccountKey(platform: .zalo, localAccountID: "shop1"),
            imei: "imei", userAgent: "ua", cookieRef: "cookie-ref",
            serviceMap: ["chat": ["https://chat.example"], "group": ["https://group.example"]])
        XCTAssertTrue(session.sendTextURL(isGroup: false)?.absoluteString.contains("/api/message/sms") == true)
        XCTAssertTrue(session.sendTextURL(isGroup: true)?.absoluteString.contains("/api/group/sendmsg") == true)
        XCTAssertTrue(session.sendTextURL(isGroup: true, hasMention: true)?.absoluteString.contains("/api/group/mention") == true)
    }

    func testProxyGateBlocksTransport() async {
        struct GateError: Error {}
        let session = SGZaloWebSession(
            account: SGAccountKey(platform: .zalo, localAccountID: "shop1"),
            imei: "imei", userAgent: "ua", cookieRef: "cookie-ref")
        let transport = SGZaloWebTransport(session: session, proxyGate: { throw GateError() })
        do {
            _ = try await transport.requestQR()
            XCTFail("proxy gate phải chặn")
        } catch let error as SGZaloTransportError {
            XCTAssertEqual(error, .notConnected)
        } catch {
            XCTFail("sai loại lỗi: \(error)")
        }
    }
}
