import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SGBusinessCore

/// Transport danh bạ/kết bạn/typing/seen Zalo Web theo bằng chứng
/// zca-js 2.4.0 local (dist/apis): getAllFriends, findUser,
/// sendFriendRequest, acceptFriendRequest, rejectFriendRequest,
/// undoFriendRequest, getSentFriendRequest, sendTypingEvent,
/// sendSeenEvent, sendDeliveredEvent. Không endpoint nào ngoài các
/// file đó. Chưa kiểm chứng request thật trên iPhone/nick thật;
/// mọi request qua cổng proxy + cookie jar của nick (fail-closed).
///
/// Giới hạn thật: API không chính thức, gửi lời mời kết bạn hàng
/// loạt có rủi ro hạn chế nick — tầng trên phải giữ consent/trần
/// ngày như mời nhóm, file này không tự gửi hàng loạt.

public struct SGZaloContact: Sendable, Equatable {
    public var userID: String
    public var displayName: String
    public var zaloName: String
    public var avatarURL: String?
    public var phoneNumber: String?
    public var isFriend: Bool

    public init(userID: String, displayName: String, zaloName: String = "",
                avatarURL: String? = nil, phoneNumber: String? = nil,
                isFriend: Bool = false) {
        self.userID = userID; self.displayName = displayName
        self.zaloName = zaloName; self.avatarURL = avatarURL
        self.phoneNumber = phoneNumber; self.isFriend = isFriend
    }
}

public struct SGZaloSentFriendRequest: Sendable, Equatable {
    public var userID: String
    public var displayName: String
    public var zaloName: String
    public var avatarURL: String?
    public var message: String
    /// Thời điểm gửi (fReqInfo.time, mili giây epoch) nếu server trả.
    public var sentAtMs: Int64?

    public init(userID: String, displayName: String, zaloName: String = "",
                avatarURL: String? = nil, message: String = "",
                sentAtMs: Int64? = nil) {
        self.userID = userID; self.displayName = displayName
        self.zaloName = zaloName; self.avatarURL = avatarURL
        self.message = message; self.sentAtMs = sentAtMs
    }
}

/// Tham chiếu tin để gửi seen/delivered: đúng các trường
/// sendSeenEvent.js/sendDeliveredEvent.js đọc từ object tin
/// (cliMsgId, msgId, uidFrom, idTo, msgType, st, at, cmd, ts).
public struct SGZaloMessageReceiptRef: Sendable, Equatable {
    public var cliMsgID: String
    public var msgID: String
    public var uidFrom: String
    public var idTo: String
    public var msgType: String
    public var st: Int?
    public var at: Int?
    public var cmd: Int?
    public var tsMs: Int64?

    public init(cliMsgID: String, msgID: String, uidFrom: String, idTo: String,
                msgType: String, st: Int? = nil, at: Int? = nil,
                cmd: Int? = nil, tsMs: Int64? = nil) {
        self.cliMsgID = cliMsgID; self.msgID = msgID
        self.uidFrom = uidFrom; self.idTo = idTo; self.msgType = msgType
        self.st = st; self.at = at; self.cmd = cmd; self.tsMs = tsMs
    }

    /// Dựng từ tin listener đã chuẩn hoá. Trả nil nếu tin thiếu
    /// cliMsgId/msgType (tin cũ trước bản này) — không bịa giá trị.
    public init?(raw: SGZaloRawMessage, ownUID: String) {
        guard let cliMsgID = raw.cliMessageID, !cliMsgID.isEmpty,
              let msgType = raw.msgType, !msgType.isEmpty else { return nil }
        self.init(
            cliMsgID: cliMsgID, msgID: raw.messageID,
            uidFrom: raw.isFromSelf ? ownUID : raw.senderID,
            idTo: raw.isGroup ? raw.conversationID
                : (raw.isFromSelf ? raw.conversationID : ownUID),
            msgType: msgType, st: raw.receiptST, at: raw.receiptAT,
            cmd: raw.receiptCMD, tsMs: raw.rawTimestampMs)
    }
}

