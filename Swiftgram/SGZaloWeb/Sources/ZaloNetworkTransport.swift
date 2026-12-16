import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SGBusinessCore

/// Transport mạng thật Zalo Web theo docs 12 (bằng chứng zca-js 2.4.0).
///
/// Mọi request/WS đều qua `proxyGate` trước khi chạm mạng và qua
/// HTTP/WS client do tầng app cấp (URLSession đã gắn proxy của nick).
/// Không có client/gate hợp lệ thì ném notConnected — tuyệt đối không
/// fallback URLSession.shared/IP thật. Cookie jar riêng từng nick,
/// serialize vào secret store (Keychain ở tầng app) sau mỗi thay đổi.
public final class SGZaloWebTransport: SGZaloTransport, @unchecked Sendable {
    public private(set) var session: SGZaloWebSession
    public private(set) var remoteAccountID: String?
    public private(set) var displayName: String?
    public private(set) var socketSettings = SGZaloSocketSettings()
    /// Giới hạn upload media từ getServerInfo; nil thì media
    /// fail-closed, không tự đặt giới hạn.
    public private(set) var shareFileSettings: SGZaloShareFileSettings?
    /// Chờ control file_done cho upload file/video của nick này.
    public let uploadRegistry = SGZaloUploadCompletionRegistry()
    public let cookieJar = SGZaloCookieJar()

    private let proxyGate: @Sendable () throws -> Void
    private let httpClient: (any SGZaloHTTPClient)?
    private let webSocketClient: (any SGZaloWebSocketClient)?
    private let secretStore: (any SGZaloSecretStore)?
    private let crypto: any SGZaloCrypto
    private let nowProvider: @Sendable () -> Date
    private let lock = NSLock()
    private func withLock<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    private var secretKey: String?
    private var qrVersion: String?
    private var qrCode: String?
    private var qrExpiresAt: Date?
    private var qrScanned = false
    private var listener: SGZaloWebListener?

    // Cầu nối nội bộ cho ZaloGroupTransport (cùng module): dùng chung
    // secretKey/crypto và đường perform qua cổng proxy + cookie jar.
    var groupCrypto: any SGZaloCrypto { crypto }
    var groupSecretKey: String? { withLock { secretKey } }
    func groupPerform(_ request: URLRequest) async throws -> SGZaloHTTPResponse {
        try await perform(request)
    }


    private struct SessionMetadata: Codable {
        var imei: String
        var userAgent: String
        var apiType: Int
        var apiVersion: Int
        var remoteAccountID: String?
        var displayName: String?
        var serviceMap: [String: [String]]
        var webSocketURLs: [String]
        var socketSettings: SGZaloSocketSettings
        /// Optional để metadata bản cũ (chưa có trường này) vẫn đọc được.
        var shareFileSettings: SGZaloShareFileSettings?
    }

    private var metadataRef: String { "zalo.\(session.account.localAccountID).session.v1" }
    private var secretKeyRef: String {
        session.secretKeyRef ?? "zalo.\(session.account.localAccountID).secret-key.v1"
    }

    public init(
        session: SGZaloWebSession,
        proxyGate: @escaping @Sendable () throws -> Void,
        httpClient: (any SGZaloHTTPClient)? = nil,
        webSocketClient: (any SGZaloWebSocketClient)? = nil,
        secretStore: (any SGZaloSecretStore)? = nil,
        crypto: any SGZaloCrypto = SGZaloWebCrypto(),
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.session = session
        self.proxyGate = proxyGate
        self.httpClient = httpClient
        self.webSocketClient = webSocketClient
        self.secretStore = secretStore
        self.crypto = crypto
        self.nowProvider = nowProvider
        restorePersistedState()
    }

    // MARK: - Cổng proxy + HTTP nền

    private func assertProxyGate() throws {
        do { try proxyGate() } catch { throw SGZaloTransportError.notConnected }
    }

    private func requireHTTPClient() throws -> any SGZaloHTTPClient {
        guard let httpClient else { throw SGZaloTransportError.notConnected }
        return httpClient
    }

