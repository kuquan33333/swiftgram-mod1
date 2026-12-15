import XCTest
import SGBusinessCore
import SGFacebookPage

private struct FailingTransport: SGFacebookPageTransport {
    var error: SGFBTransportError
    func sendMessage(pageID: String, recipientPSID: String, text: String) async throws -> String { throw error }
    func sendPrivateReply(pageID: String, commentID: String, text: String) async throws -> String { throw error }
}

private struct StubTransport: SGFacebookPageTransport {
    func sendMessage(pageID: String, recipientPSID: String, text: String) async throws -> String { "fb-m1" }
    func sendPrivateReply(pageID: String, commentID: String, text: String) async throws -> String { "fb-pr1" }
}

final class FacebookPageClientTests: XCTestCase {
    private func makeClient() -> SGFacebookPageClient {
        SGFacebookPageClient(page: SGFacebookPage(
            id: "page1",
            name: "Anh Khoi",
            accountKey: SGAccountKey(platform: .facebookPage, localAccountID: "page1")
        ))
    }

    func testWindow24h() async {
        let client = makeClient()
        let now = Date()
        let raw = SGFBWebhookEvent(
            pageID: "page1", senderPSID: "psid1", senderName: "Lan Anh",
            messageID: "m1", text: "Ship Hải Phòng bao lâu?", timestamp: now
        )
        XCTAssertNotNil(client.normalize(raw))
        XCTAssertNil(client.normalize(raw)) // trùng sự kiện

        let inside = await client.sendMessage(toPSID: "psid1", text: "Dạ 2 ngày ạ", transport: StubTransport(), now: now.addingTimeInterval(3600))
        XCTAssertEqual(inside, .sent(messageID: "fb-m1"))

        let outside = await client.sendMessage(
            toPSID: "psid1", text: "Dạ 2 ngày ạ", transport: StubTransport(),
            now: now.addingTimeInterval(25 * 3600)
        )
        XCTAssertEqual(outside, .outsideWindow)
    }

    func testPrivateReplyAndWrongPage() async {
        let client = makeClient()
        let outcome = await client.sendPrivateReply(commentID: "cmt1", text: "Em inbox chị nhé", transport: StubTransport())
        XCTAssertEqual(outcome, .sent(messageID: "fb-pr1"))

        let wrong = SGFBWebhookEvent(
            pageID: "other", senderPSID: "p", messageID: "m9", text: "hi", timestamp: Date()
        )
        XCTAssertNil(client.normalize(wrong))
    }

    func testPrivateReplyOnlyOnce() async {
        let client = makeClient()
        let first = await client.sendPrivateReply(commentID: "cmt1", text: "hi", transport: StubTransport())
        XCTAssertEqual(first, .sent(messageID: "fb-pr1"))
        let second = await client.sendPrivateReply(commentID: "cmt1", text: "hi nữa", transport: StubTransport())
        XCTAssertEqual(second, .alreadyReplied)
        XCTAssertTrue(client.hasPrivateReplied(commentID: "cmt1"))
        // Bình luận khác vẫn gửi được.
        let other = await client.sendPrivateReply(commentID: "cmt2", text: "hi", transport: StubTransport())
        XCTAssertEqual(other, .sent(messageID: "fb-pr1"))
    }

    func testPrivateReplyAmbiguousLocksCommentRejectedAllowsRetry() async {
        let client = makeClient()
        let ambiguous = await client.sendPrivateReply(
            commentID: "cmtA", text: "hi",
            transport: FailingTransport(error: .ambiguous("timeout"))
        )
        XCTAssertEqual(ambiguous, .unknown(reason: "timeout"))
        let retry = await client.sendPrivateReply(commentID: "cmtA", text: "hi", transport: StubTransport())
        XCTAssertEqual(retry, .alreadyReplied)

        let rejected = await client.sendPrivateReply(
            commentID: "cmtB", text: "hi",
            transport: FailingTransport(error: .rejected("bad"))
        )
        XCTAssertEqual(rejected, .failed(reason: "bad"))
        let retryB = await client.sendPrivateReply(commentID: "cmtB", text: "hi", transport: StubTransport())
        XCTAssertEqual(retryB, .sent(messageID: "fb-pr1"))
    }

    func testTokenExpiredStopsUntilReconnect() async {
        let client = makeClient()
        let now = Date()
        _ = client.normalize(SGFBWebhookEvent(
            pageID: "page1", senderPSID: "psid1", messageID: "m1",
            text: "hi", timestamp: now
        ))
        let expired = await client.sendMessage(
            toPSID: "psid1", text: "hi",
            transport: FailingTransport(error: .tokenExpired), now: now
        )
        XCTAssertEqual(expired, .needsLogin)
        XCTAssertTrue(client.needsLogin)
        // Dừng hẳn: không gọi transport nữa cho cả tin thường lẫn private reply.
        let blocked = await client.sendMessage(toPSID: "psid1", text: "hi", transport: StubTransport(), now: now)
        XCTAssertEqual(blocked, .needsLogin)
        let blockedReply = await client.sendPrivateReply(commentID: "cmtX", text: "hi", transport: StubTransport())
        XCTAssertEqual(blockedReply, .needsLogin)

        client.markReconnected()
        XCTAssertFalse(client.needsLogin)
        let ok = await client.sendMessage(toPSID: "psid1", text: "hi", transport: StubTransport(), now: now)
        XCTAssertEqual(ok, .sent(messageID: "fb-m1"))
    }