public struct SGZaloSocialTransport: Sendable {
    public typealias Performer = @Sendable (URLRequest) async throws -> SGZaloHTTPResponse

    private let api: SGZaloEncryptedAPI

    public init(
        sessionProvider: @escaping @Sendable () -> SGZaloWebSession,
        secretKeyProvider: @escaping @Sendable () -> String?,
        perform: @escaping Performer,
        crypto: any SGZaloCrypto = SGZaloWebCrypto()
    ) {
        self.api = SGZaloEncryptedAPI(
            sessionProvider: sessionProvider, secretKeyProvider: secretKeyProvider,
            perform: perform, crypto: crypto)
    }

    // MARK: - Danh bạ

    /// getAllFriends.js: GET {profile[0]}/api/social/friend/getfriends
    /// params {incInvalid:1, page, count, avatar_size:120, actiontime:0,
    /// imei}; data là mảng User (models/User.d.ts).
    public func fetchFriends(count: Int = 20_000, page: Int = 1) async throws -> [SGZaloContact] {
        guard count > 0, page > 0 else {
            throw SGZaloTransportError.rejected("bad-page")
        }
        let params: [String: Any] = [
            "incInvalid": 1, "page": page, "count": count,
            "avatar_size": 120, "actiontime": 0, "imei": api.session.imei,
        ]
        let data: Any?
        do {
            data = try await api.encryptedGET(
                key: "profile", path: "/api/social/friend/getfriends", params: params)
        } catch { throw sgZaloMapServerError(error) }
        guard let list = data as? [Any] else {
            throw SGZaloTransportError.ambiguous("getfriends-no-list")
        }
        var seen = Set<String>()
        var result: [SGZaloContact] = []
        for item in list {
            guard let entry = item as? [String: Any],
                  let userID = SGZaloWebTransport.stringValue(entry["userId"]),
                  !userID.isEmpty, seen.insert(userID).inserted else { continue }
            result.append(Self.contact(from: entry, userID: userID))
        }
        return result
    }

    /// findUser.js: GET {friend[0]}/api/friend/profile/get params
    /// {phone, avatar_size:240, language:"vi", imei, reqSrc:40};
    /// số bắt đầu 0 đổi thành 84... (language vi). Mã 216 = không
    /// tìm thấy -> nil (ý định trong callback của findUser.js; bản
    /// zca-js 2.4.0 resolve() ném trước callback nên phía JS thực
    /// tế vẫn ném — bản Swift theo ý định đã ghi trong code đó).
    public func findUserByPhone(_ phone: String) async throws -> SGZaloContact? {
        var normalized = phone.trimmingCharacters(in: .whitespacesAndNewlines)
            .filter { !$0.isWhitespace && $0 != "." && $0 != "-" }
        if normalized.hasPrefix("+") { normalized = String(normalized.dropFirst()) }
        guard !normalized.isEmpty, normalized.allSatisfy({ $0.isNumber }) else {
            throw SGZaloTransportError.rejected("bad-phone")
        }
        if normalized.hasPrefix("0") {
            normalized = "84" + normalized.dropFirst()
        }
        let params: [String: Any] = [
            "phone": normalized, "avatar_size": 240, "language": "vi",
            "imei": api.session.imei, "reqSrc": 40,
        ]
        let data: Any?
        do {
            data = try await api.encryptedGET(
                key: "friend", path: "/api/friend/profile/get", params: params)
        } catch let error as SGZaloServerError where error.code == 216 {
            return nil
        } catch { throw sgZaloMapServerError(error) }
        guard let entry = data as? [String: Any],
              let userID = SGZaloWebTransport.stringValue(entry["uid"])
                ?? SGZaloWebTransport.stringValue(entry["userId"]),
              !userID.isEmpty else {
            throw SGZaloTransportError.ambiguous("finduser-no-uid")
        }
        // UserBasic dùng display_name/zalo_name (models/User.d.ts).
        let displayName = SGZaloWebTransport.stringValue(entry["display_name"])
            ?? SGZaloWebTransport.stringValue(entry["displayName"]) ?? userID
        let zaloName = SGZaloWebTransport.stringValue(entry["zalo_name"])
            ?? SGZaloWebTransport.stringValue(entry["zaloName"]) ?? ""
        return SGZaloContact(
            userID: userID, displayName: displayName, zaloName: zaloName,
            avatarURL: SGZaloWebTransport.stringValue(entry["avatar"]))
    }

