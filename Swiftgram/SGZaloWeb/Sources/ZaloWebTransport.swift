import Foundation
import SGBusinessCore

/// Skeleton transport Zalo Web thật, thiết kế theo bằng chứng zca-js 2.4.0
/// (xem docs/swiftgram-muse/12-zalo-web-transport.md).
///
/// CHƯA NỐI MẠNG THẬT: builder URL/form/khung WS và crypto AES/MD5/GCM/
/// inflate đã implement + test vector; phần gọi mạng ném `notConnected`
/// rõ ràng thay vì giả vờ chạy. Không bịa endpoint.

/// Endpoint Zalo Web đã kiểm chứng từ zca-js (loginQR.js, login.js).
public enum SGZaloWebEndpoint {
    public static let loginPage = "https://id.zalo.me/account?continue=https%3A%2F%2Fchat.zalo.me%2F"
    public static let loginInfo = "https://id.zalo.me/account/logininfo"
    public static let verifyClient = "https://id.zalo.me/account/verify-client"
    public static let qrGenerate = "https://id.zalo.me/account/authen/qr/generate"
    public static let qrWaitingScan = "https://id.zalo.me/account/authen/qr/waiting-scan"
    public static let qrWaitingConfirm = "https://id.zalo.me/account/authen/qr/waiting-confirm"
    public static let checkSession = "https://id.zalo.me/account/checksession?continue=https%3A%2F%2Fchat.zalo.me%2Findex.html"
    public static let userInfo = "https://jr.chat.zalo.me/jr/userinfo"
    public static let getLoginInfo = "https://wpa.chat.zalo.me/api/login/getLoginInfo"
    public static let getServerInfo = "https://wpa.chat.zalo.me/api/login/getServerInfo"
    public static let webOrigin = "https://chat.zalo.me"

    /// Mặc định khi không dò được từ bundle chat.zalo.me (context.js).
    public static let defaultAPIType = 30
    public static let defaultAPIVersion = 695
    /// Timeout QR phía client (loginQR.js đặt 100 giây).
    public static let qrTimeout: TimeInterval = 100

    /// Gắn zpw_ver/zpw_type như makeURL của zca-js.
    public static func apiURL(_ base: String, apiType: Int, apiVersion: Int, extra: [String: String] = [:]) -> URL? {
        guard var components = URLComponents(string: base) else { return nil }
        var items = components.queryItems ?? []
        for (key, value) in extra.sorted(by: { $0.key < $1.key }) {
            items.append(URLQueryItem(name: key, value: value))
        }
        if !items.contains(where: { $0.name == "zpw_ver" }) {
            items.append(URLQueryItem(name: "zpw_ver", value: String(apiVersion)))
        }
        if !items.contains(where: { $0.name == "zpw_type" }) {
            items.append(URLQueryItem(name: "zpw_type", value: String(apiType)))
        }
        components.queryItems = items
        return components.url
    }

    /// Form body các bước QR (loginQR.js). Trả về cặp khoá/giá trị đúng thứ tự.
    public static func qrForm(step: String, version: String, code: String? = nil) -> [(String, String)] {
        switch step {
        case "logininfo", "generate":
            return [("continue", "https://zalo.me/pc"), ("v", version)]
        case "verify-client":
            return [("type", "device"), ("continue", "https://zalo.me/pc"), ("v", version)]
        case "waiting-scan":
            return [("code", code ?? ""), ("continue", "https://chat.zalo.me/"), ("v", version)]
        case "waiting-confirm":
            return [("code", code ?? ""), ("gToken", ""), ("gAction", "CONFIRM_QR"),
                    ("continue", "https://chat.zalo.me/"), ("v", version)]
        default:
            return []
        }
    }

