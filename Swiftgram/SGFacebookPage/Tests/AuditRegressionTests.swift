import XCTest
import SGBusinessCore
@testable import SGFacebookPage

final class FacebookAuditRegressionTests: XCTestCase {
    func testFutureWindowDoesNotOpen() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let window = SGFBMessageWindow(lastUserMessageAt: now.addingTimeInterval(3600))
        XCTAssertFalse(window.canReply(now: now))
        XCTAssertEqual(window.remaining(now: now), SGFBMessageWindow.windowLength)
    }

    func testGraphErrorIn2xxAnd401AreTokenExpired() {
        let body = Data(#"{"error":{"code":190,"message":"expired"}}"#.utf8)
        XCTAssertThrowsError(
            try SGFacebookGraphRequestBuilder.parseResponse(data: body, statusCode: 200)
        ) { XCTAssertEqual($0 as? SGFBTransportError, .tokenExpired) }
        XCTAssertThrowsError(
            try SGFacebookGraphRequestBuilder.parseResponse(data: Data(), statusCode: 401)
        ) { XCTAssertEqual($0 as? SGFBTransportError, .tokenExpired) }
        let stringCode = Data(#"{"error":{"code":"613","message":"rate"}}"#.utf8)
        XCTAssertThrowsError(
            try SGFacebookGraphRequestBuilder.parseResponse(data: stringCode, statusCode: 400)
        ) { XCTAssertEqual($0 as? SGFBTransportError, .transient("rate")) }
    }

    func testGraphRequestRejectsPathInjection() {
        XCTAssertThrowsError(try SGFacebookGraphRequestBuilder.makeSendMessageRequest(
            graphVersion: "v21.0", pageID: "../me", recipientPSID: "1",
            text: "hi", pageAccessToken: "token"))
        XCTAssertThrowsError(try SGFacebookGraphRequestBuilder.makeSendMessageRequest(
            graphVersion: "v21.0/../../me", pageID: "123", recipientPSID: "1",
            text: "hi", pageAccessToken: "token"))
    }

    func testRelayBuildersRejectCredentialQueryAndBlankKey() {
        let key = String(repeating: "r", count: 32)
        for raw in ["https://user:pass@relay.example.com",
                    "https://relay.example.com?x=1",
                    "https://relay.example.com#frag"] {
            XCTAssertThrowsError(try SGFBRelayClient.makePollRequest(
                relayBaseURL: URL(string: raw)!, pageID: "123", relayAPIKey: key), raw)
        }
        XCTAssertThrowsError(try SGFBRelayClient.makePollRequest(
            relayBaseURL: URL(string: "https://relay.example.com")!,
            pageID: "123", relayAPIKey: String(repeating: " ", count: 32)))
    }

    func testCanMessageFailClosedWithoutTasks() {
        let option = SGFBPageOption(id: "1", name: "P", accessToken: "t", tasks: [])
        XCTAssertFalse(option.canMessage)
    }

    func testPrivateReplyOlderThanSevenDaysBlocked() async {
        let page = SGFacebookPage(
            id: "123", name: "Shop",
            accountKey: SGAccountKey(platform: .facebookPage, localAccountID: "123"))
        let client = SGFacebookPageClient(page: page)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = SGFBWebhookEvent(
            pageID: "123", senderPSID: "u1", messageID: "c1", text: "hi",
            timestamp: now.addingTimeInterval(-8 * 24 * 3600),
            kind: .comment, commentID: "c1")
        XCTAssertNotNil(client.normalize(old, receivedAt: now))
        XCTAssertNil(client.enqueuePrivateReply(
            commentID: "c1", text: "Dạ shop tư vấn ạ",
            idempotencyKey: "pr-old", now: now))
        // Bình luận 6 ngày vẫn xếp được.
        let fresh = SGFBWebhookEvent(
            pageID: "123", senderPSID: "u2", messageID: "c2", text: "hi",
            timestamp: now.addingTimeInterval(-6 * 24 * 3600),
            kind: .comment, commentID: "c2")
        XCTAssertNotNil(client.normalize(fresh, receivedAt: now))
        XCTAssertNotNil(client.enqueuePrivateReply(
            commentID: "c2", text: "Dạ shop tư vấn ạ",
            idempotencyKey: "pr-fresh", now: now))
    }

    func testTokenResponseStringExpiresIn() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let parsed = try SGFBOAuth.parseTokenResponse(
            Data(#"{"access_token":"t","expires_in":"3600"}"#.utf8), now: now)
        XCTAssertEqual(parsed.expiresAt, now.addingTimeInterval(3600))
    }
}
