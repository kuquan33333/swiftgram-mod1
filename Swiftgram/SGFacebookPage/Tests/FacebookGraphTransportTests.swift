import XCTest
import SGFacebookPage

final class FacebookGraphTransportTests: XCTestCase {
    func testSendMessageRequestShape() throws {
        let request = try SGFacebookGraphRequestBuilder.makeSendMessageRequest(
            graphVersion: "v21.0", pageID: "123", recipientPSID: "psid-1",
            text: "Xin chào", pageAccessToken: "token-test"
        )
        XCTAssertEqual(request.url?.absoluteString, "https://graph.facebook.com/v21.0/123/messages")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token-test")
        XCTAssertFalse(request.url!.absoluteString.contains("token-test"))
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any]
        XCTAssertEqual((body?["recipient"] as? [String: Any])?["id"] as? String, "psid-1")
        XCTAssertEqual((body?["message"] as? [String: Any])?["text"] as? String, "Xin chào")
    }

    func testPrivateReplyRecipient() throws {
        let request = try SGFacebookGraphRequestBuilder.makePrivateReplyRequest(
            graphVersion: "v21.0", pageID: "123", commentID: "cmt-9",
            text: "Em inbox rồi ạ", pageAccessToken: "token-test"
        )
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any]
        XCTAssertEqual((body?["recipient"] as? [String: Any])?["comment_id"] as? String, "cmt-9")
    }

    func testParseResponses() throws {
        XCTAssertEqual(try SGFacebookGraphRequestBuilder.parseResponse(
            data: Data(#"{"recipient_id":"p","message_id":"mid.1"}"#.utf8), statusCode: 200), "mid.1")
        XCTAssertThrowsError(try SGFacebookGraphRequestBuilder.parseResponse(
            data: Data(#"{"error":{"code":190,"message":"expired"}}"#.utf8), statusCode: 400)) {
            XCTAssertEqual($0 as? SGFBTransportError, .tokenExpired)
        }
        XCTAssertThrowsError(try SGFacebookGraphRequestBuilder.parseResponse(
            data: Data(#"{"error":{"code":100,"message":"bad param"}}"#.utf8), statusCode: 400)) {
            XCTAssertEqual($0 as? SGFBTransportError, .rejected("bad param"))
        }
        XCTAssertThrowsError(try SGFacebookGraphRequestBuilder.parseResponse(
            data: Data("oops".utf8), statusCode: 503)) {
            XCTAssertEqual($0 as? SGFBTransportError, .ambiguous("http-503"))
        }
        // 2xx thiếu message_id: Meta có thể đã nhận, ambiguous chứ không
        // rejected (rejected sẽ mở đường gửi trùng private reply).
        XCTAssertThrowsError(try SGFacebookGraphRequestBuilder.parseResponse(
            data: Data(#"{"recipient_id":"p"}"#.utf8), statusCode: 200)) {
            XCTAssertEqual($0 as? SGFBTransportError, .ambiguous("missing-message-id"))
        }
        // Rate-limit: transient để hàng đợi retry backoff.
        XCTAssertThrowsError(try SGFacebookGraphRequestBuilder.parseResponse(
            data: Data(#"{"error":{"code":613,"message":"rate limit"}}"#.utf8), statusCode: 400)) {
            XCTAssertEqual($0 as? SGFBTransportError, .transient("rate limit"))
        }
        XCTAssertThrowsError(try SGFacebookGraphRequestBuilder.parseResponse(
            data: Data("slow down".utf8), statusCode: 429)) {
            XCTAssertEqual($0 as? SGFBTransportError, .transient("http-429"))
        }
    }
}
