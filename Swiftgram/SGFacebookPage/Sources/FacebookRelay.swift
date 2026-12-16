import Foundation
import SGBusinessCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - SHA-256 + HMAC thuần Swift
//
// Không dùng CryptoKit/CommonCrypto: CryptoKit không có trên Linux (test),
// CommonCrypto không có trên Linux và cần bridging. Bản thuần này nhỏ,
// đủ nhanh cho việc xác thực webhook (payload vài KB), và cho kết quả
// giống hệt ở mọi nền tảng. Đã kiểm chứng bằng vector chuẩn FIPS 180-4
// và RFC 4231 trong test.

public enum SGSHA256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    public static func hash(_ data: Data) -> Data {
        var h: [UInt32] = [
            0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
            0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
        ]
        var message = [UInt8](data)
        let bitLength = UInt64(message.count) * 8
        message.append(0x80)
        while message.count % 64 != 56 { message.append(0) }
        for i in (0..<8).reversed() {
            message.append(UInt8((bitLength >> UInt64(i * 8)) & 0xff))
        }

        func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }

        for chunkStart in stride(from: 0, to: message.count, by: 64) {
            var w = [UInt32](repeating: 0, count: 64)
            for i in 0..<16 {
                let j = chunkStart + i * 4
                w[i] = UInt32(message[j]) << 24 | UInt32(message[j + 1]) << 16
                    | UInt32(message[j + 2]) << 8 | UInt32(message[j + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var (a, b, c, d, e, f, g, hh) = (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7])
            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ (~e & g)
                let temp1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = s0 &+ maj
                hh = g; g = f; f = e; e = d &+ temp1
                d = c; c = b; b = a; a = temp1 &+ temp2
            }
            h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= d
            h[4] &+= e; h[5] &+= f; h[6] &+= g; h[7] &+= hh
        }
        var out = Data()
        for value in h {
            out.append(UInt8((value >> 24) & 0xff))
            out.append(UInt8((value >> 16) & 0xff))
            out.append(UInt8((value >> 8) & 0xff))
            out.append(UInt8(value & 0xff))
        }
        return out
    }

    public static func hmac(key: Data, message: Data) -> Data {
        var keyBytes = [UInt8](key)
        if keyBytes.count > 64 { keyBytes = [UInt8](hash(Data(keyBytes))) }
        if keyBytes.count < 64 {
            keyBytes += [UInt8](repeating: 0, count: 64 - keyBytes.count)
        }
        let inner = Data(keyBytes.map { $0 ^ 0x36 }) + message
        let outer = Data(keyBytes.map { $0 ^ 0x5c }) + hash(inner)
        return hash(outer)
    }

    public static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    /// So sánh hằng-thời-gian, tránh lộ độ dài khớp qua timing.
    public static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let ab = [UInt8](a.utf8), bb = [UInt8](b.utf8)
        guard ab.count == bb.count else { return false }
        var diff: UInt8 = 0
        for i in ab.indices { diff |= ab[i] ^ bb[i] }
        return diff == 0
    }
}

// MARK: - Xác thực chữ ký webhook Meta

public enum SGFBWebhookSignature {
    /// Meta ký body thô bằng app secret, header `X-Hub-Signature-256: sha256=<hex>`.
    /// Phải xác thực trên body THÔ chưa parse/sửa. Sai chữ ký = bỏ, không xử lý.
    public static func verify(body: Data, headerValue: String?, appSecret: String) -> Bool {
        guard let headerValue, !appSecret.isEmpty else { return false }
        let trimmed = headerValue.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("sha256=") else { return false }
        let provided = String(trimmed.dropFirst("sha256=".count)).lowercased()
        guard provided.count == 64, provided.allSatisfy({ $0.isHexDigit }) else { return false }
        let expected = SGSHA256.hex(SGSHA256.hmac(key: Data(appSecret.utf8), message: body))
        return SGSHA256.constantTimeEqual(provided, expected)
    }

