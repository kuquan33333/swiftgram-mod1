import XCTest
import SGBusinessCore
import SGZaloWeb

private struct StubTransport: SGZaloTransport {
    var sendResult: Result<String, Error> = .success("m-out-1")
    func requestQR() async throws -> (payload: String, expiresAt: Date) {
        ("qr-payload", Date().addingTimeInterval(120))
    }
    func pollQR() async throws -> SGZaloQREvent { .scanned }
    func sendText(conversationID: String, isGroup: Bool, text: String) async throws -> String {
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
        let unknown = await client.processNext(transport: ambiguous, now: now.addingTimeInterval(30))
        XCTAssertEqual(unknown?.state, .unknown)
    }

    private func authorizedClient(rateLimiter: SGRateLimiter = SGRateLimiter()) -> SGZaloWebClient {
        let client = SGZaloWebClient(
            accountKey: SGAccountKey(platform: .zalo, localAccountID: "shop1"),
            rateLimiter: rateLimiter
        )
        let now = Date()
        _ = client.apply(.qrIssued(payload: "x", expiresAt: now.addingTimeInterval(60)), now: now)
        _ = client.apply(.authorized(remoteAccountID: "zalo-1"), now: now)
        return client
    }

    func testTransientFailureDoesNotKillAuthorizedSession() {
        let client = authorizedClient()
        XCTAssertFalse(client.apply(.failed(reason: "network-blip")))
        XCTAssertTrue(client.qrState.isAuthorized)
        XCTAssertEqual(client.degradedReason, "network-blip")
        XCTAssertTrue(client.apply(.authFailed(reason: "session-expired")))
        XCTAssertFalse(client.qrState.isAuthorized)
    }

    func testSpacingDelayBoundsAndEnforcement() async {
        XCTAssertGreaterThanOrEqual(SGZaloWebClient.spacingDelay(textLength: 0, jitterUnit: 0), 8)
        XCTAssertLessThanOrEqual(SGZaloWebClient.spacingDelay(textLength: 500, jitterUnit: 1), 25)

        let client = authorizedClient()
        let now = Date()
        _ = client.enqueueSend(conversationID: "c1", text: "Tin 1", idempotencyKey: "s1", now: now)
        _ = client.enqueueSend(conversationID: "c1", text: "Tin 2", idempotencyKey: "s2", now: now)
        let first = await client.processNext(transport: StubTransport(), now: now, jitterUnit: 0)
        XCTAssertEqual(first?.state, .succeeded)
        // Ngay lập tức: bị giãn cách chặn.
        let tooSoon = await client.processNext(transport: StubTransport(), now: now.addingTimeInterval(1), jitterUnit: 0)
        XCTAssertNil(tooSoon)
        let later = await client.processNext(transport: StubTransport(), now: now.addingTimeInterval(30), jitterUnit: 0)
        XCTAssertEqual(later?.state, .succeeded)
    }

    func testRateLimitCountsAttempts() async {
        let client = authorizedClient(rateLimiter: SGRateLimiter(perMinute: 1, perDay: 100))
        let now = Date()
        _ = client.enqueueSend(conversationID: "c1", text: "Tin 1", idempotencyKey: "r1", now: now)
        _ = client.enqueueSend(conversationID: "c1", text: "Tin 2", idempotencyKey: "r2", now: now)
        let failing = StubTransport(sendResult: .failure(SGZaloTransportError.rejected("no")))
        let first = await client.processNext(transport: failing, now: now, jitterUnit: 0)
        XCTAssertEqual(first?.state, .failed)
        // Lần thử lỗi đã tính trần 1/phút: tin 2 sau giãn cách vẫn bị chặn.
        let second = await client.processNext(transport: StubTransport(), now: now.addingTimeInterval(30), jitterUnit: 0)
        XCTAssertNil(second)
    }

