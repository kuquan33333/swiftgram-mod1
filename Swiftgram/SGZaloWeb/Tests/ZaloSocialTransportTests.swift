import XCTest
import SGBusinessCore
@testable import SGZaloWeb
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Mock theo hình dạng zca-js 2.4.0: response ngoài
/// {error_code:0, data:<AES>} giải mã ra {error_code:0, data:...}.
/// Params gửi đi cũng giải mã ngược để assert đúng giao thức.
final class ZaloSocialTransportTests: XCTestCase {
    private let secretKey = Data(repeating: 7, count: 32).base64EncodedString()

    private final class Recorder: @unchecked Sendable {
        private(set) var requests: [URLRequest] = []
        private let lock = NSLock()
        func record(_ request: URLRequest) {
            lock.lock(); requests.append(request); lock.unlock()
        }
        var urls: [String] { requests.compactMap { $0.url?.absoluteString } }
    }

    private func makeSession() -> SGZaloWebSession {
        SGZaloWebSession(
            account: SGAccountKey(platform: .zalo, localAccountID: "shop1"),
            imei: "imei-1", userAgent: "UA", apiType: 30, apiVersion: 695,
            cookieRef: "cookies", secretKeyRef: "secret",
            serviceMap: [
                "profile": ["https://profile.example"],
                "friend": ["https://friend.example"],
                "chat": ["https://chat.example"],
                "group": ["https://group.example"],
            ])
    }

    private static func encryptedResponse(_ data: Any, secretKey: String) throws -> SGZaloHTTPResponse {
        let crypto = SGZaloWebCrypto()
        let inner = try JSONSerialization.data(
            withJSONObject: ["error_code": 0, "data": data])
        let encrypted = try crypto.encryptParams(inner, secretKeyBase64: secretKey)
        let outer = try JSONSerialization.data(
            withJSONObject: ["error_code": 0, "data": encrypted])
        return SGZaloHTTPResponse(data: outer, statusCode: 200)
    }

    private static func errorResponse(_ code: Int, _ message: String) throws -> SGZaloHTTPResponse {
        let outer = try JSONSerialization.data(withJSONObject: [
            "error_code": code, "error_message": message,
        ])
        return SGZaloHTTPResponse(data: outer, statusCode: 200)
    }

    /// Giải mã params mã hoá từ query (GET) hoặc body form (POST).
    private func decryptedParams(_ request: URLRequest) throws -> [String: Any] {
        let raw: String
        if let body = request.httpBody, !body.isEmpty {
            raw = String(decoding: body, as: UTF8.self)
        } else {
            raw = request.url?.query ?? ""
        }
        let pair = raw.split(separator: "&").first { $0.hasPrefix("params=") }
        let encoded = String(pair?.dropFirst("params=".count) ?? "")
        let encrypted = encoded.removingPercentEncoding ?? encoded
        let decrypted = try SGZaloWebCrypto().decryptResponse(
            encrypted, secretKeyBase64: secretKey)
        return try XCTUnwrap(SGZaloWebTransport.jsonObject(decrypted))
    }

    private func makeTransport(
        recorder: Recorder,
        handler: @escaping @Sendable (URLRequest) throws -> SGZaloHTTPResponse
    ) -> SGZaloSocialTransport {
        let session = makeSession()
        let key = secretKey
        return SGZaloSocialTransport(
            sessionProvider: { session },
            secretKeyProvider: { key },
            perform: { request in
                recorder.record(request)
                return try handler(request)
            })
    }

    func testFetchFriendsParsesUserArrayAndDedupes() async throws {
        let recorder = Recorder()
        let transport = makeTransport(recorder: recorder) { [secretKey] _ in
            try Self.encryptedResponse([
                ["userId": "u1", "displayName": "An", "zaloName": "An Z",
                 "avatar": "https://a/1.jpg", "phoneNumber": "0901", "isFr": 1],
                ["userId": "u1", "displayName": "An trùng", "isFr": 1],
                ["userId": "", "displayName": "Rỗng"],
                ["userId": "u2", "displayName": "Bình", "isFr": 0],
            ], secretKey: secretKey)
        }
        let friends = try await transport.fetchFriends()
        XCTAssertEqual(friends.map(\.userID), ["u1", "u2"])
        XCTAssertEqual(friends.first?.displayName, "An")
        XCTAssertEqual(friends.first?.isFriend, true)
        XCTAssertEqual(friends.last?.isFriend, false)
        XCTAssertTrue(recorder.urls.first?.contains(
            "profile.example/api/social/friend/getfriends") ?? false)
        let params = try decryptedParams(XCTUnwrap(recorder.requests.first))
        XCTAssertEqual(params["incInvalid"] as? Int, 1)
        XCTAssertEqual(params["count"] as? Int, 20_000)
        XCTAssertEqual(params["avatar_size"] as? Int, 120)
        XCTAssertEqual(params["imei"] as? String, "imei-1")
    }