    private static let browserHeaders: [String: String] = [
        "accept-language": "vi-VN,vi;q=0.9,fr-FR;q=0.8,fr;q=0.7,en-US;q=0.6,en;q=0.5",
        "sec-ch-ua": "\"Chromium\";v=\"130\", \"Google Chrome\";v=\"130\", \"Not?A_Brand\";v=\"99\"",
        "sec-ch-ua-mobile": "?0",
        "sec-ch-ua-platform": "\"Windows\"",
    ]

    private func perform(
        _ request: URLRequest, followRedirects: Bool = true
    ) async throws -> SGZaloHTTPResponse {
        try assertProxyGate()
        let client = try requireHTTPClient()
        var request = request
        request.httpShouldHandleCookies = false
        if let url = request.url, request.value(forHTTPHeaderField: "Cookie") == nil,
           let cookie = cookieJar.cookieHeader(for: url, now: nowProvider()) {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue(session.userAgent, forHTTPHeaderField: "User-Agent")
        }
        let response: SGZaloHTTPResponse
        do {
            response = try await client.perform(request, followRedirects: followRedirects)
        } catch let error as SGZaloTransportError {
            throw error
        } catch {
            throw SGZaloTransportError.ambiguous("network:\(type(of: error))")
        }
        if let url = request.url, !response.capturedSetCookies.isEmpty {
            cookieJar.capture(setCookieHeaders: response.capturedSetCookies,
                              responseURL: response.finalURL ?? url, now: nowProvider())
            persistCookies()
        }
        return response
    }

    private func formRequest(
        url: String, form: [(String, String)], referer: String, timeout: TimeInterval = 30
    ) throws -> URLRequest {
        guard let url = URL(string: url) else { throw SGZaloTransportError.rejected("bad-url") }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.httpBody = Data(Self.formEncode(form).utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        Self.browserHeaders.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        return request
    }

    private func getRequest(url: URL, referer: String, accept: String = "*/*",
                            timeout: TimeInterval = 30) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(referer, forHTTPHeaderField: "Referer")
        Self.browserHeaders.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        return request
    }

    static func formEncode(_ form: [(String, String)]) -> String {
        form.map { "\(percentEncode($0.0))=\(percentEncode($0.1))" }.joined(separator: "&")
    }

    static func percentEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    // MARK: - JSON helpers (ID giữ dạng chuỗi, không qua Double)

    static func jsonObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func stringValue(_ value: Any?) -> String? {
        switch value {
        case let string as String: return string
        case let number as NSNumber: return number.stringValue
        default: return nil
        }
    }

    static func intValue(_ value: Any?) -> Int? {
        switch value {
        case let number as NSNumber: return number.intValue
        case let string as String: return Int(string)
        default: return nil
        }
    }

    private func jsonResponse(_ response: SGZaloHTTPResponse) throws -> [String: Any] {
        guard (200..<400).contains(response.statusCode) else {
            throw SGZaloTransportError.ambiguous("http-\(response.statusCode)")
        }
        guard let json = Self.jsonObject(response.data) else {
            throw SGZaloTransportError.ambiguous("bad-json")
        }
        return json
    }

    // MARK: - Bước 1: QR

    public func requestQR() async throws -> (payload: String, expiresAt: Date) {
        try assertProxyGate()
        // Xin QR mới thất bại không được phá phiên cũ: chụp jar/trạng
        // thái QR hiện tại, lỗi thì khôi phục cả RAM lẫn Keychain
        // (perform() đã persist cookie dở dang trong lúc thử).
        let savedRecords = cookieJar.allRecords
        let savedQR: (String?, String?, Date?, Bool) = withLock {
            (qrVersion, qrCode, qrExpiresAt, qrScanned)
        }
        do {
            return try await requestQRInternal()
        } catch {
            cookieJar.replaceAll(savedRecords)
            withLock {
                qrVersion = savedQR.0; qrCode = savedQR.1
                qrExpiresAt = savedQR.2; qrScanned = savedQR.3
            }
            persistCookies()
            throw error
        }
    }