    /// Restart app (client mới, cùng safety store): cửa sổ 24h, dedupe,
    /// private-replied và needsLogin đều còn nguyên.
    func testSafetyStateSurvivesRestart() async {
        let safety = SGInMemorySafetyStateStore()
        let page = SGFacebookPage(
            id: "page1", name: "Anh Khoi",
            accountKey: SGAccountKey(platform: .facebookPage, localAccountID: "page1"))
        let now = Date()
        let raw = SGFBWebhookEvent(
            pageID: "page1", senderPSID: "psid1", senderName: "Lan",
            messageID: "m1", text: "hi", timestamp: now)

        let first = SGFacebookPageClient(page: page, safetyStore: safety)
        XCTAssertNotNil(first.normalize(raw))
        let replied = await first.sendPrivateReply(
            commentID: "cmt1", text: "hi", transport: StubTransport())
        XCTAssertEqual(replied, .sent(messageID: "fb-pr1"))
        let expired = await first.sendMessage(
            toPSID: "psid1", text: "hi",
            transport: FailingTransport(error: .tokenExpired), now: now)
        XCTAssertEqual(expired, .needsLogin)

        let restarted = SGFacebookPageClient(page: page, safetyStore: safety)
        XCTAssertTrue(restarted.needsLogin)
        XCTAssertTrue(restarted.hasPrivateReplied(commentID: "cmt1"))
        XCTAssertNil(restarted.normalize(raw)) // dedupe còn nhớ
        XCTAssertTrue(restarted.window(forPSID: "psid1").canReply(now: now.addingTimeInterval(3600)))
        XCTAssertFalse(restarted.window(forPSID: "psid1").canReply(now: now.addingTimeInterval(25 * 3600)))
        let blocked = await restarted.sendPrivateReply(
            commentID: "cmt1", text: "hi nữa", transport: StubTransport())
        XCTAssertEqual(blocked, .needsLogin)

        // Kết nối lại cũng persist: restart nữa vẫn gửi được, nhưng
        // comment cũ vẫn khoá đúng một lần.
        restarted.markReconnected()
        let again = SGFacebookPageClient(page: page, safetyStore: safety)
        XCTAssertFalse(again.needsLogin)
        let second = await again.sendPrivateReply(
            commentID: "cmt1", text: "hi nữa", transport: StubTransport())
        XCTAssertEqual(second, .alreadyReplied)
        let ok = await again.sendMessage(
            toPSID: "psid1", text: "hi", transport: StubTransport(),
            now: now.addingTimeInterval(3600))
        XCTAssertEqual(ok, .sent(messageID: "fb-m1"))
    }

    /// Hai client sống đồng thời cùng safety store (snapshot của client
    /// thứ hai đã cũ): dedupe/cửa sổ/private-reply/needsLogin vẫn đúng
    /// nhờ khoá riêng nguyên tử, không phụ thuộc ảnh chụp lúc khởi tạo.
    func testTwoClientsShareSafetyStateAtomically() async {
        let safety = SGInMemorySafetyStateStore()
        let page = SGFacebookPage(
            id: "page1", name: "Anh Khoi",
            accountKey: SGAccountKey(platform: .facebookPage, localAccountID: "page1"))
        let first = SGFacebookPageClient(page: page, safetyStore: safety)
        let second = SGFacebookPageClient(page: page, safetyStore: safety)
        let now = Date()
        let raw = SGFBWebhookEvent(
            pageID: "page1", senderPSID: "psid1", senderName: "Lan",
            messageID: "m1", text: "hi", timestamp: now)

        XCTAssertNotNil(first.normalize(raw))
        XCTAssertNil(second.normalize(raw)) // dedupe claim dùng chung
        // Cửa sổ 24h client thứ hai thấy ngay dù snapshot của nó trống.
        XCTAssertTrue(second.window(forPSID: "psid1")
            .canReply(now: now.addingTimeInterval(3600)))

        let replied = await first.sendPrivateReply(
            commentID: "cmt1", text: "hi", transport: StubTransport())
        XCTAssertEqual(replied, .sent(messageID: "fb-pr1"))
        let duplicate = await second.sendPrivateReply(
            commentID: "cmt1", text: "hi nữa", transport: StubTransport())
        XCTAssertEqual(duplicate, .alreadyReplied)
        XCTAssertTrue(second.hasPrivateReplied(commentID: "cmt1"))

        // Token hết hạn ở client này, client kia dừng gửi ngay.
        let expired = await first.sendMessage(
            toPSID: "psid1", text: "hi",
            transport: FailingTransport(error: .tokenExpired), now: now)
        XCTAssertEqual(expired, .needsLogin)
        XCTAssertTrue(second.needsLogin)
        let blocked = await second.sendMessage(
            toPSID: "psid1", text: "hi", transport: StubTransport(), now: now)
        XCTAssertEqual(blocked, .needsLogin)

        second.markReconnected()
        XCTAssertFalse(first.needsLogin)
        let ok = await first.sendMessage(
            toPSID: "psid1", text: "hi", transport: StubTransport(), now: now)
        XCTAssertEqual(ok, .sent(messageID: "fb-m1"))
    }
}