    // MARK: - Kết bạn

    /// sendFriendRequest.js: POST {friend[0]}/api/friend/sendreq
    /// params {toid, msg, reqsrc:30, imei, language:"vi",
    /// srcParams: JSON {uidTo}}. Mã lỗi đã ghi trong file đó:
    /// 225 đã là bạn, 215 có thể bị chặn, 222 đối phương đã gửi
    /// lời mời trước (yêu cầu này thành chấp nhận) — giữ nguyên
    /// mã trong lỗi rejected để tầng trên hiển thị đúng.
    public func sendFriendRequest(message: String, toUserID userID: String) async throws {
        let cleanID = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else {
            throw SGZaloTransportError.rejected("empty-user-id")
        }
        let srcParams = String(
            decoding: try JSONSerialization.data(withJSONObject: ["uidTo": cleanID]),
            as: UTF8.self)
        let params: [String: Any] = [
            "toid": cleanID, "msg": message, "reqsrc": 30,
            "imei": api.session.imei, "language": "vi", "srcParams": srcParams,
        ]
        try await postVoid(key: "friend", path: "/api/friend/sendreq", params: params)
    }

    /// acceptFriendRequest.js: POST {friend[0]}/api/friend/accept
    /// params {fid, language:"vi"}.
    public func acceptFriendRequest(fromUserID userID: String) async throws {
        let cleanID = try Self.requireUserID(userID)
        try await postVoid(
            key: "friend", path: "/api/friend/accept",
            params: ["fid": cleanID, "language": "vi"])
    }

    /// rejectFriendRequest.js: POST {friend[0]}/api/friend/reject
    /// params {fid}.
    public func rejectFriendRequest(fromUserID userID: String) async throws {
        let cleanID = try Self.requireUserID(userID)
        try await postVoid(
            key: "friend", path: "/api/friend/reject", params: ["fid": cleanID])
    }

    /// undoFriendRequest.js: POST {friend[0]}/api/friend/undo
    /// params {fid} — thu hồi lời mời mình đã gửi.
    public func undoFriendRequest(toUserID userID: String) async throws {
        let cleanID = try Self.requireUserID(userID)
        try await postVoid(
            key: "friend", path: "/api/friend/undo", params: ["fid": cleanID])
    }

    /// getSentFriendRequest.js: GET {friend[0]}/api/friend/requested/list
    /// params {imei}; data là map userId -> SentFriendRequestInfo.
    /// Ghi chú trong file đó: mã 112 khi chưa có lời mời nào -> [].
    public func fetchSentFriendRequests() async throws -> [SGZaloSentFriendRequest] {
        let data: Any?
        do {
            data = try await api.encryptedGET(
                key: "friend", path: "/api/friend/requested/list",
                params: ["imei": api.session.imei])
        } catch let error as SGZaloServerError where error.code == 112 {
            return []
        } catch { throw sgZaloMapServerError(error) }
        guard let map = data as? [String: Any] else {
            throw SGZaloTransportError.ambiguous("requested-list-no-map")
        }
        return map.keys.sorted().compactMap { key in
            guard let entry = map[key] as? [String: Any] else { return nil }
            let userID = SGZaloWebTransport.stringValue(entry["userId"]) ?? key
            guard !userID.isEmpty else { return nil }
            let info = entry["fReqInfo"] as? [String: Any] ?? [:]
            return SGZaloSentFriendRequest(
                userID: userID,
                displayName: SGZaloWebTransport.stringValue(entry["displayName"]) ?? userID,
                zaloName: SGZaloWebTransport.stringValue(entry["zaloName"]) ?? "",
                avatarURL: SGZaloWebTransport.stringValue(entry["avatar"]),
                message: SGZaloWebTransport.stringValue(info["message"]) ?? "",
                sentAtMs: SGZaloWebTransport.intValue(info["time"]).map(Int64.init))
        }
    }