    private func requestQRInternal() async throws -> (payload: String, expiresAt: Date) {
        // Phiên QR mới: jar sạch như loginQR.js (ctx.cookie = new CookieJar()).
        cookieJar.clear()
        withLock { qrScanned = false; qrCode = nil }

        guard let pageURL = URL(string: SGZaloWebEndpoint.loginPage) else {
            throw SGZaloTransportError.rejected("bad-url")
        }
        let page = try await perform(getRequest(
            url: pageURL, referer: "https://chat.zalo.me/",
            accept: "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"))
        guard (200..<400).contains(page.statusCode),
              let version = SGZaloWebEndpoint.loginVersion(
                fromHTML: String(decoding: page.data, as: UTF8.self)) else {
            throw SGZaloTransportError.rejected("login-version-not-found")
        }
        let referer = "https://id.zalo.me/account?continue=https%3A%2F%2Fzalo.me%2Fpc"
        _ = try await perform(formRequest(
            url: SGZaloWebEndpoint.loginInfo,
            form: SGZaloWebEndpoint.qrForm(step: "logininfo", version: version), referer: referer))
        _ = try await perform(formRequest(
            url: SGZaloWebEndpoint.verifyClient,
            form: SGZaloWebEndpoint.qrForm(step: "verify-client", version: version), referer: referer))
        let generated = try jsonResponse(try await perform(formRequest(
            url: SGZaloWebEndpoint.qrGenerate,
            form: SGZaloWebEndpoint.qrForm(step: "generate", version: version), referer: referer)))
        guard let data = generated["data"] as? [String: Any],
              let code = Self.stringValue(data["code"]), !code.isEmpty,
              let image = Self.stringValue(data["image"]), !image.isEmpty else {
            let errorCode = Self.intValue(generated["error_code"]) ?? -1
            throw SGZaloTransportError.rejected("qr-generate-\(errorCode)")
        }
        let payload = image.hasPrefix("data:image/png;base64,")
            ? String(image.dropFirst("data:image/png;base64,".count)) : image
        let expiresAt = nowProvider().addingTimeInterval(SGZaloWebEndpoint.qrTimeout)
        withLock { qrVersion = version; qrCode = code; qrExpiresAt = expiresAt }
        persistCookies()
        return (payload, expiresAt)
    }

    public func pollQR() async throws -> SGZaloQREvent {
        try assertProxyGate()
        let (version, code, expiresAt, scanned): (String?, String?, Date?, Bool) = {
            lock.lock(); defer { lock.unlock() }
            return (qrVersion, qrCode, qrExpiresAt, qrScanned)
        }()
        guard let version, let code else { throw SGZaloTransportError.notConnected }
        if let expiresAt, nowProvider() > expiresAt, !scanned {
            return .expired
        }
        let referer = "https://id.zalo.me/account?continue=https%3A%2F%2Fchat.zalo.me%2F"
        if !scanned {
            let result = try jsonResponse(try await perform(formRequest(
                url: SGZaloWebEndpoint.qrWaitingScan,
                form: SGZaloWebEndpoint.qrForm(step: "waiting-scan", version: version, code: code),
                referer: referer, timeout: 65)))
            let scanError = Self.intValue(result["error_code"]) ?? 0
            if scanError == 8 { return .waiting }
            guard scanError == 0 else {
                return .failed(reason: "waiting-scan-\(scanError)")
            }
            guard let data = result["data"] as? [String: Any], !data.isEmpty else {
                throw SGZaloTransportError.ambiguous("waiting-scan-no-data")
            }
            withLock {
                qrScanned = true
                displayName = Self.stringValue(data["display_name"]) ?? displayName
            }
            return .scanned
        }
        let result = try jsonResponse(try await perform(formRequest(
            url: SGZaloWebEndpoint.qrWaitingConfirm,
            form: SGZaloWebEndpoint.qrForm(step: "waiting-confirm", version: version, code: code),
            referer: referer, timeout: 65)))
        let errorCode = Self.intValue(result["error_code"]) ?? -1
        if errorCode == 8 { return .waiting }
        if errorCode == -13 { return .authFailed(reason: "qr-declined") }
        guard errorCode == 0 else {
            return .failed(reason: "waiting-confirm-\(errorCode)")
        }
        // Chốt cookie phiên: redirect manual, không theo redirect.
        guard let checkURL = URL(string: SGZaloWebEndpoint.checkSession) else {
            throw SGZaloTransportError.rejected("bad-url")
        }
        _ = try await perform(getRequest(
            url: checkURL, referer: referer,
            accept: "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"),
            followRedirects: false)
        guard let userInfoURL = URL(string: SGZaloWebEndpoint.userInfo) else {
            throw SGZaloTransportError.rejected("bad-url")
        }
        let userInfo = try jsonResponse(try await perform(getRequest(
            url: userInfoURL, referer: "https://chat.zalo.me/")))
        guard let data = userInfo["data"] as? [String: Any],
              (data["logged"] as? Bool) == true else {
            return .authFailed(reason: "not-logged-in")
        }
        if let info = data["info"] as? [String: Any] {
            withLock {
                displayName = Self.stringValue(info["displayName"])
                    ?? Self.stringValue(info["display_name"]) ?? displayName
            }
        }
        let uid = try await openSession()
        return .authorized(remoteAccountID: uid)
    }