    func testCircuitBreakerThreeFailuresStops30Minutes() async {
        let client = authorizedClient()
        let now = Date()
        let failing = StubTransport(sendResult: .failure(SGZaloTransportError.rejected("no")))
        for i in 0..<4 {
            _ = client.enqueueSend(conversationID: "c1", text: "Tin \(i)", idempotencyKey: "cb\(i)", now: now)
        }
        for i in 0..<3 {
            let job = await client.processNext(
                transport: failing,
                now: now.addingTimeInterval(Double(i) * 30),
                jitterUnit: 0
            )
            XCTAssertEqual(job?.state, .failed)
        }
        XCTAssertEqual(client.consecutiveSendFailures, 3)
        XCTAssertTrue(client.isCircuitOpen(now: now.addingTimeInterval(90)))
        // Trong 30 phút: không gửi nữa dù hàng đợi còn tin.
        let blocked = await client.processNext(transport: StubTransport(), now: now.addingTimeInterval(120), jitterUnit: 0)
        XCTAssertNil(blocked)
        // Sau 30 phút: chạy lại, thành công thì reset bộ đếm.
        let resumed = await client.processNext(
            transport: StubTransport(),
            now: now.addingTimeInterval(60 + 30 * 60 + 1),
            jitterUnit: 0
        )
        XCTAssertEqual(resumed?.state, .succeeded)
        XCTAssertEqual(client.consecutiveSendFailures, 0)
        XCTAssertFalse(client.isCircuitOpen(now: now.addingTimeInterval(60 + 30 * 60 + 2)))
    }

    /// Restart app (client mới, cùng safety store): dedupe, trần lần thử,
    /// spacing và circuit breaker đều không reset.
    func testSafetyStateSurvivesRestart() async {
        let safety = SGInMemorySafetyStateStore()
        let accountKey = SGAccountKey(platform: .zalo, localAccountID: "shop1")
        let now = Date()
        func authorized() -> SGZaloWebClient {
            let client = SGZaloWebClient(
                accountKey: accountKey,
                rateLimiter: SGRateLimiter(perMinute: 100, perDay: 100),
                safetyStore: safety)
            _ = client.apply(.qrIssued(payload: "x", expiresAt: now.addingTimeInterval(3600)), now: now)
            _ = client.apply(.authorized(remoteAccountID: "zalo-1"), now: now)
            return client
        }
        let raw = SGZaloRawMessage(
            messageID: "m1", conversationID: "c1", senderID: "u1",
            senderName: "Hằng", text: "hi", timestamp: now)

        let first = authorized()
        XCTAssertNotNil(first.normalize(raw))
        let failing = StubTransport(sendResult: .failure(SGZaloTransportError.rejected("no")))
        for i in 0..<3 {
            _ = first.enqueueSend(
                conversationID: "c1", text: "Tin \(i)",
                idempotencyKey: "cb\(i)", now: now)
            let job = await first.processNext(
                transport: failing,
                now: now.addingTimeInterval(Double(i) * 30), jitterUnit: 0)
            XCTAssertEqual(job?.state, .failed)
        }
        XCTAssertTrue(first.isCircuitOpen(now: now.addingTimeInterval(90)))

        let restarted = authorized()
        XCTAssertNil(restarted.normalize(raw)) // dedupe còn nhớ
        XCTAssertEqual(restarted.consecutiveSendFailures, 3)
        XCTAssertTrue(restarted.isCircuitOpen(now: now.addingTimeInterval(90)))
        XCTAssertEqual(restarted.rateLimiter.sentToday(account: accountKey, now: now.addingTimeInterval(60)), 3)
        XCTAssertNotNil(restarted.nextAllowedSendAt)
        // Circuit còn mở sau restart: không gửi được dù hàng đợi có tin.
        _ = restarted.enqueueSend(
            conversationID: "c1", text: "Tin nữa", idempotencyKey: "cb3", now: now)
        let blocked = await restarted.processNext(
            transport: StubTransport(), now: now.addingTimeInterval(120), jitterUnit: 0)
        XCTAssertNil(blocked)
        // Hết 30 phút circuit: gửi lại được và bộ đếm reset bền vững.
        let resumed = await restarted.processNext(
            transport: StubTransport(),
            now: now.addingTimeInterval(60 + 30 * 60 + 1), jitterUnit: 0)
        XCTAssertEqual(resumed?.state, .succeeded)
        let again = authorized()
        XCTAssertEqual(again.consecutiveSendFailures, 0)
        XCTAssertFalse(again.isCircuitOpen(now: now.addingTimeInterval(60 + 30 * 60 + 2)))
    }