    func testFindUserByPhoneNormalizesAndParsesUserBasic() async throws {
        let recorder = Recorder()
        let transport = makeTransport(recorder: recorder) { [secretKey] _ in
            try Self.encryptedResponse([
                "uid": "u9", "display_name": "Chín", "zalo_name": "Chín Z",
                "avatar": "https://a/9.jpg",
            ], secretKey: secretKey)
        }
        let found = try await transport.findUserByPhone("0901 234 567")
        XCTAssertEqual(found?.userID, "u9")
        XCTAssertEqual(found?.displayName, "Chín")
        let params = try decryptedParams(XCTUnwrap(recorder.requests.first))
        XCTAssertEqual(params["phone"] as? String, "84901234567")
        XCTAssertEqual(params["reqSrc"] as? Int, 40)
        XCTAssertTrue(recorder.urls.first?.contains(
            "friend.example/api/friend/profile/get") ?? false)
    }

    func testFindUserNotFound216ReturnsNil() async throws {
        let recorder = Recorder()
        let transport = makeTransport(recorder: recorder) { _ in
            try Self.errorResponse(216, "not found")
        }
        let found = try await transport.findUserByPhone("0901234567")
        XCTAssertNil(found)
    }

    func testFriendRequestActionsUseProvenEndpoints() async throws {
        let recorder = Recorder()
        let transport = makeTransport(recorder: recorder) { [secretKey] _ in
            try Self.encryptedResponse([String: Any](), secretKey: secretKey)
        }
        try await transport.sendFriendRequest(message: "Chào bạn", toUserID: "u1")
        try await transport.acceptFriendRequest(fromUserID: "u2")
        try await transport.rejectFriendRequest(fromUserID: "u3")
        try await transport.undoFriendRequest(toUserID: "u4")
        XCTAssertTrue(recorder.urls[0].contains("friend.example/api/friend/sendreq"))
        XCTAssertTrue(recorder.urls[1].contains("friend.example/api/friend/accept"))
        XCTAssertTrue(recorder.urls[2].contains("friend.example/api/friend/reject"))
        XCTAssertTrue(recorder.urls[3].contains("friend.example/api/friend/undo"))
        let sendParams = try decryptedParams(recorder.requests[0])
        XCTAssertEqual(sendParams["toid"] as? String, "u1")
        XCTAssertEqual(sendParams["msg"] as? String, "Chào bạn")
        XCTAssertEqual(sendParams["reqsrc"] as? Int, 30)
        let srcParams = try XCTUnwrap(sendParams["srcParams"] as? String)
        XCTAssertTrue(srcParams.contains("\"uidTo\":\"u1\""))
        let acceptParams = try decryptedParams(recorder.requests[1])
        XCTAssertEqual(acceptParams["fid"] as? String, "u2")
        XCTAssertEqual(acceptParams["language"] as? String, "vi")
        XCTAssertTrue(recorder.requests.allSatisfy { $0.httpMethod == "POST" })
    }

    func testSendFriendRequestAlreadyFriend225KeepsCode() async {
        let recorder = Recorder()
        let transport = makeTransport(recorder: recorder) { _ in
            try Self.errorResponse(225, "already friends")
        }
        do {
            try await transport.sendFriendRequest(message: "", toUserID: "u1")
            XCTFail("225 phải bị từ chối kèm mã")
        } catch let error as SGZaloTransportError {
            XCTAssertEqual(error, .rejected("zalo-225:already friends"))
        } catch {
            XCTFail("sai loại lỗi: \(error)")
        }
    }