    // MARK: - Typing / seen / delivered (gửi đi)

    /// sendTypingEvent.js: 1-1 POST {chat[0]}/api/message/typing
    /// params {toid, destType:3 (DestType.User), imei}; nhóm POST
    /// {group[0]}/api/group/typing params {grid, imei}.
    public func sendTyping(conversationID: String, isGroup: Bool) async throws {
        let cleanID = conversationID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else {
            throw SGZaloTransportError.rejected("empty-conversation-id")
        }
        if isGroup {
            try await postVoid(
                key: "group", path: "/api/group/typing",
                params: ["grid": cleanID, "imei": api.session.imei])
        } else {
            try await postVoid(
                key: "chat", path: "/api/message/typing",
                params: ["toid": cleanID, "destType": 3, "imei": api.session.imei])
        }
    }

    /// sendSeenEvent.js: POST {chat[0]}/api/message/seenv2?nretry=0
    /// hoặc {group[0]}/api/group/seenv2?nretry=0, params
    /// {msgInfos: JSON {data:[...], senderId|grid}} (+ imei nếu nhóm).
    /// Tối đa 50 tin/lượt (MAX_MESSAGES_PER_SEND), cùng một hội thoại.
    public func sendSeen(messages: [SGZaloMessageReceiptRef], isGroup: Bool,
                         ownUID: String) async throws {
        let msgInfos = try Self.msgInfos(messages: messages, isGroup: isGroup, ownUID: ownUID)
        var params: [String: Any] = ["msgInfos": msgInfos]
        if isGroup { params["imei"] = api.session.imei }
        try await postVoid(
            key: isGroup ? "group" : "chat",
            path: isGroup ? "/api/group/seenv2" : "/api/message/seenv2",
            params: params, extraQuery: ["nretry": "0"])
    }

    /// sendDeliveredEvent.js: POST {chat[0]}/api/message/deliveredv2
    /// hoặc {group[0]}/api/group/deliveredv2, params {msgInfos: JSON
    /// {seen:0|1, data:[...], grid?}} (+ imei nếu nhóm).
    public func sendDelivered(isSeen: Bool, messages: [SGZaloMessageReceiptRef],
                              isGroup: Bool, ownUID: String) async throws {
        guard (1...50).contains(messages.count) else {
            throw SGZaloTransportError.rejected("receipt-count")
        }
        if isGroup {
            let idTo = messages[0].idTo
            guard messages.allSatisfy({ $0.idTo == idTo }) else {
                throw SGZaloTransportError.rejected("receipt-mixed-threads")
            }
        }
        var infos: [String: Any] = [
            "seen": isSeen ? 1 : 0,
            "data": messages.map { Self.receiptEntry($0, ownUID: ownUID) },
        ]
        if isGroup { infos["grid"] = messages[0].idTo }
        let msgInfos = String(
            decoding: try JSONSerialization.data(withJSONObject: infos), as: UTF8.self)
        var params: [String: Any] = ["msgInfos": msgInfos]
        if isGroup { params["imei"] = api.session.imei }
        try await postVoid(
            key: isGroup ? "group" : "chat",
            path: isGroup ? "/api/group/deliveredv2" : "/api/message/deliveredv2",
            params: params)
    }