    // MARK: - Bước 2: mở phiên API

    /// Khôi phục phiên từ cookie Keychain: getLoginInfo/getServerInfo lại,
    /// không quét QR trừ khi server báo lỗi xác thực rõ.
    @discardableResult
    public func restoreSession() async throws -> String {
        try assertProxyGate()
        guard !cookieJar.allRecords.isEmpty else {
            throw SGZaloTransportError.sessionExpired
        }
        return try await openSession()
    }

    @discardableResult
    public func openSession() async throws -> String {
        try assertProxyGate()
        await detectAPIVersionIfNeeded()
        let loginInfo = try await fetchLoginInfo()
        guard let uid = Self.stringValue(loginInfo["uid"]), !uid.isEmpty,
              let enk = Self.stringValue(loginInfo["zpw_enk"]), !enk.isEmpty else {
            throw SGZaloTransportError.sessionExpired
        }
        let serverInfo = try await fetchServerInfo()
        withLock {
        remoteAccountID = uid
        secretKey = enk
        session.secretKeyRef = secretKeyRef
        // Phiên mới không có map/ws thì xoá của phiên/nick cũ, không
        // gửi tin qua endpoint của tài khoản trước.
        if let map = loginInfo["zpw_service_map_v3"] as? [String: Any] {
            session.serviceMap = map.mapValues { value in
                (value as? [Any])?.compactMap { Self.stringValue($0) } ?? []
            }
        } else {
            session.serviceMap = [:]
        }
        if let ws = loginInfo["zpw_ws"] as? [Any] {
            session.webSocketURLs = ws.compactMap { Self.stringValue($0) }
        } else {
            session.webSocketURLs = []
        }
        let settings = (serverInfo["setttings"] as? [String: Any])
            ?? (serverInfo["settings"] as? [String: Any]) ?? [:]
        socketSettings = Self.parseSocketSettings(settings)
        shareFileSettings = SGZaloShareFileSettings.parse(settings)
        }
        persistAll()
        return uid
    }