    /// Handshake đăng ký webhook: Meta gọi GET với hub.mode/hub.verify_token/
    /// hub.challenge. Đúng token thì trả challenge nguyên văn, sai thì nil (403).
    public static func verifyChallenge(
        mode: String?, verifyToken: String?, challenge: String?, expectedToken: String
    ) -> String? {
        guard mode == "subscribe", let verifyToken, let challenge, !challenge.isEmpty,
              !expectedToken.isEmpty,
              SGSHA256.constantTimeEqual(verifyToken, expectedToken) else { return nil }
        return challenge
    }
}

// MARK: - Parse payload Messenger thật

public enum SGFBWebhookParseError: Error, Equatable, Sendable {
    case notJSON
    case wrongObject(String)
}

/// Bóc payload webhook Messenger Platform thật thành `SGFBWebhookEvent`.
/// Xử lý: message (kể cả echo của Page, attachment không chữ), postback,
/// comment qua changes/feed. Bỏ qua delivery/read/reaction/verb khác —
/// chúng không mở cửa sổ 24h và không cần trả lời.
public enum SGFBWebhookParser {
    public static func parse(_ body: Data) throws -> [SGFBWebhookEvent] {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw SGFBWebhookParseError.notJSON
        }
        let object = json["object"] as? String ?? ""
        guard object == "page" else { throw SGFBWebhookParseError.wrongObject(object) }
        var events: [SGFBWebhookEvent] = []
        for entry in json["entry"] as? [[String: Any]] ?? [] {
            let pageID = stringID(entry["id"]) ?? ""
            guard !pageID.isEmpty else { continue }
            for messaging in entry["messaging"] as? [[String: Any]] ?? [] {
                if let event = parseMessaging(messaging, pageID: pageID) {
                    events.append(event)
                }
            }
            for change in entry["changes"] as? [[String: Any]] ?? [] {
                if let event = parseChange(change, pageID: pageID) {
                    events.append(event)
                }
            }
        }
        return events
    }

    private static func stringID(_ value: Any?) -> String? {
        if let s = value as? String, !s.isEmpty { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    /// Thiếu/không hợp lệ -> nil. Không suy diễn "vừa nhắn" bằng Date():
    /// timestamp thiếu không được mở cửa sổ 24h ở tầng client.
    private static func dateFromMillis(_ value: Any?) -> Date? {
        guard let n = value as? NSNumber else { return nil }
        // Meta dùng mili-giây; một số trường feed dùng giây.
        let raw = n.doubleValue
        // < 1e9 là giây trước 2001 hoặc mili-giây bị cắt cụt/bool:
        // không suy diễn thành mốc cửa sổ hợp lệ.
        guard raw >= 1_000_000_000 else { return nil }
        return Date(timeIntervalSince1970: raw > 10_000_000_000 ? raw / 1000 : raw)
    }

    private static func parseMessaging(_ messaging: [String: Any], pageID: String) -> SGFBWebhookEvent? {
        guard let senderID = stringID((messaging["sender"] as? [String: Any])?["id"]) else { return nil }
        let timestamp = dateFromMillis(messaging["timestamp"])
        let isFromPage = senderID == pageID

        if let message = messaging["message"] as? [String: Any] {
            guard let mid = stringID(message["mid"]) else { return nil }
            let isEcho = (message["is_echo"] as? Bool) ?? false
            var text = message["text"] as? String ?? ""
            let attachments = Self.parseAttachments(
                message["attachments"] as? [[String: Any]] ?? [],
                messageID: mid)
            if text.isEmpty, !attachments.isEmpty {
                text = "[\(attachments[0].kind.rawValue)]"
            }
            return SGFBWebhookEvent(
                pageID: pageID,
                // Echo: sender là Page, khách nằm ở recipient.
                senderPSID: isEcho
                    ? (stringID((messaging["recipient"] as? [String: Any])?["id"]) ?? senderID)
                    : senderID,
                messageID: mid,
                text: text,
                timestamp: timestamp,
                kind: .message,
                isFromPage: isFromPage || isEcho,
                attachments: attachments
            )
        }
        if let postback = messaging["postback"] as? [String: Any] {
            let payload = postback["payload"] as? String ?? ""
            let title = postback["title"] as? String ?? ""
            // Postback không luôn có mid: dựng id ổn định để dedupe.
            let mid = stringID(postback["mid"])
                ?? "postback-\(senderID)-\(timestamp.map { Int($0.timeIntervalSince1970 * 1000) } ?? 0)-\(payload)"
            return SGFBWebhookEvent(
                pageID: pageID,
                senderPSID: senderID,
                messageID: mid,
                text: title.isEmpty ? payload : title,
                timestamp: timestamp,
                kind: .postback,
                isFromPage: isFromPage
            )
        }
        // delivery/read/reaction/optin...: không phải tin cần xử lý.
        return nil
    }

    /// Đính kèm Messenger: `type` + `payload.url` (ảnh/video/ghi
    /// âm/file), fallback mang title + url liên kết. URL qua cổng
    /// https an toàn của Core ngay lúc tạo model; loại lạ giữ nhãn
    /// Đính kèm thay vì bỏ tin.
    static func parseAttachments(
        _ raw: [[String: Any]], messageID: String
    ) -> [SGIncomingMediaAttachment] {
        raw.prefix(SGIncomingMediaAttachment.maxPerMessage)
            .enumerated().map { index, item in
                let payload = item["payload"] as? [String: Any] ?? [:]
                let type = (item["type"] as? String ?? "").lowercased()
                let kind: SGIncomingMediaAttachment.Kind
                switch type {
                case "image": kind = .image
                case "video": kind = .video
                case "audio": kind = .audio
                case "file": kind = .file
                case "fallback": kind = .link
                default:
                    kind = payload["sticker_id"] != nil ? .sticker : .other
                }
                return SGIncomingMediaAttachment(
                    id: "\(messageID)-\(index)",
                    kind: kind,
                    title: item["title"] as? String
                        ?? payload["title"] as? String,
                    urlString: payload["url"] as? String)
            }
    }

    private static func parseChange(_ change: [String: Any], pageID: String) -> SGFBWebhookEvent? {
        guard (change["field"] as? String) == "feed",
              let value = change["value"] as? [String: Any],
              (value["item"] as? String) == "comment",
              (value["verb"] as? String) == "add",
              let commentID = stringID(value["comment_id"]) else { return nil }
        let from = value["from"] as? [String: Any]
        let senderID = stringID(from?["id"]) ?? stringID(value["sender_id"]) ?? ""
        guard !senderID.isEmpty else { return nil }
        return SGFBWebhookEvent(
            pageID: pageID,
            senderPSID: senderID,
            senderName: from?["name"] as? String ?? "",
            // Dedupe theo comment: cùng bình luận gửi lại không tạo sự kiện mới.
            messageID: commentID,
            text: value["message"] as? String ?? "",
            timestamp: dateFromMillis(value["created_time"]),
            kind: .comment,
            commentID: commentID,
            isFromPage: senderID == pageID
        )
    }
}

// MARK: - OAuth / Page token

/// Nơi cất bí mật (Keychain ở tầng app). Module chỉ giữ tokenRef.
public protocol SGFBSecretStore: Sendable {
    func setSecret(_ value: String, ref: String) throws
    func secret(ref: String) throws -> String?
    func deleteSecret(ref: String)
}

public struct SGFBPageOption: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    /// Token Page chỉ đi qua tay lúc kết nối để cất Keychain, không lưu model.
    public var accessToken: String
    public var tasks: [String]

    public init(id: String, name: String, accessToken: String, tasks: [String] = []) {
        self.id = id
        self.name = name
        self.accessToken = accessToken
        self.tasks = tasks
    }

    /// Chỉ Page có quyền nhắn tin mới dùng automation được. Thiếu
    /// tasks (Graph không trả/không rõ quyền) thì coi như KHÔNG có
    /// quyền — fail-closed, không suy diễn được nhắn tin.
    public var canMessage: Bool {
        tasks.contains("MESSAGING") || tasks.contains("MANAGE")
    }
}

