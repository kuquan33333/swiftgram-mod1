import XCTest
import SGBusinessCore
import SGZaloWeb

private struct StubTransport: SGZaloTransport {
    var sendResult: Result<String, Error> = .success("m-out-1")
    func requestQR() async throws -> (payload: String, expiresAt: Date) {
        ("qr-payload", Date().addingTimeInterval(120))
    }
    func pollQR() async throws -> SGZaloQREvent { .scanned }
    func sendText(conversationID: String, text: String) async throws -> String {
        try sendResult.get()
    }
}

final class ZaloWebClientTests: XCTestCase {
    private func makeClient() -> SGZaloWebClient {
        SGZaloWebClient(accountKey: SGAccountKey(platform: .zalo, localAccountID: "shop1"))
    }

    func testQRStateMachine() {
        let client = makeClient()
        let now = Date()
        XCTAssertTrue(client.apply(.qrIssued(payload: "x", expiresAt: now.addingTimeInterval(60)), now: now))
        XCTAssertTrue(client.apply(.scanned, now: now))
        XCTAssertTrue(client.apply(.authorized(remoteAccountID: "zalo-1"), now: now))
        XCTAssertTrue(client.qrState.isAuthorized)
        // Sai thứ tự bị bỏ qua.
        XCTAssertFalse(client.apply(.scanned, now: now))
    }

    func testQRExpiry() {
        let client = makeClient()
        let now = Date()
        _ = client.apply(.qrIssued(payload: "x", expiresAt: now.addingTimeInterval(10)), now: now)
        client.refreshExpiry(now: now.addingTimeInterval(11))
        XCTAssertEqual(client.qrState, .expired)
    }

    func testNormalizeDedupes() {
        let client = makeClient()
        let raw = SGZaloRawMessage(
            messageID: "m1", conversationID: "c1", senderID: "u1",
            senderName: "Minh Hằng", text: "Còn màu đen không ạ?",
            timestamp: Date(), unreadCount: 1
        )
        let first = client.normalize(raw)
        XCTAssertNotNil(first)
        XCTAssertEqual(first?.summary.title, "Minh Hằng")
        XCTAssertEqual(first?.event.message.conversation.account.platform, .zalo)
        XCTAssertNil(client.normalize(raw))
    }

    func testSendQueueAndAmbiguousBecomesUnknown() async {
        let client = makeClient()
        let now = Date()
        _ = client.apply(.qrIssued(payload: "x", expiresAt: now.addingTimeInterval(60)), now: now)
        _ = client.apply(.authorized(remoteAccountID: "zalo-1"), now: now)

        let job = client.enqueueSend(conversationID: "c1", text: "Dạ còn ạ", idempotencyKey: "k1", now: now)
        XCTAssertEqual(job?.state, .queued)
        // Trùng idempotency key bị chặn.
        XCTAssertNil(client.enqueueSend(conversationID: "c1", text: "Dạ còn ạ", idempotencyKey: "k1", now: now))

        let done = await client.processNext(transport: StubTransport(), now: now)
        XCTAssertEqual(done?.state, .succeeded)

        _ = client.enqueueSend(conversationID: "c1", text: "Tin 2", idempotencyKey: "k2", now: now)
        let ambiguous = StubTransport(sendResult: .failure(SGZaloTransportError.ambiguous("timeout")))
        let unknown = await client.processNext(transport: ambiguous, now: now)
        XCTAssertEqual(unknown?.state, .unknown)
    }
}