    func testFetchSentFriendRequestsParsesMapAnd112IsEmpty() async throws {
        let recorder = Recorder()
        let transport = makeTransport(recorder: recorder) { [secretKey] _ in
            try Self.encryptedResponse([
                "u2": ["userId": "u2", "displayName": "Bình", "zaloName": "B",
                       "fReqInfo": ["message": "hi", "src": 30, "time": 1_700_000_000_000]],
                "u1": ["userId": "u1", "displayName": "An",
                       "fReqInfo": ["message": "", "src": 30, "time": 1_700_000_100_000]],
            ], secretKey: secretKey)
        }
        let sent = try await transport.fetchSentFriendRequests()
        XCTAssertEqual(sent.map(\.userID), ["u1", "u2"])
        XCTAssertEqual(sent.last?.message, "hi")
        XCTAssertEqual(sent.last?.sentAtMs, 1_700_000_000_000)
        XCTAssertTrue(recorder.urls.first?.contains("/api/friend/requested/list") ?? false)

        let emptyRecorder = Recorder()
        let emptyTransport = makeTransport(recorder: emptyRecorder) { _ in
            try Self.errorResponse(112, "no requests")
        }
        let empty = try await emptyTransport.fetchSentFriendRequests()
        XCTAssertTrue(empty.isEmpty)
    }

    func testSendTypingUserAndGroup() async throws {
        let recorder = Recorder()
        let transport = makeTransport(recorder: recorder) { [secretKey] _ in
            try Self.encryptedResponse([String: Any](), secretKey: secretKey)
        }
        try await transport.sendTyping(conversationID: "u1", isGroup: false)
        try await transport.sendTyping(conversationID: "g1", isGroup: true)
        XCTAssertTrue(recorder.urls[0].contains("chat.example/api/message/typing"))
        XCTAssertTrue(recorder.urls[1].contains("group.example/api/group/typing"))
        let userParams = try decryptedParams(recorder.requests[0])
        XCTAssertEqual(userParams["toid"] as? String, "u1")
        XCTAssertEqual(userParams["destType"] as? Int, 3)
        let groupParams = try decryptedParams(recorder.requests[1])
        XCTAssertEqual(groupParams["grid"] as? String, "g1")
        XCTAssertNil(groupParams["destType"])
    }

    func testSendSeenBuildsMsgInfosLikeZcaJs() async throws {
        let recorder = Recorder()
        let transport = makeTransport(recorder: recorder) { [secretKey] _ in
            try Self.encryptedResponse([String: Any](), secretKey: secretKey)
        }
        let ref = SGZaloMessageReceiptRef(
            cliMsgID: "c1", msgID: "m1", uidFrom: "u1", idTo: "me",
            msgType: "webchat", st: 2, tsMs: 1_700_000_000_000)
        try await transport.sendSeen(messages: [ref], isGroup: false, ownUID: "me")
        XCTAssertTrue(recorder.urls.first?.contains("chat.example/api/message/seenv2") ?? false)
        XCTAssertTrue(recorder.urls.first?.contains("nretry=0") ?? false)
        let params = try decryptedParams(XCTUnwrap(recorder.requests.first))
        let msgInfos = try XCTUnwrap(params["msgInfos"] as? String)
        let infos = try XCTUnwrap(SGZaloWebTransport.jsonObject(Data(msgInfos.utf8)))
        XCTAssertEqual(infos["senderId"] as? String, "u1")
        let entry = try XCTUnwrap((infos["data"] as? [[String: Any]])?.first)
        XCTAssertEqual(entry["cmi"] as? String, "c1")
        XCTAssertEqual(entry["gmi"] as? String, "m1")
        XCTAssertEqual(entry["si"] as? String, "u1")
        XCTAssertEqual(entry["di"] as? String, "0")
        XCTAssertEqual(entry["mt"] as? String, "webchat")
        // Hành vi zca-js: trường có mặt -> 0, vắng mặt -> -1.
        XCTAssertEqual(entry["st"] as? Int, 0)
        XCTAssertEqual(entry["at"] as? Int, -1)
        XCTAssertEqual(entry["ts"] as? Int, 0)
    }