public enum SGFBOAuthError: Error, Equatable, Sendable {
    case userCancelled(String)
    case stateMismatch
    case missingCode
    case graphError(String)
    case invalidURL
}

/// Logic OAuth Facebook Login + lấy Page token. App secret KHÔNG BAO GIỜ
/// nằm trong app: đổi code lấy token phải qua relay server giữ secret.
/// Module này dựng URL/request và parse response; relay làm phần bí mật.
public enum SGFBOAuth {
    public static let defaultScopes = [
        "pages_messaging",
        "pages_manage_metadata",
        "pages_read_engagement",
        "pages_show_list",
    ]

    public static func makeState() -> String {
        // Nonce chống CSRF cho callback; so khớp khi quay về.
        UUID().uuidString.replacingOccurrences(of: "-", with: "")
    }

    public static func loginURL(
        appID: String,
        redirectURI: String,
        state: String,
        graphVersion: String = "v21.0",
        scopes: [String] = defaultScopes
    ) throws -> URL {
        guard SGFanpageRelayConfig.isValidAppID(appID),
              !state.isEmpty, !scopes.isEmpty,
              let redirect = URL(string: redirectURI),
              let scheme = redirect.scheme, scheme != "http",
              scheme == "https" || redirect.host != nil
        else { throw SGFBOAuthError.invalidURL }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.facebook.com"
        components.path = "/\(graphVersion)/dialog/oauth"
        components.queryItems = [
            URLQueryItem(name: "client_id", value: appID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "scope", value: scopes.joined(separator: ",")),
            URLQueryItem(name: "response_type", value: "code"),
        ]
        guard let url = components.url else { throw SGFBOAuthError.invalidURL }
        return url
    }