    private func fetchLoginInfo() async throws -> [String: Any] {
        let now = nowProvider()
        let encryptor = try SGZaloParamsEncryptor(
            type: session.apiType, imei: session.imei,
            firstLaunchTime: Int64(now.timeIntervalSince1970 * 1000))
        let plain: [String: Any] = [
            "computer_name": "Web", "imei": session.imei, "language": "vi",
            "ts": Int64(now.timeIntervalSince1970 * 1000),
        ]
        let plainData = try JSONSerialization.data(withJSONObject: plain)
        var params = encryptor.getParams()
        params["params"] = try encryptor.encryptData(plainData)
        params["type"] = String(session.apiType)
        params["client_version"] = String(session.apiVersion)
        params["signkey"] = SGZaloSignKey.sign(type: "getlogininfo", params: params)
        guard let url = SGZaloWebEndpoint.apiURL(
            SGZaloWebEndpoint.getLoginInfo, apiType: session.apiType,
            apiVersion: session.apiVersion, extra: params.merging(["nretry": "0"]) { $1 }) else {
            throw SGZaloTransportError.rejected("bad-url")
        }
        let json = try jsonResponse(try await perform(apiGetRequest(url: url)))
        if let errorCode = Self.intValue(json["error_code"]), errorCode != 0 {
            throw SGZaloTransportError.sessionExpired
        }
        guard let dataString = Self.stringValue(json["data"]) else {
            throw SGZaloTransportError.sessionExpired
        }
        let decrypted = try encryptor.decryptData(
            dataString.removingPercentEncoding ?? dataString)
        guard let object = Self.jsonObject(decrypted) else {
            throw SGZaloTransportError.ambiguous("login-info-bad-json")
        }
        if let inner = object["data"] as? [String: Any] { return inner }
        return object
    }

    private func fetchServerInfo() async throws -> [String: Any] {
        let signParams: [String: String] = [
            "imei": session.imei, "type": String(session.apiType),
            "client_version": String(session.apiVersion), "computer_name": "Web",
        ]
        var query = signParams
        query["signkey"] = SGZaloSignKey.sign(type: "getserverinfo", params: signParams)
        // getServerInfo: makeURL(..., apiVersion=false) — không zpw_ver/zpw_type.
        guard var components = URLComponents(string: SGZaloWebEndpoint.getServerInfo) else {
            throw SGZaloTransportError.rejected("bad-url")
        }
        components.queryItems = query.sorted { $0.key < $1.key }
            .map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components.url else { throw SGZaloTransportError.rejected("bad-url") }
        let json = try jsonResponse(try await perform(apiGetRequest(url: url)))
        guard let data = json["data"] as? [String: Any] else {
            throw SGZaloTransportError.ambiguous("server-info-no-data")
        }
        return data
    }