    func testSendDeliveredGroupAndValidation() async throws {
        let recorder = Recorder()
        let transport = makeTransport(recorder: recorder) { [secretKey] _ in
            try Self.encryptedResponse([String: Any](), secretKey: secretKey)
        }
        let ref = SGZaloMessageReceiptRef(
            cliMsgID: "c1", msgID: "m1", uidFrom: "u1", idTo: "g1", msgType: "webchat")
        try await transport.sendDelivered(
            isSeen: true, messages: [ref], isGroup: true, ownUID: "me")
        XCTAssertTrue(recorder.urls.first?.contains("group.example/api/group/deliveredv2") ?? false)
        let params = try decryptedParams(XCTUnwrap(recorder.requests.first))
        XCTAssertEqual(params["imei"] as? String, "imei-1")
        let infos = try XCTUnwrap(SGZaloWebTransport.jsonObject(
            Data(XCTUnwrap(params["msgInfos"] as? String).utf8)))
        XCTAssertEqual(infos["seen"] as? Int, 1)
        XCTAssertEqual(infos["grid"] as? String, "g1")

        // Rỗng/vượt 50/trộn hội thoại: rejected, không chạm mạng thêm.
        let before = recorder.requests.count
        for bad in [[], Array(repeating: ref, count: 51)] {
            do {
                try await transport.sendSeen(messages: bad, isGroup: true, ownUID: "me")
                XCTFail("số tin không hợp lệ phải bị loại")
            } catch let error as SGZaloTransportError {
                XCTAssertEqual(error, .rejected("receipt-count"))
            }
        }
        let other = SGZaloMessageReceiptRef(
            cliMsgID: "c2", msgID: "m2", uidFrom: "u2", idTo: "g2", msgType: "webchat")
        do {
            try await transport.sendSeen(messages: [ref, other], isGroup: true, ownUID: "me")
            XCTFail("trộn nhóm phải bị loại")
        } catch let error as SGZaloTransportError {
            XCTAssertEqual(error, .rejected("receipt-mixed-threads"))
        }
        XCTAssertEqual(recorder.requests.count, before)
    }

    func testReceiptRefFromRawMessage() {
        let raw = SGZaloRawMessage(
            messageID: "m1", conversationID: "u1", senderID: "u1",
            senderName: "An", text: "hi", timestamp: Date(),
            cliMessageID: "c1", msgType: "webchat", receiptST: 1,
            rawTimestampMs: 1_700_000_000_000)
        let ref = SGZaloMessageReceiptRef(raw: raw, ownUID: "me")
        XCTAssertEqual(ref?.uidFrom, "u1")
        XCTAssertEqual(ref?.idTo, "me")
        let legacy = SGZaloRawMessage(
            messageID: "m1", conversationID: "u1", senderID: "u1",
            senderName: "An", text: "hi", timestamp: Date())
        XCTAssertNil(SGZaloMessageReceiptRef(raw: legacy, ownUID: "me"))
    }

    func testReceiptEventParseUserAndGroup() throws {
        let userPayload = try JSONSerialization.data(withJSONObject: [
            "delivereds": [["deliveredUids": ["u1"]]],
            "seens": [["idTo": "u1", "seenUids": ["u1"]]],
        ])
        let userEvents = SGZaloReceiptEvent.parse(payload: userPayload, isGroup: false)
        XCTAssertEqual(userEvents.map(\.kind), [.delivered, .seen])
        XCTAssertEqual(userEvents.map(\.threadID), ["u1", "u1"])

        let groupPayload = try JSONSerialization.data(withJSONObject: [
            "delivereds": [["groupId": "g1", "deliveredUids": ["u1", "u2"]]],
            "groupSeens": [["groupId": "g1", "seenUids": ["u2"]]],
        ])
        let groupEvents = SGZaloReceiptEvent.parse(payload: groupPayload, isGroup: true)
        XCTAssertEqual(groupEvents.map(\.threadID), ["g1", "g1"])
        XCTAssertEqual(groupEvents.first?.actorUIDs, ["u1", "u2"])
        XCTAssertEqual(groupEvents.last?.actorUIDs, ["u2"])
    }

    func testFriendEventParseSkipsReqDuplicate() throws {
        let payload = try JSONSerialization.data(withJSONObject: [
            "controls": [
                ["content": ["act_type": "fr", "act": "req",
                             "data": ["fromUid": "u1", "toUid": "me"]]],
                ["content": ["act_type": "fr", "act": "req_v2",
                             "data": "{\"fromUid\":\"u1\",\"toUid\":\"me\",\"message\":\"hi\"}"]],
                ["content": ["act_type": "group", "act": "join", "data": [:]]],
            ],
        ])
        let events = SGZaloFriendEvent.parse(controlPayload: payload)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.act, "req_v2")
        XCTAssertEqual(events.first?.fromUID, "u1")
        XCTAssertEqual(events.first?.message, "hi")
    }

    func testNotConnectedWithoutSecretKey() async {
        let session = makeSession()
        let transport = SGZaloSocialTransport(
            sessionProvider: { session },
            secretKeyProvider: { nil },
            perform: { _ in throw SGZaloTransportError.rejected("must-not-call") })
        do {
            _ = try await transport.fetchFriends()
            XCTFail("thiếu secretKey phải fail-closed")
        } catch let error as SGZaloTransportError {
            XCTAssertEqual(error, .notConnected)
        } catch {
            XCTFail("sai loại lỗi: \(error)")
        }
    }
}