    /// Bóc code từ callback; kiểm tra state trước khi tin code.
    public static func parseCallback(_ url: URL, expectedState: String) throws -> String {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let error = value("error") {
            throw SGFBOAuthError.userCancelled(value("error_description") ?? error)
        }
        guard !expectedState.isEmpty, let state = value("state"), !state.isEmpty,
              SGSHA256.constantTimeEqual(state, expectedState) else {
            throw SGFBOAuthError.stateMismatch
        }
        guard let code = value("code"), !code.isEmpty else { throw SGFBOAuthError.missingCode }
        return code
    }

    /// Request gửi code lên relay để relay đổi lấy user token bằng app secret.
    /// App không tự gọi graph /oauth/access_token vì cần secret.
    public static func makeRelayExchangeRequest(
        relayBaseURL: URL, code: String, redirectURI: String,
        relayAPIKey: String, timeout: TimeInterval = 30
    ) throws -> URLRequest {
        guard let base = SGFanpageRelayConfig.validatedRelayBase(relayBaseURL, relayAPIKey: relayAPIKey) else {
            throw SGFBOAuthError.invalidURL
        }
        var request = URLRequest(
            url: base.appendingPathComponent("facebook/oauth/exchange"),
            timeoutInterval: timeout
        )
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(relayAPIKey, forHTTPHeaderField: "X-Relay-Key")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "code": code,
            "redirect_uri": redirectURI,
        ])
        return request
    }

    /// Parse response relay/Graph trả user token (kèm hạn nếu có).
    public static func parseTokenResponse(
        _ data: Data, now: Date = Date()
    ) throws -> (token: String, expiresAt: Date?) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SGFBOAuthError.graphError("invalid-token-response")
        }
        if let error = json["error"] as? [String: Any] {
            throw SGFBOAuthError.graphError(
                String((error["message"] as? String ?? "oauth-error").prefix(300)))
        }
        guard let token = json["access_token"] as? String, !token.isEmpty else {
            throw SGFBOAuthError.graphError("missing-access-token")
        }
        var expiresAt: Date?
        let seconds = (json["expires_in"] as? NSNumber)?.doubleValue
            ?? Double(json["expires_in"] as? String ?? "")
        if let seconds, seconds > 0 {
            expiresAt = now.addingTimeInterval(seconds)
        }
        return (token, expiresAt)
    }

    /// Request lấy danh sách Page của user kèm Page token: GET /me/accounts.
    public static func makeAccountsRequest(
        userAccessToken: String, graphVersion: String = "v21.0", timeout: TimeInterval = 30
    ) throws -> URLRequest {
        guard isValidGraphVersion(graphVersion),
              !userAccessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let url = URL(string:
            "https://graph.facebook.com/\(graphVersion)/me/accounts?fields=id,name,access_token,tasks&limit=100")
        else { throw SGFBOAuthError.invalidURL }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("Bearer \(userAccessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    public static func parseAccounts(_ data: Data) throws -> [SGFBPageOption] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SGFBOAuthError.graphError("invalid-accounts-response")
        }
        if let error = json["error"] as? [String: Any] {
            throw SGFBOAuthError.graphError(
                String((error["message"] as? String ?? "accounts-error").prefix(300)))
        }
        return (json["data"] as? [[String: Any]] ?? []).compactMap { item in
            guard let id = item["id"] as? String, !id.isEmpty,
                  let token = item["access_token"] as? String, !token.isEmpty else { return nil }
            return SGFBPageOption(
                id: id,
                name: item["name"] as? String ?? id,
                accessToken: token,
                tasks: item["tasks"] as? [String] ?? []
            )
        }
    }

    /// Đăng ký app nhận webhook của Page: POST /{page}/subscribed_apps.
    /// Relay phải đã khai webhook URL + verify token trong Meta App trước.
    public static func makeSubscribeRequest(
        pageID: String,
        pageAccessToken: String,
        graphVersion: String = "v21.0",
        fields: [String] = ["messages", "messaging_postbacks", "feed"],
        timeout: TimeInterval = 30
    ) throws -> URLRequest {
        guard isValidGraphVersion(graphVersion), isValidPageID(pageID),
              !pageAccessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let url = URL(string: "https://graph.facebook.com/\(graphVersion)/\(pageID)/subscribed_apps")
        else { throw SGFBOAuthError.invalidURL }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(pageAccessToken)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "subscribed_fields": fields.joined(separator: ","),
        ])
        return request
    }

    static func isValidGraphVersion(_ value: String) -> Bool {
        value.range(of: #"^v[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil
    }

    static func isValidPageID(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 64 && value.allSatisfy {
            $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-"
        }
    }

    public static func tokenRef(pageID: String) -> String {
        "facebookPage.\(pageID).token"
    }

    /// Cất Page token vào kho bí mật, trả model Page chỉ chứa tokenRef.
    public static func connect(
        option: SGFBPageOption, secretStore: any SGFBSecretStore
    ) throws -> SGFacebookPage {
        let ref = tokenRef(pageID: option.id)
        try secretStore.setSecret(option.accessToken, ref: ref)
        return SGFacebookPage(
            id: option.id,
            name: option.name,
            accountKey: SGAccountKey(platform: .facebookPage, localAccountID: option.id),
            tokenRef: ref
        )
    }

    public static func disconnect(page: SGFacebookPage, secretStore: any SGFBSecretStore) {
        secretStore.deleteSecret(ref: page.tokenRef ?? tokenRef(pageID: page.id))
    }
}