    private func apiGetRequest(url: URL) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "GET"
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("https://chat.zalo.me", forHTTPHeaderField: "Origin")
        request.setValue("https://chat.zalo.me/", forHTTPHeaderField: "Referer")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        return request
    }

    static func parseSocketSettings(_ settings: [String: Any]) -> SGZaloSocketSettings {
        let features = settings["features"] as? [String: Any] ?? [:]
        let socket = features["socket"] as? [String: Any] ?? [:]
        var retries: [String: SGZaloSocketSettings.Retry] = [:]
        if let rawRetries = socket["retries"] as? [String: Any] {
            for (code, value) in rawRetries {
                guard let entry = value as? [String: Any] else { continue }
                let times: [Int]
                if let single = intValue(entry["times"]) { times = [single] }
                else if let list = entry["times"] as? [Any] {
                    times = list.compactMap { intValue($0) }
                } else { times = [] }
                retries[code] = .init(timesMs: times, max: intValue(entry["max"]) ?? 0)
            }
        }
        return SGZaloSocketSettings(
            pingIntervalMs: intValue(socket["ping_interval"]) ?? 30_000,
            closeAndRetryCodes: (socket["close_and_retry_codes"] as? [Any])?
                .compactMap { intValue($0) } ?? [],
            rotateErrorCodes: (socket["rotate_error_codes"] as? [Any])?
                .compactMap { intValue($0) } ?? [],
            retries: retries)
    }

    /// Dò apiType/apiVersion từ bundle chat.zalo.me (apiVersion.js);
    /// không dò được thì giữ mặc định 30/695, không đoán số khác.
    private func detectAPIVersionIfNeeded() async {
        guard session.apiType == SGZaloWebEndpoint.defaultAPIType,
              session.apiVersion == SGZaloWebEndpoint.defaultAPIVersion,
              let pageURL = URL(string: "https://chat.zalo.me/") else { return }
        guard let page = try? await perform(getRequest(
            url: pageURL, referer: "https://chat.zalo.me/",
            accept: "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8")),
              (200..<400).contains(page.statusCode) else { return }
        let html = String(decoding: page.data, as: UTF8.self)
        let bundleName = Self.bundleName(fromHTML: html)
        for scriptURL in Self.scriptURLs(fromHTML: html) {
            guard let script = try? await perform(getRequest(
                url: scriptURL, referer: "https://chat.zalo.me/")),
                  (200..<400).contains(script.statusCode) else { continue }
            if let detected = Self.parseAPIVersion(
                script: String(decoding: script.data, as: UTF8.self), bundleName: bundleName) {
                withLock {
                    session.apiType = detected.apiType
                    session.apiVersion = detected.apiVersion
                }
                return
            }
        }
    }

    static func bundleName(fromHTML html: String) -> String {
        guard let range = html.range(of: "__ZaBUNDLENAME__") else { return "WEB" }
        let rest = html[range.upperBound...]
        let quoted = rest.split(separator: "'").dropFirst().first
            ?? rest.split(separator: "\"").dropFirst().first
        return quoted.map(String.init) ?? "WEB"
    }

    static func scriptURLs(fromHTML html: String) -> [URL] {
        var urls: [URL] = []
        var search = html[...]
        while true {
            let doubleRange = search.range(of: "src=\"")
            let singleRange = search.range(of: "src='")
            let srcRange: Range<String.Index>?
            let quote: Character
            switch (doubleRange, singleRange) {
            case let (d?, s?) where s.lowerBound < d.lowerBound:
                srcRange = s; quote = "'"
            case let (d?, _):
                srcRange = d; quote = "\""
            case let (nil, s?):
                srcRange = s; quote = "'"
            case (nil, nil):
                srcRange = nil; quote = "\""
            }
            guard let srcRange else { break }
            let rest = search[srcRange.upperBound...]
            guard let end = rest.firstIndex(of: quote) else { break }
            let raw = String(rest[..<end])
            search = rest[end...]
            // Chỉ script https trên host static của Zalo: prefix
            // "zalo-chat-static." từng nhận cả zalo-chat-static.evil.com.
            guard raw.hasSuffix(".js"),
                  let url = URL(string: raw, relativeTo: URL(string: "https://chat.zalo.me/")),
                  url.scheme == "https",
                  let host = url.host?.lowercased(),
                  host == "zalo-chat-static.zdn.vn" || host.hasSuffix(".zdn.vn")
            else { continue }
            urls.append(url)
        }
        return urls.sorted {
            $0.lastPathComponent.hasPrefix("default-embed-render.")
                && !$1.lastPathComponent.hasPrefix("default-embed-render.")
        }
    }

    static func parseAPIVersion(script: String, bundleName: String) -> (apiType: Int, apiVersion: Int)? {
        func firstInt(after marker: String) -> Int? {
            guard let range = script.range(of: marker) else { return nil }
            let digits = script[range.upperBound...].prefix { $0.isNumber }
            return Int(digits)
        }
        guard let version = firstInt(after: "apiVersion:") else { return nil }
        if let literal = firstInt(after: "apiType:") {
            return (literal, version)
        }
        // apiType:"embed"===__ZaBUNDLENAME__?31:30
        guard let range = script.range(of: "apiType:") else { return nil }
        let tail = script[range.upperBound...]
        let numbers = tail.prefix(60).split { !$0.isNumber }.compactMap { Int($0) }
        guard numbers.count >= 2 else { return nil }
        return (bundleName.lowercased() == "embed" ? numbers[0] : numbers[1], version)
    }

    // MARK: - Bước 4: gửi text

    public func sendText(conversationID: String, isGroup: Bool, text: String) async throws -> String {
        guard !conversationID.isEmpty,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SGZaloTransportError.rejected("empty-send")
        }
        try assertProxyGate()
        let (key, url): (String?, URL?) = {
            lock.lock(); defer { lock.unlock() }
            return (secretKey, session.sendTextURL(isGroup: isGroup))
        }()
        guard let key, let url else { throw SGZaloTransportError.notConnected }
        let clientID = Int64(nowProvider().timeIntervalSince1970 * 1000)
        var params: [String: Any] = [
            "message": text, "clientId": clientID, "ttl": 0,
        ]
        if isGroup {
            params["grid"] = conversationID
            params["visibility"] = 0
        } else {
            params["toid"] = conversationID
            params["imei"] = session.imei
        }
        let paramsData = try JSONSerialization.data(withJSONObject: params)
        let encrypted = try crypto.encryptParams(paramsData, secretKeyBase64: key)
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.httpBody = Data(Self.formEncode([("params", encrypted)]).utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("https://chat.zalo.me", forHTTPHeaderField: "Origin")
        request.setValue("https://chat.zalo.me/", forHTTPHeaderField: "Referer")
        let response: SGZaloHTTPResponse
        do {
            response = try await perform(request)
        } catch let error as SGZaloTransportError {
            // notConnected (proxy gate/client thiếu) chắc chắn CHƯA gửi:
            // phải giữ nguyên để hàng đợi retry backoff và không tính
            // circuit. Trước đây nó bị đổi thành ambiguous: job sang
            // unknown vĩnh viễn + đếm lỗi circuit oan khi proxy rớt.
            switch error {
            case .notConnected, .sessionExpired, .rejected:
                throw error
            case .ambiguous:
                throw error
            }
        }
        guard (200..<300).contains(response.statusCode) else {
            throw SGZaloTransportError.ambiguous("send-http-\(response.statusCode)")
        }
        guard let json = Self.jsonObject(response.data) else {
            throw SGZaloTransportError.ambiguous("send-bad-json")
        }
        if let errorCode = Self.intValue(json["error_code"]), errorCode != 0 {
            throw SGZaloTransportError.rejected(
                "zalo-\(errorCode):\(Self.stringValue(json["error_message"]) ?? "")")
        }
        guard let dataString = Self.stringValue(json["data"]) else {
            throw SGZaloTransportError.ambiguous("send-no-data")
        }
        let decrypted: Data
        do {
            decrypted = try crypto.decryptResponse(dataString, secretKeyBase64: key)
        } catch {
            throw SGZaloTransportError.ambiguous("send-decrypt-failed")
        }
        guard let inner = Self.jsonObject(decrypted) else {
            throw SGZaloTransportError.ambiguous("send-inner-bad-json")
        }
        if let errorCode = Self.intValue(inner["error_code"]), errorCode != 0 {
            throw SGZaloTransportError.rejected(
                "zalo-\(errorCode):\(Self.stringValue(inner["error_message"]) ?? "")")
        }
        let data = (inner["data"] as? [String: Any]) ?? inner
        // Không có msgId thì không chứng minh được đã gửi: ambiguous,
        // không tự chế id từ clientId rồi báo succeeded.
        guard let msgID = Self.stringValue(data["msgId"])
            ?? Self.stringValue(data["id"])
            ?? Self.stringValue(data["messageId"]), !msgID.isEmpty else {
            throw SGZaloTransportError.ambiguous("send-no-msg-id")
        }
        return msgID
    }

    // MARK: - Listener

    /// Bắt đầu nghe tin. Một nick một listener: registry dừng listener cũ
    /// cùng nick trước khi mở cái mới, tránh bị server đá trùng kết nối.
    public func startListening(
        onEvent: @escaping @Sendable (SGZaloListenerEvent) -> Void
    ) throws {
        try assertProxyGate()
        guard let webSocketClient else { throw SGZaloTransportError.notConnected }
        lock.lock()
        let urls = session.webSocketURLs
        let settings = socketSettings
        let uid = remoteAccountID ?? ""
        lock.unlock()
        guard !urls.isEmpty else { throw SGZaloTransportError.notConnected }
        let newListener = SGZaloWebListener(
            account: session.account, urls: urls, settings: settings,
            userAgent: session.userAgent, apiType: session.apiType,
            apiVersion: session.apiVersion, selfUID: uid,
            cookieHeaderProvider: { [cookieJar, nowProvider] in
                cookieJar.cookieHeader(
                    for: URL(string: "https://chat.zalo.me")!, now: nowProvider())
            },
            proxyGate: proxyGate, webSocketClient: webSocketClient,
            crypto: crypto, onEvent: { [uploadRegistry] event in
                // Control file_done mở khoá upload file/video đang
                // chờ; sự kiện vẫn chuyển nguyên cho tầng trên.
                if case .control(let payload) = event {
                    uploadRegistry.handleControlPayload(payload)
                }
                onEvent(event)
            })
        lock.lock(); listener?.stop(); listener = newListener; lock.unlock()
        SGZaloListenerRegistry.shared.register(newListener, for: session.account)
        newListener.start()
    }

    public func stopListening() {
        lock.lock(); let current = listener; listener = nil; lock.unlock()
        current?.stop()
        SGZaloListenerRegistry.shared.unregister(account: session.account, listener: current)
    }

    public func logout() {
        stopListening()
        cookieJar.clear()
        lock.lock()
        secretKey = nil; remoteAccountID = nil; qrCode = nil; qrScanned = false
        session.serviceMap = [:]; session.webSocketURLs = []
        shareFileSettings = nil
        lock.unlock()
        secretStore?.deleteZaloSecret(forRef: session.cookieRef)
        secretStore?.deleteZaloSecret(forRef: secretKeyRef)
        secretStore?.deleteZaloSecret(forRef: metadataRef)
    }

    // MARK: - Persist Keychain qua secret store

    private func restorePersistedState() {
        guard let secretStore else { return }
        if let data = try? secretStore.zaloSecret(forRef: session.cookieRef),
           let records = try? SGZaloCookieJar.deserialize(data) {
            cookieJar.replaceAll(records)
        }
        if let data = try? secretStore.zaloSecret(forRef: secretKeyRef) {
            secretKey = String(data: data, encoding: .utf8)
        }
        if let data = try? secretStore.zaloSecret(forRef: metadataRef),
           let metadata = try? JSONDecoder().decode(SessionMetadata.self, from: data) {
            session.imei = metadata.imei
            session.userAgent = metadata.userAgent
            session.apiType = metadata.apiType
            session.apiVersion = metadata.apiVersion
            session.serviceMap = metadata.serviceMap
            session.webSocketURLs = metadata.webSocketURLs
            remoteAccountID = metadata.remoteAccountID
            displayName = metadata.displayName
            socketSettings = metadata.socketSettings
            shareFileSettings = metadata.shareFileSettings
        }
    }

    private func persistCookies() {
        guard let secretStore, let data = try? cookieJar.serialized() else { return }
        try? secretStore.setZaloSecret(data, forRef: session.cookieRef)
    }

    private func persistAll() {
        persistCookies()
        guard let secretStore else { return }
        lock.lock()
        let key = secretKey
        let metadata = SessionMetadata(
            imei: session.imei, userAgent: session.userAgent,
            apiType: session.apiType, apiVersion: session.apiVersion,
            remoteAccountID: remoteAccountID, displayName: displayName,
            serviceMap: session.serviceMap, webSocketURLs: session.webSocketURLs,
            socketSettings: socketSettings, shareFileSettings: shareFileSettings)
        lock.unlock()
        if let key { try? secretStore.setZaloSecret(Data(key.utf8), forRef: secretKeyRef) }
        if let data = try? JSONEncoder().encode(metadata) {
            try? secretStore.setZaloSecret(data, forRef: metadataRef)
        }
    }
}