    /// Trích login version từ HTML trang đăng nhập:
    /// `https://stc-zlogin.zdn.vn/main-<version>.js` (loginQR.js loadLoginPage).
    public static func loginVersion(fromHTML html: String) -> String? {
        let marker = "https://stc-zlogin.zdn.vn/main-"
        guard let start = html.range(of: marker) else { return nil }
        let rest = html[start.upperBound...]
        guard let end = rest.range(of: ".js") else { return nil }
        let version = String(rest[..<end.lowerBound])
        guard !version.isEmpty,
              version.allSatisfy({ $0.isNumber || $0 == "." }) else { return nil }
        return version
    }
}

/// Phiên Web của một nick. Bí mật thật (cookie, secretKey) nằm Keychain ở
/// tầng app; struct này chỉ giữ tham chiếu + danh tính web cố định.
public struct SGZaloWebSession: Sendable, Equatable {
    public var account: SGAccountKey
    /// imei web: UUID + "-" + MD5(userAgent), cố định theo nick.
    public var imei: String
    public var userAgent: String
    public var apiType: Int
    public var apiVersion: Int
    /// Tham chiếu Keychain cho cookie jar đã serialize.
    public var cookieRef: String
    /// Tham chiếu Keychain cho secretKey (zpw_enk) sau getLoginInfo.
    public var secretKeyRef: String?
    /// Service map zpw_service_map_v3 (chat/group/file...) sau đăng nhập.
    public var serviceMap: [String: [String]]
    /// URL WebSocket zpw_ws sau đăng nhập.
    public var webSocketURLs: [String]

    public init(
        account: SGAccountKey,
        imei: String,
        userAgent: String,
        apiType: Int = SGZaloWebEndpoint.defaultAPIType,
        apiVersion: Int = SGZaloWebEndpoint.defaultAPIVersion,
        cookieRef: String,
        secretKeyRef: String? = nil,
        serviceMap: [String: [String]] = [:],
        webSocketURLs: [String] = []
    ) {
        self.account = account
        self.imei = imei
        self.userAgent = userAgent
        self.apiType = apiType
        self.apiVersion = apiVersion
        self.cookieRef = cookieRef
        self.secretKeyRef = secretKeyRef
        self.serviceMap = serviceMap
        self.webSocketURLs = webSocketURLs
    }

    /// URL gửi text 1-1/nhóm từ service map (sendMessage.js).
    public func sendTextURL(isGroup: Bool, hasMention: Bool = false) -> URL? {
        let base: String?
        if isGroup {
            base = serviceMap["group"]?.first.map { $0 + "/api/group/" + (hasMention ? "mention" : "sendmsg") }
        } else {
            base = serviceMap["chat"]?.first.map { $0 + "/api/message/sms" }
        }
        guard let base else { return nil }
        return SGZaloWebEndpoint.apiURL(base, apiType: apiType, apiVersion: apiVersion, extra: ["nretry": "0"])
    }
}

/// Khung WebSocket Zalo: 4 byte header [version][cmd UInt16 LE][subCmd]
/// + payload JSON (listen.js sendWs/getHeader).
public enum SGZaloWSFrame {
    public static func encode(version: UInt8 = 1, cmd: UInt16, subCmd: UInt8, payloadJSON: Data) -> Data {
        var data = Data(capacity: 4 + payloadJSON.count)
        data.append(version)
        data.append(UInt8(cmd & 0xFF))
        data.append(UInt8((cmd >> 8) & 0xFF))
        data.append(subCmd)
        data.append(payloadJSON)
        return data
    }

    public static func decodeHeader(_ data: Data) -> (version: UInt8, cmd: UInt16, subCmd: UInt8, payload: Data)? {
        guard data.count >= 4 else { return nil }
        let bytes = [UInt8](data.prefix(4))
        let cmd = UInt16(bytes[1]) | (UInt16(bytes[2]) << 8)
        return (bytes[0], cmd, bytes[3], data.dropFirst(4))
    }

    /// Loại sự kiện theo cmd đã có bằng chứng trong listen.js.
    public enum EventKind: Sendable, Equatable {
        case cipherKey        // 1/1
        case userMessage      // 501, 551
        case groupMessage     // 521
        case oldUserMessages  // 510/1
        case oldGroupMessages // 511/1
        case userDeliveredSeen   // 502
        case groupDeliveredSeen  // 522
        case control          // 601
        case typing           // 602
        case reaction         // 612
        case oldReactions     // 610, 611
        case duplicateConnection // 3000
        case unknown
    }