// MARK: - APNs đăng ký + payload relay

public enum SGAPNSEnvironment: String, Codable, Sendable {
    case sandbox
    case production
}

/// Logic đăng ký APNs với relay: app lấy device token từ iOS, gửi relay
/// kèm danh sách Page để relay biết push sự kiện Page nào về máy nào.
/// Relay giữ APNs key (.p8) và gửi push; app không chứa key.
public enum SGAPNSRegistration {
    public static func hexToken(_ deviceToken: Data) -> String {
        SGSHA256.hex(deviceToken)
    }

    public static func payload(
        deviceToken: Data,
        bundleID: String,
        environment: SGAPNSEnvironment,
        pageIDs: [String],
        appVersion: String
    ) -> [String: Any] {
        [
            "platform": "ios",
            "device_token": hexToken(deviceToken),
            "bundle_id": bundleID,
            "environment": environment.rawValue,
            "page_ids": pageIDs,
            "app_version": appVersion,
        ]
    }

    public static func makeRegisterRequest(
        relayBaseURL: URL,
        deviceToken: Data,
        bundleID: String,
        environment: SGAPNSEnvironment,
        pageIDs: [String],
        appVersion: String,
        relayAPIKey: String,
        timeout: TimeInterval = 30
    ) throws -> URLRequest {
        guard let base = SGFanpageRelayConfig.validatedRelayBase(relayBaseURL, relayAPIKey: relayAPIKey),
              !deviceToken.isEmpty, !bundleID.isEmpty else {
            throw SGFBOAuthError.invalidURL
        }
        var request = URLRequest(
            url: base.appendingPathComponent("devices/register"),
            timeoutInterval: timeout
        )
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(relayAPIKey, forHTTPHeaderField: "X-Relay-Key")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload(
            deviceToken: deviceToken, bundleID: bundleID, environment: environment,
            pageIDs: pageIDs, appVersion: appVersion
        ))
        return request
    }
}