    // MARK: - Nền

    private func postVoid(key: String, path: String, params: [String: Any],
                          extraQuery: [String: String] = [:]) async throws {
        do {
            _ = try await api.encryptedPOST(
                key: key, path: path, params: params, extraQuery: extraQuery)
        } catch { throw sgZaloMapServerError(error) }
    }

    private static func requireUserID(_ userID: String) throws -> String {
        let cleanID = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else {
            throw SGZaloTransportError.rejected("empty-user-id")
        }
        return cleanID
    }

    private static func contact(from entry: [String: Any], userID: String) -> SGZaloContact {
        SGZaloContact(
            userID: userID,
            displayName: SGZaloWebTransport.stringValue(entry["displayName"]) ?? userID,
            zaloName: SGZaloWebTransport.stringValue(entry["zaloName"]) ?? "",
            avatarURL: SGZaloWebTransport.stringValue(entry["avatar"]),
            phoneNumber: SGZaloWebTransport.stringValue(entry["phoneNumber"]),
            isFriend: (SGZaloWebTransport.intValue(entry["isFr"]) ?? 0) != 0)
    }

    /// Một mục data trong msgInfos. zca-js viết
    /// `st: msg.st || 0 === msg.st ? 0 : -1` — theo thứ tự toán tử
    /// JS, trường có mặt (kể cả 0) cho 0, vắng mặt cho -1; ts tương
    /// tự với parseInt. Giữ đúng hành vi đó, không tự "sửa".
    static func receiptEntry(_ ref: SGZaloMessageReceiptRef, ownUID: String) -> [String: Any] {
        [
            "cmi": ref.cliMsgID,
            "gmi": ref.msgID,
            "si": ref.uidFrom,
            "di": ref.idTo == ownUID ? "0" : ref.idTo,
            "mt": ref.msgType,
            "st": ref.st == nil ? -1 : 0,
            "at": ref.at == nil ? -1 : 0,
            "cmd": ref.cmd == nil ? -1 : 0,
            "ts": ref.tsMs == nil ? -1 : 0,
        ]
    }

    private static func msgInfos(
        messages: [SGZaloMessageReceiptRef], isGroup: Bool, ownUID: String
    ) throws -> String {
        guard (1...50).contains(messages.count) else {
            throw SGZaloTransportError.rejected("receipt-count")
        }
        let threadID = isGroup ? messages[0].idTo : messages[0].uidFrom
        guard messages.allSatisfy({
            (isGroup ? $0.idTo : $0.uidFrom) == threadID
        }) else {
            throw SGZaloTransportError.rejected("receipt-mixed-threads")
        }
        let infos: [String: Any] = [
            "data": messages.map { receiptEntry($0, ownUID: ownUID) },
            isGroup ? "grid" : "senderId": threadID,
        ]
        return String(
            decoding: try JSONSerialization.data(withJSONObject: infos), as: UTF8.self)
    }
}

// MARK: - Sự kiện đến (parse payload listener đã giải mã)