    public static func eventKind(cmd: UInt16, subCmd: UInt8) -> EventKind {
        switch (cmd, subCmd) {
        case (1, 1): return .cipherKey
        case (501, 0), (551, 0): return .userMessage
        case (521, 0): return .groupMessage
        case (510, 1): return .oldUserMessages
        case (511, 1): return .oldGroupMessages
        case (502, 0): return .userDeliveredSeen
        case (522, 0): return .groupDeliveredSeen
        case (601, 0): return .control
        case (602, 0): return .typing
        case (612, _): return .reaction
        case (610, _), (611, _): return .oldReactions
        case (3000, 0): return .duplicateConnection
        default: return .unknown
        }
    }
}

/// Mã hoá giao thức Zalo Web. Bản thật thuần Swift ở ZaloCrypto.swift
/// (`SGZaloWebCrypto`), đã kiểm chứng vector độc lập trên Linux.
/// - params/response: AES-CBC, IV 16 byte 0, PKCS7, khoá secretKey base64
///   (utils.js encodeAES/decodeAES); ParamsEncryptor dùng khoá UTF-8.
/// - sự kiện WS encrypt 2/3: AES-GCM iv=AAD tách 16+16 byte đầu, rồi
///   inflate trừ encrypt 3 (utils.js decodeEventData).
public protocol SGZaloCrypto: Sendable {
    func encryptParams(_ json: Data, secretKeyBase64: String) throws -> String
    func decryptResponse(_ base64: String, secretKeyBase64: String) throws -> Data
    func decryptEvent(data: String, encryptType: Int, cipherKeyBase64: String?) throws -> Data
}

/// Transport thật (skeleton): cổng proxy fail-closed bắt buộc trước mọi
/// thao tác; phần mạng chưa nối nên ném notConnected rõ ràng.
/// Tầng app cấp `proxyGate` nối SGProxyManager.assertCanRun và
/// `sessionProvider` cấp URLSession đã gắn proxy của nick — module này
/// không có đường URLSession.shared.
public final class SGZaloWebTransport: SGZaloTransport, @unchecked Sendable {
    public let session: SGZaloWebSession
    private let proxyGate: @Sendable () throws -> Void
    private let crypto: (any SGZaloCrypto)?

    public init(
        session: SGZaloWebSession,
        proxyGate: @escaping @Sendable () throws -> Void,
        crypto: (any SGZaloCrypto)? = SGZaloWebCrypto()
    ) {
        self.session = session
        self.proxyGate = proxyGate
        self.crypto = crypto
    }

    private func assertProxyGate() throws {
        do {
            try proxyGate()
        } catch {
            // Proxy lỗi/chưa kiểm tra: dừng nick, không fallback IP thật.
            throw SGZaloTransportError.notConnected
        }
    }

    public func requestQR() async throws -> (payload: String, expiresAt: Date) {
        try assertProxyGate()
        // TODO nối thật: loadLoginPage -> logininfo -> verify-client ->
        // qr/generate (docs 12, bước 1). Chưa kiểm chứng trên iPhone.
        throw SGZaloTransportError.notConnected
    }

    public func pollQR() async throws -> SGZaloQREvent {
        try assertProxyGate()
        // TODO nối thật: waiting-scan -> waiting-confirm -> checksession
        // -> userinfo -> getLoginInfo/getServerInfo (docs 12, bước 1–2).
        throw SGZaloTransportError.notConnected
    }

    public func sendText(conversationID: String, text: String) async throws -> String {
        try assertProxyGate()
        guard crypto != nil, session.secretKeyRef != nil else {
            throw SGZaloTransportError.notConnected
        }
        // TODO nối thật: POST serviceMap chat/group, params AES-CBC
        // secretKey, response error_code (docs 12, bước 4).
        throw SGZaloTransportError.notConnected
    }
}
