import XCTest
import SGBusinessCore
import SGFacebookPage

private final class MemorySecretStore: SGFBSecretStore, @unchecked Sendable {
    var values: [String: String] = [:]
    func setSecret(_ value: String, ref: String) throws { values[ref] = value }
    func secret(ref: String) throws -> String? { values[ref] }
    func deleteSecret(ref: String) { values.removeValue(forKey: ref) }
}

final class FacebookRelayTests: XCTestCase {

    // MARK: SHA-256 / HMAC vector chuẩn

    func testSHA256AndHMACVectors() {
        XCTAssertEqual(
            SGSHA256.hex(SGSHA256.hash(Data("abc".utf8))),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(
            SGSHA256.hex(SGSHA256.hash(Data())),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        // RFC 4231 test case 1
        let key = Data(repeating: 0x0b, count: 20)
        XCTAssertEqual(
            SGSHA256.hex(SGSHA256.hmac(key: key, message: Data("Hi There".utf8))),
            "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7")
        // RFC 4231 test case 2
        XCTAssertEqual(
            SGSHA256.hex(SGSHA256.hmac(key: Data("Jefe".utf8),
                                         message: Data("what do ya want for nothing?".utf8))),
            "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")
    }

    func testWebhookSignatureValidAndInvalid() {
        let body = Data(#"{"object":"page","entry":[]}"#.utf8)
        let good = "sha256=1a82db3abc2fa71a3fffecfedef579a8468a44850cd8a83a0c56974faff81689"
        XCTAssertTrue(SGFBWebhookSignature.verify(body: body, headerValue: good, appSecret: "test-app-secret"))
        // Sai secret, sửa body, thiếu prefix, header rỗng đều bị chặn.
        XCTAssertFalse(SGFBWebhookSignature.verify(body: body, headerValue: good, appSecret: "wrong"))
        XCTAssertFalse(SGFBWebhookSignature.verify(
            body: Data(#"{"object":"page","entry":[1]}"#.utf8),
            headerValue: good, appSecret: "test-app-secret"))
        XCTAssertFalse(SGFBWebhookSignature.verify(
            body: body, headerValue: String(good.dropFirst(7)), appSecret: "test-app-secret"))
        XCTAssertFalse(SGFBWebhookSignature.verify(body: body, headerValue: nil, appSecret: "test-app-secret"))
        XCTAssertFalse(SGFBWebhookSignature.verify(body: body, headerValue: "sha256=xyz", appSecret: "test-app-secret"))
    }

    func testVerifyChallengeHandshake() {
        XCTAssertEqual(
            SGFBWebhookSignature.verifyChallenge(
                mode: "subscribe", verifyToken: "tok123", challenge: "98765", expectedToken: "tok123"),
            "98765")
        XCTAssertNil(SGFBWebhookSignature.verifyChallenge(
            mode: "subscribe", verifyToken: "sai", challenge: "98765", expectedToken: "tok123"))
        XCTAssertNil(SGFBWebhookSignature.verifyChallenge(
            mode: "unsubscribe", verifyToken: "tok123", challenge: "98765", expectedToken: "tok123"))
    }

    // MARK: Parse payload thật

    func testParseMessagePostbackEchoDelivery() throws {
        let payload = #"""
        {"object":"page","entry":[{"id":"page1","time":1734300000000,"messaging":[
          {"sender":{"id":"psid1"},"recipient":{"id":"page1"},"timestamp":1734300000123,
           "message":{"mid":"m_1","text":"Shop ơi còn hàng không?"}},
          {"sender":{"id":"psid1"},"recipient":{"id":"page1"},"timestamp":1734300001000,
           "postback":{"title":"Xem giá","payload":"VIEW_PRICE"}},
          {"sender":{"id":"page1"},"recipient":{"id":"psid1"},"timestamp":1734300002000,
           "message":{"mid":"m_echo","text":"Dạ còn ạ","is_echo":true}},
          {"sender":{"id":"psid1"},"recipient":{"id":"page1"},"timestamp":1734300003000,
           "delivery":{"mids":["m_1"],"watermark":1734300003000}},
          {"sender":{"id":"psid2"},"recipient":{"id":"page1"},"timestamp":1734300004000,
           "message":{"mid":"m_2","attachments":[{"type":"image","payload":{"url":"https://x/y.jpg"}}]}}
        ]}]}
        """#
        let events = try SGFBWebhookParser.parse(Data(payload.utf8))
        XCTAssertEqual(events.count, 4) // delivery bị bỏ
        XCTAssertEqual(events[0].kind, .message)
        XCTAssertEqual(events[0].senderPSID, "psid1")
        XCTAssertEqual(events[0].text, "Shop ơi còn hàng không?")
        XCTAssertFalse(events[0].isFromPage)
        XCTAssertEqual(events[0].timestamp?.timeIntervalSince1970 ?? 0, 1734300000.123, accuracy: 0.001)
        XCTAssertEqual(events[1].kind, .postback)
        XCTAssertEqual(events[1].text, "Xem giá")
        XCTAssertTrue(events[2].isFromPage)
        XCTAssertEqual(events[2].senderPSID, "psid1") // echo: khách ở recipient
        XCTAssertEqual(events[3].text, "[image]")
    }

    func testParseCommentChange() throws {
        let payload = #"""
        {"object":"page","entry":[{"id":"page1","time":1734300000,"changes":[
          {"field":"feed","value":{"item":"comment","verb":"add","comment_id":"post1_cmt9",
            "post_id":"post1","message":"Giá bao nhiêu shop?",
            "from":{"id":"user77","name":"Minh Anh"},"created_time":1734300000}},
          {"field":"feed","value":{"item":"comment","verb":"remove","comment_id":"post1_cmt8",
            "from":{"id":"user77"},"created_time":1734300000}},
          {"field":"feed","value":{"item":"post","verb":"add","post_id":"post2",
            "from":{"id":"page1"},"created_time":1734300000}}
        ]}]}
        """#
        let events = try SGFBWebhookParser.parse(Data(payload.utf8))
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].kind, .comment)
        XCTAssertEqual(events[0].commentID, "post1_cmt9")
        XCTAssertEqual(events[0].messageID, "post1_cmt9")
        XCTAssertEqual(events[0].senderPSID, "user77")
        XCTAssertEqual(events[0].senderName, "Minh Anh")
        XCTAssertFalse(events[0].isFromPage)
    }

    func testParseRejectsWrongObjectAndBadJSON() {
        XCTAssertThrowsError(try SGFBWebhookParser.parse(Data(#"{"object":"user","entry":[]}"#.utf8))) {
            XCTAssertEqual($0 as? SGFBWebhookParseError, .wrongObject("user"))
        }
        XCTAssertThrowsError(try SGFBWebhookParser.parse(Data("khong-phai-json".utf8))) {
            XCTAssertEqual($0 as? SGFBWebhookParseError, .notJSON)
        }
    }

    /// Payload thật đi hết đường: parse → normalize mở cửa sổ 24h,
    /// comment không mở cửa sổ nhưng private reply được.
    func testParsedEventsFeedClient() async throws {
        let payload = #"""
        {"object":"page","entry":[{"id":"page1","messaging":[
          {"sender":{"id":"psid1"},"recipient":{"id":"page1"},"timestamp":1734300000000,
           "message":{"mid":"m_1","text":"hi"}}
        ],"changes":[
          {"field":"feed","value":{"item":"comment","verb":"add","comment_id":"c1",
            "message":"giá?","from":{"id":"user9","name":"Hà"},"created_time":1734300000}}
        ]}]}
        """#
        let page = SGFacebookPage(
            id: "page1", name: "Shop",
            accountKey: SGAccountKey(platform: .facebookPage, localAccountID: "page1"))
        let client = SGFacebookPageClient(page: page)
        let events = try SGFBWebhookParser.parse(Data(payload.utf8))
        XCTAssertEqual(events.count, 2)
        for event in events { XCTAssertNotNil(client.normalize(event)) }
        let at = Date(timeIntervalSince1970: 1734300000 + 3600)
        XCTAssertTrue(client.window(forPSID: "psid1").canReply(now: at))
        XCTAssertFalse(client.window(forPSID: "user9").canReply(now: at))
    }

    // MARK: OAuth / Page token

    func testOAuthLoginURLAndCallback() throws {
        let url = try SGFBOAuth.loginURL(
            appID: "123456", redirectURI: "swiftgram://facebook/callback", state: "state-abc")
        let text = url.absoluteString
        XCTAssertTrue(text.hasPrefix("https://www.facebook.com/v21.0/dialog/oauth?"))
        XCTAssertTrue(text.contains("client_id=123456"))
        XCTAssertTrue(text.contains("pages_messaging"))
        XCTAssertTrue(text.contains("state=state-abc"))

        let callback = URL(string: "swiftgram://facebook/callback?code=CODE123&state=state-abc")!
        XCTAssertEqual(try SGFBOAuth.parseCallback(callback, expectedState: "state-abc"), "CODE123")
        XCTAssertThrowsError(try SGFBOAuth.parseCallback(callback, expectedState: "khac")) {
            XCTAssertEqual($0 as? SGFBOAuthError, .stateMismatch)
        }
        let cancelled = URL(string: "swiftgram://facebook/callback?error=access_denied&error_description=User+cancelled")!
        XCTAssertThrowsError(try SGFBOAuth.parseCallback(cancelled, expectedState: "state-abc")) {
            if case SGFBOAuthError.userCancelled = $0 {} else { XCTFail("sai lỗi: \($0)") }
        }
    }

    func testRelayExchangeAndAccountsParseAndConnect() throws {
        let relay = URL(string: "https://relay.example.com")!
        let exchange = try SGFBOAuth.makeRelayExchangeRequest(
            relayBaseURL: relay, code: "CODE123", redirectURI: "swiftgram://facebook/callback", relayAPIKey: String(repeating: "r", count: 32))
        XCTAssertEqual(exchange.url?.absoluteString, "https://relay.example.com/facebook/oauth/exchange")
        let body = try XCTUnwrap(exchange.httpBody)
        XCTAssertTrue(String(decoding: body, as: UTF8.self).contains("CODE123"))
        XCTAssertEqual(exchange.value(forHTTPHeaderField: "X-Relay-Key"), String(repeating: "r", count: 32))
        // Relay http bị chặn: code/token không đi qua mạng không mã hoá.
        XCTAssertThrowsError(try SGFBOAuth.makeRelayExchangeRequest(
            relayBaseURL: URL(string: "http://relay.example.com")!, code: "x", redirectURI: "y", relayAPIKey: String(repeating: "r", count: 32)))

        let token = try SGFBOAuth.parseTokenResponse(
            Data(#"{"access_token":"USER_TOKEN","token_type":"bearer","expires_in":5184000}"#.utf8))
        XCTAssertEqual(token.token, "USER_TOKEN")
        XCTAssertNotNil(token.expiresAt)

        let accounts = try SGFBOAuth.parseAccounts(Data(#"""
        {"data":[
          {"id":"page1","name":"Anh Khoi Shop","access_token":"PAGE_TOKEN_1","tasks":["MESSAGING","MANAGE"]},
          {"id":"page2","name":"Page phụ","access_token":"PAGE_TOKEN_2","tasks":["ANALYZE"]},
          {"id":"page3","name":"Thiếu token"}
        ]}
        """#.utf8))
        XCTAssertEqual(accounts.count, 2)
        XCTAssertTrue(accounts[0].canMessage)
        XCTAssertFalse(accounts[1].canMessage)

        let store = MemorySecretStore()
        let page = try SGFBOAuth.connect(option: accounts[0], secretStore: store)
        XCTAssertEqual(page.tokenRef, "facebookPage.page1.token")
        XCTAssertEqual(store.values["facebookPage.page1.token"], "PAGE_TOKEN_1")
        // Model Page không chứa token thật.
        XCTAssertFalse(String(describing: page).contains("PAGE_TOKEN_1"))

        let subscribe = try SGFBOAuth.makeSubscribeRequest(pageID: "page1", pageAccessToken: "PAGE_TOKEN_1")
        XCTAssertEqual(subscribe.url?.absoluteString,
                       "https://graph.facebook.com/v21.0/page1/subscribed_apps")
        XCTAssertEqual(subscribe.value(forHTTPHeaderField: "Authorization"), "Bearer PAGE_TOKEN_1")

        SGFBOAuth.disconnect(page: page, secretStore: store)
        XCTAssertNil(store.values["facebookPage.page1.token"])
    }

    // MARK: APNs

    func testAPNSRegistrationAndPushParse() throws {
        let token = Data([0xde, 0xad, 0xbe, 0xef])
        XCTAssertEqual(SGAPNSRegistration.hexToken(token), "deadbeef")
        let request = try SGAPNSRegistration.makeRegisterRequest(
            relayBaseURL: URL(string: "https://relay.example.com")!,
            deviceToken: token, bundleID: "app.swiftgram.mod",
            environment: .production, pageIDs: ["page1"], appVersion: "1.0", relayAPIKey: String(repeating: "r", count: 32))
        XCTAssertEqual(request.url?.absoluteString, "https://relay.example.com/devices/register")
        let body = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
        XCTAssertTrue(body.contains("deadbeef"))
        XCTAssertTrue(body.contains("page1"))

        let push = SGFBRelayPush.parse(userInfo: [
            "aps": ["alert": "Tin mới"],
            "sg_type": "facebook_message",
            "page_id": "page1",
            "sender_psid": "psid1",
            "message_id": "m_1",
            "kind": "comment",
        ])
        XCTAssertEqual(push, SGFBRelayPush(
            pageID: "page1", senderPSID: "psid1", messageID: "m_1", kind: .comment))
        XCTAssertNil(SGFBRelayPush.parse(userInfo: ["sg_type": "telegram_message"]))
        XCTAssertNil(SGFBRelayPush.parse(userInfo: ["sg_type": "facebook_message", "page_id": "page1"]))
    }

    func testRelayPollAckScopedAndAuthenticated() throws {
        let relay = URL(string: "https://relay.example.com")!
        let key = String(repeating: "r", count: 32)
        let poll = try SGFBRelayClient.makePollRequest(relayBaseURL: relay, pageID: "page1", relayAPIKey: key)
        XCTAssertEqual(poll.url?.absoluteString, "https://relay.example.com/events?page_id=page1")
        XCTAssertEqual(poll.value(forHTTPHeaderField: "X-Relay-Key"), key)
        let queued = try SGFBRelayClient.parsePollResponse(Data(#"""
        {"events":[
          {"key":"event:page1:1:m1","page_id":"page1","sender_psid":"psid1","message_id":"m1","text":"Hi","timestamp_ms":1700000000000,"kind":"message"},
          {"key":"event:page2:1:m2","page_id":"page2","sender_psid":"psid2","message_id":"m2","timestamp_ms":1700000000000}
        ]}
        """#.utf8), pageID: "page1")
        XCTAssertEqual(queued.count, 1)
        let ack = try SGFBRelayClient.makeAckRequest(
            relayBaseURL: relay, pageID: "page1", keys: queued.map(\.key), relayAPIKey: key)
        XCTAssertTrue(String(decoding: try XCTUnwrap(ack.httpBody), as: UTF8.self).contains("page1"))
        XCTAssertThrowsError(try SGFBRelayClient.makeAckRequest(
            relayBaseURL: relay, pageID: "page1", keys: ["event:page2:1:m2"], relayAPIKey: key))
        XCTAssertThrowsError(try SGFBRelayClient.makePollRequest(
            relayBaseURL: relay, pageID: "", relayAPIKey: key))
    }

    func testRelayConfigValidation() {
        XCTAssertEqual(
            SGFanpageRelayConfig.normalizedRelayURL(" https://Relay.Example.com/base/ ")?.absoluteString,
            "https://relay.example.com/base")
        XCTAssertNil(SGFanpageRelayConfig.normalizedRelayURL("http://relay.example.com"))
        XCTAssertNil(SGFanpageRelayConfig.normalizedRelayURL("https://user:pass@relay.example.com"))
        XCTAssertNil(SGFanpageRelayConfig.normalizedRelayURL("https://relay.example.com/?x=1"))
        XCTAssertNil(SGFanpageRelayConfig.normalizedRelayURL("relay.example.com"))
        XCTAssertNil(SGFanpageRelayConfig.normalizedRelayURL(""))
        XCTAssertTrue(SGFanpageRelayConfig.isValidAppID("1234567890"))
        XCTAssertFalse(SGFanpageRelayConfig.isValidAppID("12a34"))
        XCTAssertFalse(SGFanpageRelayConfig.isValidAppID("  "))
        let relay = SGFanpageRelayConfig.normalizedRelayURL("https://relay.example.com")!
        XCTAssertEqual(SGFanpageRelayConfig.redirectURI(relayBaseURL: relay),
                       "https://relay.example.com/facebook/oauth/callback")
    }
}