/// Delivered/seen đến: cmd 502 {delivereds, seens}, cmd 522
/// {delivereds, groupSeens} (listen.js + models/SeenMessage.js,
/// DeliveredMessage.js). Chỉ lấy trường có bằng chứng trong model:
/// idTo/groupId/deliveredUids/seenUids; phần còn lại giữ nguyên
/// payload thô ở SGZaloListenerEvent.deliveredSeen.
public struct SGZaloReceiptEvent: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case delivered, seen }
    public var kind: Kind
    public var isGroup: Bool
    public var threadID: String
    public var actorUIDs: [String]

    public init(kind: Kind, isGroup: Bool, threadID: String, actorUIDs: [String]) {
        self.kind = kind; self.isGroup = isGroup
        self.threadID = threadID; self.actorUIDs = actorUIDs
    }

    public static func parse(payload: Data, isGroup: Bool) -> [SGZaloReceiptEvent] {
        guard let object = SGZaloWebTransport.jsonObject(payload) else { return [] }
        var events: [SGZaloReceiptEvent] = []
        for entry in object["delivereds"] as? [[String: Any]] ?? [] {
            let uids = (entry["deliveredUids"] as? [Any] ?? [])
                .compactMap { SGZaloWebTransport.stringValue($0) }
            let threadID = isGroup
                ? SGZaloWebTransport.stringValue(entry["groupId"]) ?? ""
                : (uids.first ?? "")
            events.append(SGZaloReceiptEvent(
                kind: .delivered, isGroup: isGroup, threadID: threadID, actorUIDs: uids))
        }
        let seenKey = isGroup ? "groupSeens" : "seens"
        for entry in object[seenKey] as? [[String: Any]] ?? [] {
            let uids = (entry["seenUids"] as? [Any] ?? [])
                .compactMap { SGZaloWebTransport.stringValue($0) }
            let threadID = isGroup
                ? SGZaloWebTransport.stringValue(entry["groupId"]) ?? ""
                : SGZaloWebTransport.stringValue(entry["idTo"]) ?? ""
            events.append(SGZaloReceiptEvent(
                kind: .seen, isGroup: isGroup, threadID: threadID, actorUIDs: uids))
        }
        return events
    }
}

/// Sự kiện kết bạn đến qua control cmd 601 act_type "fr"
/// (listen.js): bỏ act "req" (server gửi cả req lẫn req_v2, chỉ
/// lấy req_v2), data có thể là chuỗi JSON hoặc object
/// {toUid, fromUid, src, message} (models/FriendEvent.d.ts).
public struct SGZaloFriendEvent: Sendable, Equatable {
    public var act: String
    public var fromUID: String?
    public var toUID: String?
    public var message: String?

    public init(act: String, fromUID: String? = nil, toUID: String? = nil,
                message: String? = nil) {
        self.act = act; self.fromUID = fromUID
        self.toUID = toUID; self.message = message
    }

    public static func parse(controlPayload: Data) -> [SGZaloFriendEvent] {
        guard let object = SGZaloWebTransport.jsonObject(controlPayload),
              let controls = object["controls"] as? [[String: Any]] else { return [] }
        var events: [SGZaloFriendEvent] = []
        for control in controls {
            guard let content = control["content"] as? [String: Any],
                  (content["act_type"] as? String) == "fr",
                  let act = content["act"] as? String, act != "req" else { continue }
            var data: [String: Any] = [:]
            if let dict = content["data"] as? [String: Any] {
                data = dict
            } else if let string = content["data"] as? String,
                      let parsed = SGZaloWebTransport.jsonObject(Data(string.utf8)) {
                data = parsed
            }
            events.append(SGZaloFriendEvent(
                act: act,
                fromUID: SGZaloWebTransport.stringValue(data["fromUid"]),
                toUID: SGZaloWebTransport.stringValue(data["toUid"]),
                message: SGZaloWebTransport.stringValue(data["message"])))
        }
        return events
    }
}

public extension SGZaloWebTransport {
    /// Transport danh bạ/kết bạn/typing/seen của chính nick này:
    /// dùng chung phiên, secretKey, cookie jar và cổng proxy
    /// fail-closed với gửi tin.
    func socialTransport() -> SGZaloSocialTransport {
        SGZaloSocialTransport(
            sessionProvider: { [weak self] in
                self?.session ?? SGZaloWebSession(
                    account: SGAccountKey(platform: .zalo, localAccountID: ""),
                    imei: "", userAgent: "", cookieRef: "")
            },
            secretKeyProvider: { [weak self] in self?.groupSecretKey },
            perform: { [weak self] request in
                guard let self else { throw SGZaloTransportError.notConnected }
                return try await self.groupPerform(request)
            },
            crypto: groupCrypto)
    }
}