    /// Restart với cùng job store: tin đang xếp còn payload và gửi được;
    /// ambiguous -> unknown không gửi lại; notConnected retry backoff
    /// rồi dead-letter khi hết lượt.
    func testDurableQueueRestartAmbiguousAndRetry() async {
        let jobStore = SGInMemoryJobStore()
        let accountKey = SGAccountKey(platform: .zalo, localAccountID: "shop1")
        let now = Date()
        func authorized() -> SGZaloWebClient {
            let client = SGZaloWebClient(
                accountKey: accountKey,
                rateLimiter: SGRateLimiter(perMinute: 100, perDay: 100),
                jobStore: jobStore)
            _ = client.apply(.qrIssued(payload: "x", expiresAt: now.addingTimeInterval(3600)), now: now)
            _ = client.apply(.authorized(remoteAccountID: "zalo-1"), now: now)
            return client
        }
        let first = authorized()
        _ = first.enqueueSend(conversationID: "c1", text: "Tin bền", idempotencyKey: "d1", now: now)
        _ = first.enqueueSend(conversationID: "c1", text: "Tin mơ hồ", idempotencyKey: "d2", now: now)
        _ = first.enqueueSend(conversationID: "c1", text: "Tin retry", idempotencyKey: "d3", now: now)

        // Client mới (restart) vẫn thấy hàng đợi + payload.
        let restarted = authorized()
        let sent = await restarted.processNext(transport: StubTransport(), now: now, jitterUnit: 0)
        XCTAssertEqual(sent?.state, .succeeded)
        XCTAssertEqual(sent?.payload?.text, "Tin bền")

        let ambiguous = StubTransport(sendResult: .failure(SGZaloTransportError.ambiguous("timeout")))
        let unknown = await restarted.processNext(
            transport: ambiguous, now: now.addingTimeInterval(30), jitterUnit: 0)
        XCTAssertEqual(unknown?.state, .unknown)
        // Xếp lại khoá cũ bị chặn vĩnh viễn.
        XCTAssertNil(restarted.enqueueSend(
            conversationID: "c1", text: "Tin mơ hồ", idempotencyKey: "d2", now: now))

        // notConnected: retry sau backoff 30s, không gửi ngay.
        let offline = StubTransport(sendResult: .failure(SGZaloTransportError.notConnected))
        let retry = await restarted.processNext(
            transport: offline, now: now.addingTimeInterval(60), jitterUnit: 0)
        XCTAssertEqual(retry?.state, .queued)
        XCTAssertEqual(retry?.notBefore, now.addingTimeInterval(90))
        let tooSoon = await restarted.processNext(
            transport: StubTransport(), now: now.addingTimeInterval(89), jitterUnit: 0)
        XCTAssertNil(tooSoon)
        let done = await restarted.processNext(
            transport: StubTransport(), now: now.addingTimeInterval(90), jitterUnit: 0)
        XCTAssertEqual(done?.state, .succeeded)
        XCTAssertEqual(done?.attempts, 2)
    }

    /// Hai client cùng nick/safety store sống đồng thời: dedupe claim và
    /// trần gửi nguyên tử dùng chung, client thứ hai không vượt trần
    /// dù bộ đếm RAM của nó còn trống.
    func testTwoClientsShareDedupeAndRateCap() async {
        let safety = SGInMemorySafetyStateStore()
        let accountKey = SGAccountKey(platform: .zalo, localAccountID: "shop1")
        let now = Date()
        func authorized() -> SGZaloWebClient {
            let client = SGZaloWebClient(
                accountKey: accountKey,
                rateLimiter: SGRateLimiter(perMinute: 1, perDay: 100),
                safetyStore: safety)
            _ = client.apply(.qrIssued(payload: "x", expiresAt: now.addingTimeInterval(3600)), now: now)
            _ = client.apply(.authorized(remoteAccountID: "zalo-1"), now: now)
            return client
        }
        let first = authorized()
        let second = authorized()
        let raw = SGZaloRawMessage(
            messageID: "m1", conversationID: "c1", senderID: "u1",
            senderName: "Hằng", text: "hi", timestamp: now)
        XCTAssertNotNil(first.normalize(raw))
        XCTAssertNil(second.normalize(raw))

        _ = first.enqueueSend(
            conversationID: "c1", text: "Tin 1", idempotencyKey: "s1", now: now)
        _ = second.enqueueSend(
            conversationID: "c1", text: "Tin 2", idempotencyKey: "s2", now: now)
        let sent = await first.processNext(
            transport: StubTransport(), now: now, jitterUnit: 0)
        XCTAssertEqual(sent?.state, .succeeded)
        // Trần 1/phút đã bị client thứ nhất chiếm trong DB dùng chung.
        let blocked = await second.processNext(
            transport: StubTransport(), now: now.addingTimeInterval(30), jitterUnit: 0)
        XCTAssertNil(blocked)
        // Qua một phút thì gửi được.
        let later = await second.processNext(
            transport: StubTransport(), now: now.addingTimeInterval(61), jitterUnit: 0)
        XCTAssertEqual(later?.state, .succeeded)
    }
}