/// Push relay gửi về khi có sự kiện Fanpage: đủ để mở đúng hội thoại,
/// không chứa nội dung nhạy cảm ngoài preview đã cắt ngắn phía relay.
public struct SGFBRelayPush: Sendable, Equatable {
    public var pageID: String
    public var senderPSID: String
    public var messageID: String
    public var kind: SGFBWebhookKind

    public init(pageID: String, senderPSID: String, messageID: String, kind: SGFBWebhookKind) {
        self.pageID = pageID
        self.senderPSID = senderPSID
        self.messageID = messageID
        self.kind = kind
    }

    /// Parse userInfo của UNNotification. Nil nếu không phải push Fanpage
    /// của relay (để tầng app bỏ qua, không mở nhầm màn hình).
    public static func parse(userInfo: [AnyHashable: Any]) -> SGFBRelayPush? {
        guard (userInfo["sg_type"] as? String) == "facebook_message",
              let pageID = userInfo["page_id"] as? String, !pageID.isEmpty,
              let psid = userInfo["sender_psid"] as? String, !psid.isEmpty,
              let messageID = userInfo["message_id"] as? String, !messageID.isEmpty
        else { return nil }
        let kind = SGFBWebhookKind(rawValue: userInfo["kind"] as? String ?? "message") ?? .message
        return SGFBRelayPush(pageID: pageID, senderPSID: psid, messageID: messageID, kind: kind)
    }
}

// MARK: - Cấu hình relay (validate dùng chung UI + tầng app)

/// Chuẩn hoá/validate địa chỉ relay và Meta App ID ở một chỗ duy nhất để
/// UI và tầng app không lệch nhau (trước đây UI nhận cả URL có user/pass,
/// query/fragment rồi tầng app dựng redirect_uri sai).
public enum SGFanpageRelayConfig {
    /// Scheme app nhận callback OAuth từ relay qua ASWebAuthenticationSession.
    public static let appCallbackScheme = "swiftgram-business"
    public static let oauthCallbackPath = "facebook/oauth/callback"

    /// Trả URL relay đã chuẩn hoá (bỏ "/" cuối) hoặc nil nếu không hợp lệ:
    /// bắt buộc https, có host, không user/password, không query/fragment.
    public static func normalizedRelayURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              var components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil
        else { return nil }
        components.scheme = "https"
        components.host = host.lowercased()
        while components.path.hasSuffix("/") { components.path.removeLast() }
        return components.url
    }

    /// Kiểm tra relay base + API key dùng chung mọi request relay:
    /// URL phải qua normalizedRelayURL (https, không user/pass/query/
    /// fragment) và key >= 32 ký tự không phải toàn khoảng trắng.
    /// Trước đây các builder chỉ kiểm scheme nên URL chứa
    /// user:pass@host/query vẫn lọt và redirect_uri dựng sai.
    public static func validatedRelayBase(_ relayBaseURL: URL, relayAPIKey: String) -> URL? {
        guard relayAPIKey.count >= 32,
              !relayAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              relayAPIKey.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
        else { return nil }
        return normalizedRelayURL(relayBaseURL.absoluteString)
    }

    public static func isValidAppID(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.count <= 32 && trimmed.allSatisfy(\.isNumber)
    }

    /// redirect_uri khai trong Meta App: relay nhận code rồi chuyển về app.
    public static func redirectURI(relayBaseURL: URL) -> String {
        relayBaseURL.appendingPathComponent(oauthCallbackPath).absoluteString
    }
}


