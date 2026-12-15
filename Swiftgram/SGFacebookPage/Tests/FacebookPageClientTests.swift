import XCTest
import SGBusinessCore
import SGFacebookPage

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
}