final class ZaloAuditFixTests: XCTestCase {
    private func authorizedClient() -> SGZaloWebClient {
        let client = SGZaloWebClient(
            accountKey: SGAccountKey(platform: .zalo, localAccountID: "shop1"))
        let now = Date()
        _ = client.apply(.qrIssued(payload: "x", expiresAt: now.addingTimeInterval(60)), now: now)
        _ = client.apply(.authorized(remoteAccountID: "zalo-1"), now: now)
        return client
    }

    func testGroupTitleUsesConversationTitle() {
        let client = authorizedClient()
        let raw = SGZaloRawMessage(
            messageID: "g1", conversationID: "grp1", senderID: "u1",
            senderName: "Minh Hằng", conversationTitle: "Nhóm khách VIP",
            text: "hi", timestamp: Date(), isGroup: true)
        XCTAssertEqual(client.normalize(raw)?.summary.title, "Nhóm khách VIP")
    }

    func testEmptyIdentifiersAndTextRejected() {
        let client = authorizedClient()
        XCTAssertNil(client.normalize(SGZaloRawMessage(
            messageID: "", conversationID: "c1", senderID: "u1",
            senderName: "A", text: "hi", timestamp: Date())))
        XCTAssertNil(client.enqueueSend(
            conversationID: "", text: "hi", idempotencyKey: "e1"))
        XCTAssertNil(client.enqueueSend(
            conversationID: "c1", text: "   ", idempotencyKey: "e2"))
    }

    func testBeginQRLoginDoesNotReissueWhileWaiting() async throws {
        final class CountingTransport: SGZaloTransport, @unchecked Sendable {
            var requests = 0
            func requestQR() async throws -> (payload: String, expiresAt: Date) {
                requests += 1
                return ("qr-\(requests)", Date().addingTimeInterval(120))
            }
            func pollQR() async throws -> SGZaloQREvent { .scanned }
            func sendText(conversationID: String, isGroup: Bool, text: String) async throws -> String { "m" }
        }
        let client = SGZaloWebClient(
            accountKey: SGAccountKey(platform: .zalo, localAccountID: "shop1"))
        let transport = CountingTransport()
        try await client.beginQRLogin(transport: transport)
        try await client.beginQRLogin(transport: transport)
        XCTAssertEqual(transport.requests, 1)
    }

    func testNotConnectedDoesNotOpenCircuit() async {
        let client = authorizedClient()
        let now = Date()
        let offline = StubTransport(
            sendResult: .failure(SGZaloTransportError.notConnected))
        for index in 0..<3 {
            _ = client.enqueueSend(
                conversationID: "c1", text: "Tin \(index)",
                idempotencyKey: "nc-\(index)", now: now)
            _ = await client.processNext(
                transport: offline, now: now.addingTimeInterval(Double(index) * 30))
        }
        XCTAssertFalse(client.isCircuitOpen(now: now.addingTimeInterval(120)))
        XCTAssertEqual(client.consecutiveSendFailures, 0)
    }
}

private final class CountingZaloTransport: SGZaloTransport, @unchecked Sendable {
    private(set) var sendCount = 0
    func requestQR() async throws -> (payload: String, expiresAt: Date) {
        ("qr", Date().addingTimeInterval(120))
    }
    func pollQR() async throws -> SGZaloQREvent { .scanned }
    func sendText(conversationID: String, isGroup: Bool, text: String) async throws -> String {
        sendCount += 1
        return "m1"
    }
}

extension ZaloWebClientTests {
    func testSendGatePausesBeforeTransport() async {
        let client = authorizedClient()
        let now = Date()
        _ = client.enqueueSend(
            conversationID: "c1", text: "Campaign", idempotencyKey: "gate1",
            metadata: ["campaignID": "c1"], now: now)
        let transport = CountingZaloTransport()
        let processed = await client.processNext(
            transport: transport, sendGate: { _ in false }, now: now)
        XCTAssertEqual(processed?.state, .paused)
        XCTAssertEqual(processed?.lastError, "send-gate-closed")
        XCTAssertEqual(transport.sendCount, 0)
    }
}
