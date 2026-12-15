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
}