// MARK: - Poll/ack sự kiện relay (scope bắt buộc theo Page)

public struct SGFBRelayQueuedEvent: Sendable, Equatable {
    public var key: String
    public var event: SGFBWebhookEvent
    public init(key: String, event: SGFBWebhookEvent) { self.key = key; self.event = event }
}

public enum SGFBRelayClient {
    private static func validate(relayBaseURL: URL, pageID: String, relayAPIKey: String) throws -> URL {
        let page = pageID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let base = SGFanpageRelayConfig.validatedRelayBase(relayBaseURL, relayAPIKey: relayAPIKey),
              page == pageID, !page.isEmpty, page.count <= 64,
              page.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" })
        else { throw SGFBOAuthError.invalidURL }
        return base
    }

    public static func makePollRequest(
        relayBaseURL: URL, pageID: String, relayAPIKey: String, timeout: TimeInterval = 30
    ) throws -> URLRequest {
        let base = try validate(relayBaseURL: relayBaseURL, pageID: pageID, relayAPIKey: relayAPIKey)
        var components = URLComponents(
            url: base.appendingPathComponent("events"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "page_id", value: pageID)]
        guard let url = components?.url else { throw SGFBOAuthError.invalidURL }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue(relayAPIKey, forHTTPHeaderField: "X-Relay-Key")
        return request
    }

    public static func parsePollResponse(_ data: Data, pageID: String) throws -> [SGFBRelayQueuedEvent] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["events"] as? [[String: Any]] else {
            throw SGFBOAuthError.graphError("invalid-relay-events")
        }
        return items.compactMap { item in
            guard let key = item["key"] as? String,
                  key.hasPrefix("event:\(pageID):"),
                  (item["page_id"] as? String) == pageID,
                  let psid = item["sender_psid"] as? String, !psid.isEmpty,
                  let messageID = item["message_id"] as? String, !messageID.isEmpty
            else { return nil }
            let ms = (item["timestamp_ms"] as? NSNumber)?.doubleValue ?? 0
            let eventTimestamp: Date? = ms > 0 ? Date(timeIntervalSince1970: ms / 1000) : nil
            // Relay cũ không gửi attachments: mảng rỗng, tin giữ
            // placeholder như trước. Relay mới gửi type/url/title
            // đã lọc https; Core kiểm tra lại lần nữa.
            let attachments = SGFBWebhookParser.parseAttachments(
                (item["attachments"] as? [[String: Any]] ?? []).map { entry in
                    [
                        "type": entry["type"] as? String ?? "",
                        "title": entry["title"] as? String ?? "",
                        "payload": ["url": entry["url"] as? String ?? ""],
                    ] as [String: Any]
                },
                messageID: messageID)
            return SGFBRelayQueuedEvent(key: key, event: SGFBWebhookEvent(
                pageID: pageID,
                senderPSID: psid,
                senderName: item["sender_name"] as? String ?? "",
                messageID: messageID,
                text: item["text"] as? String ?? "",
                timestamp: eventTimestamp,
                kind: SGFBWebhookKind(rawValue: item["kind"] as? String ?? "message") ?? .message,
                commentID: item["comment_id"] as? String,
                isFromPage: item["is_from_page"] as? Bool ?? false,
                attachments: attachments
            ))
        }
    }

    public static func makeAckRequest(
        relayBaseURL: URL, pageID: String, keys: [String],
        relayAPIKey: String, timeout: TimeInterval = 30
    ) throws -> URLRequest {
        let base = try validate(relayBaseURL: relayBaseURL, pageID: pageID, relayAPIKey: relayAPIKey)
        guard keys.allSatisfy({ $0.hasPrefix("event:\(pageID):") }) else {
            throw SGFBOAuthError.invalidURL
        }
        var request = URLRequest(
            url: base.appendingPathComponent("events/ack"), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(relayAPIKey, forHTTPHeaderField: "X-Relay-Key")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "page_id": pageID, "keys": Array(keys.prefix(100)),
        ])
        return request
    }
}
