import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SGBusinessCore

/// Một nick một listener: đăng ký listener mới thì dừng listener cũ
/// cùng nick, tránh hai kết nối giành phiên (server đá cmd 3000).
public final class SGZaloListenerRegistry: @unchecked Sendable {
    public static let shared = SGZaloListenerRegistry()
    private var listeners: [SGAccountKey: SGZaloWebListener] = [:]
    private let lock = NSLock()
    public init() {}

    public func register(_ listener: SGZaloWebListener, for account: SGAccountKey) {
        lock.lock()
        let old = listeners[account]
        listeners[account] = listener
        lock.unlock()
        if old !== listener { old?.stop() }
    }

    public func unregister(account: SGAccountKey, listener: SGZaloWebListener?) {
        lock.lock(); defer { lock.unlock() }
        if listeners[account] === listener { listeners.removeValue(forKey: account) }
    }
}

/// WebSocket listener Zalo Web (listen.js): khung 4 byte, cipherKey
/// cmd 1/1, ping cmd 2/1 theo settings, reconnect chỉ theo
/// close_and_retry_codes + lịch retries, xoay endpoint theo
/// rotate_error_codes. Mọi lần connect/ping đều qua proxyGate.
public final class SGZaloWebListener: @unchecked Sendable {
    public let account: SGAccountKey
    private let urls: [String]
    private let settings: SGZaloSocketSettings
    private let userAgent: String
    private let apiType: Int
    private let apiVersion: Int
    private let selfUID: String
    private let cookieHeaderProvider: @Sendable () -> String?
    private let proxyGate: @Sendable () throws -> Void
    private let webSocketClient: any SGZaloWebSocketClient
    private let crypto: any SGZaloCrypto
    private let onEvent: @Sendable (SGZaloListenerEvent) -> Void
    private let sleepMs: @Sendable (Int) async -> Void
    private let nowProvider: @Sendable () -> Date

    private let lock = NSLock()
    private func withLock<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
    private var connection: (any SGZaloWebSocketConnection)?
    private var runTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var cipherKey: String?
    private var stopped = false
    private var runGeneration: UInt64 = 0
    private var endpointIndex = 0
    private var retryCounts: [Int: Int] = [:]

    public init(
        account: SGAccountKey, urls: [String], settings: SGZaloSocketSettings,
        userAgent: String, apiType: Int, apiVersion: Int, selfUID: String,
        cookieHeaderProvider: @escaping @Sendable () -> String?,
        proxyGate: @escaping @Sendable () throws -> Void,
        webSocketClient: any SGZaloWebSocketClient,
        crypto: any SGZaloCrypto = SGZaloWebCrypto(),
        sleepMs: @escaping @Sendable (Int) async -> Void = {
            try? await Task.sleep(nanoseconds: UInt64(max(0, $0)) * 1_000_000)
        },
        nowProvider: @escaping @Sendable () -> Date = { Date() },
        onEvent: @escaping @Sendable (SGZaloListenerEvent) -> Void
    ) {
        self.account = account; self.urls = urls; self.settings = settings
        self.userAgent = userAgent; self.apiType = apiType; self.apiVersion = apiVersion
        self.selfUID = selfUID; self.cookieHeaderProvider = cookieHeaderProvider
        self.proxyGate = proxyGate; self.webSocketClient = webSocketClient
        self.crypto = crypto; self.sleepMs = sleepMs; self.nowProvider = nowProvider
        self.onEvent = onEvent
    }

    public func start() {
        lock.lock()
        guard runTask == nil else { lock.unlock(); return }
        stopped = false
        runGeneration &+= 1
        let generation = runGeneration
        runTask = Task { [weak self] in
            await self?.runLoop()
            // Loop tự kết thúc (proxy lỗi/hết retry): nhả runTask để
            // start() lại được, nhưng không xoá task của lần start sau.
            self?.withLock {
                if self?.runGeneration == generation { self?.runTask = nil }
            }
        }
        lock.unlock()
    }

    public func stop() {
        lock.lock()
        stopped = true
        let current = connection; connection = nil
        let task = runTask; runTask = nil
        let ping = pingTask; pingTask = nil
        cipherKey = nil
        lock.unlock()
        ping?.cancel(); task?.cancel()
        current?.close(code: 1000)
    }

    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    private func runLoop() async {
        while !isStopped {
            do {
                try proxyGate()
            } catch {
                // Proxy lỗi: dừng hẳn, không reconnect bằng IP thật.
                onEvent(.disconnected(code: -1, willRetry: false))
                return
            }
            let index: Int = withLock { endpointIndex }
            guard index < urls.count,
                  let url = SGZaloWebEndpoint.apiURL(
                    urls[index], apiType: apiType, apiVersion: apiVersion,
                    extra: ["t": String(Int64(nowProvider().timeIntervalSince1970 * 1000))]) else {
                onEvent(.error("bad-ws-url"))
                return
            }
            var request = URLRequest(url: url)
            request.setValue("https://chat.zalo.me", forHTTPHeaderField: "Origin")
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            if let cookie = cookieHeaderProvider() {
                request.setValue(cookie, forHTTPHeaderField: "Cookie")
            }
            let conn: any SGZaloWebSocketConnection
            do {
                conn = try webSocketClient.connect(request)
            } catch {
                onEvent(.error("ws-connect:\(type(of: error))"))
                return
            }
            withLock { connection = conn; cipherKey = nil }
            onEvent(.connected)
            var closeCode = 1006
            do {
                while !isStopped {
                    let frame = try await conn.receive()
                    if frame.isEmpty { continue }
                    if try await handleFrame(frame, connection: conn) {
                        closeCode = 3000
                        break
                    }
                }
                if isStopped { return }
            } catch let close as SGZaloWSClose {
                closeCode = close.code
            } catch {
                if isStopped || Task.isCancelled { return }
                closeCode = 1006
            }
            let ping: Task<Void, Never>? = withLock {
                if connection != nil { connection = nil }
                let ping = pingTask; pingTask = nil
                cipherKey = nil
                return ping
            }
            ping?.cancel()
            conn.close(code: closeCode == 3000 ? 3000 : 1000)
            if closeCode == 3000 {
                // Trùng kết nối: đóng ngay, không giành phiên lại.
                onEvent(.duplicateConnection)
                onEvent(.disconnected(code: 3000, willRetry: false))
                return
            }
            let attempt: Int = {
                return withLock {
                    let next = (retryCounts[closeCode] ?? 0) + 1
                    retryCounts[closeCode] = next
                    return next
                }
            }()
            guard let delay = settings.retryDelayMs(code: closeCode, attempt: attempt) else {
                onEvent(.disconnected(code: closeCode, willRetry: false))
                return
            }
            if settings.rotateErrorCodes.contains(closeCode) {
                withLock {
                    if endpointIndex < urls.count - 1 { endpointIndex += 1 }
                }
            }
            onEvent(.disconnected(code: closeCode, willRetry: true))
            await sleepMs(delay)
        }
    }

    /// Trả true nếu phải đóng vì trùng kết nối.
    private func handleFrame(
        _ frame: Data, connection: any SGZaloWebSocketConnection
    ) async throws -> Bool {
        guard let decoded = SGZaloWSFrame.decodeHeader(frame) else { return false }
        let kind = SGZaloWSFrame.eventKind(cmd: decoded.cmd, subCmd: decoded.subCmd)
        if kind == .duplicateConnection { return true }
        guard let parsed = SGZaloWebTransport.jsonObject(decoded.payload) else { return false }
        if kind == .cipherKey {
            if let key = SGZaloWebTransport.stringValue(parsed["key"]), !key.isEmpty {
                // Kết nối khoẻ thật: reset bộ đếm retry, nếu không
                // retry tích luỹ cả đời listener rồi hết quyền reconnect.
                withLock { cipherKey = key; retryCounts = [:] }
                onEvent(.cipherKeyReceived)
                startPing(connection: connection)
            }
            return false
        }
        guard decoded.version == 1 else { return false }
        let payload: Data
        do {
            payload = try decodeEventPayload(parsed)
        } catch {
            onEvent(.error("event-decode:\(type(of: error))"))
            return false
        }
        switch kind {
        case .userMessage, .oldUserMessages:
            emitMessages(payload: payload, key: "msgs", isGroup: false)
        case .groupMessage, .oldGroupMessages:
            emitMessages(payload: payload, key: "groupMsgs", isGroup: true)
        case .typing:
            emitTyping(payload: payload)
        case .reaction, .oldReactions:
            onEvent(.reaction(payload: payload))
        case .control:
            onEvent(.control(payload: payload))
        case .userDeliveredSeen:
            onEvent(.deliveredSeen(payload: payload, isGroup: false))
        case .groupDeliveredSeen:
            onEvent(.deliveredSeen(payload: payload, isGroup: true))
        case .cipherKey, .duplicateConnection, .unknown:
            break
        }
        return false
    }

    private func decodeEventPayload(_ parsed: [String: Any]) throws -> Data {
        guard let data = parsed["data"] as? String,
              let encrypt = SGZaloWebTransport.intValue(parsed["encrypt"]) else {
            // Payload không bọc encrypt: dùng nguyên JSON đã nhận.
            return try JSONSerialization.data(withJSONObject: parsed)
        }
        let key: String? = withLock { cipherKey }
        let decrypted = try crypto.decryptEvent(
            data: data, encryptType: encrypt, cipherKeyBase64: key)
        // decodeEventData trả object có trường data chứa nội dung thật.
        if let object = SGZaloWebTransport.jsonObject(decrypted),
           let inner = object["data"] {
            return try JSONSerialization.data(withJSONObject: inner)
        }
        return decrypted
    }

    private func emitMessages(payload: Data, key: String, isGroup: Bool) {
        guard let object = SGZaloWebTransport.jsonObject(payload),
              let messages = object[key] as? [[String: Any]] else { return }
        for message in messages {
            guard let raw = Self.rawMessage(
                from: message, isGroup: isGroup, selfUID: selfUID) else { continue }
            let isUndo = (message["content"] as? [String: Any])?["deleteMsg"] != nil
            onEvent(isUndo ? .undo(raw) : .message(raw))
        }
    }

    static func rawMessage(
        from message: [String: Any], isGroup: Bool, selfUID: String
    ) -> SGZaloRawMessage? {
        let uidFrom = SGZaloWebTransport.stringValue(message["uidFrom"]) ?? ""
        let idTo = SGZaloWebTransport.stringValue(message["idTo"]) ?? ""
        let isSelf = uidFrom == "0"
        let conversationID = isGroup ? idTo : (isSelf ? idTo : uidFrom)
        let messageID = SGZaloWebTransport.stringValue(message["msgId"])
            ?? SGZaloWebTransport.stringValue(message["cliMsgId"]) ?? ""
        guard !messageID.isEmpty, !conversationID.isEmpty else { return nil }
        let text: String
        if let content = message["content"] as? String {
            text = content
        } else if let content = message["content"] as? [String: Any] {
            text = SGZaloWebTransport.stringValue(content["title"])
                ?? SGZaloWebTransport.stringValue(content["msg"])
                ?? "[\(SGZaloWebTransport.stringValue(message["msgType"]) ?? "attachment")]"
        } else {
            text = ""
        }
        let tsRaw = SGZaloWebTransport.intValue(message["ts"]) ?? 0
        let timestamp = tsRaw > 10_000_000_000
            ? Date(timeIntervalSince1970: TimeInterval(tsRaw) / 1000)
            : Date(timeIntervalSince1970: TimeInterval(tsRaw))
        return SGZaloRawMessage(
            messageID: messageID, conversationID: conversationID,
            senderID: isSelf ? selfUID : uidFrom,
            senderName: SGZaloWebTransport.stringValue(message["dName"]) ?? "",
            conversationTitle: isGroup
                ? SGZaloWebTransport.stringValue(message["groupName"]) : nil,
            text: text, timestamp: timestamp, isGroup: isGroup, isFromSelf: isSelf,
            cliMessageID: SGZaloWebTransport.stringValue(message["cliMsgId"]),
            msgType: SGZaloWebTransport.stringValue(message["msgType"]),
            receiptST: SGZaloWebTransport.intValue(message["st"]),
            receiptAT: SGZaloWebTransport.intValue(message["at"]),
            receiptCMD: SGZaloWebTransport.intValue(message["cmd"]),
            rawTimestampMs: SGZaloWebTransport.intValue(message["ts"]).map(Int64.init))
    }

    private func emitTyping(payload: Data) {
        guard let object = SGZaloWebTransport.jsonObject(payload),
              let actions = object["actions"] as? [[String: Any]] else { return }
        for action in actions where (action["act_type"] as? String) == "typing" {
            let isGroup = (action["act"] as? String) == "gtyping"
            var conversationID = ""
            if let dataString = action["data"] as? String,
               let data = SGZaloWebTransport.jsonObject(Data("{\(dataString)}".utf8)) {
                conversationID = SGZaloWebTransport.stringValue(data["uid"])
                    ?? SGZaloWebTransport.stringValue(data["grid"]) ?? ""
            }
            onEvent(.typing(conversationID: conversationID, isGroup: isGroup))
        }
    }

    private func startPing(connection: any SGZaloWebSocketConnection) {
        lock.lock()
        pingTask?.cancel()
        let interval = max(1_000, settings.pingIntervalMs)
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, !self.isStopped else { return }
                do { try self.proxyGate() } catch {
                    self.stop()
                    return
                }
                let payload = Data(
                    "{\"eventId\":\(Int64(self.nowProvider().timeIntervalSince1970 * 1000))}".utf8)
                let frame = SGZaloWSFrame.encode(cmd: 2, subCmd: 1, payloadJSON: payload)
                do { try await connection.send(frame) } catch { return }
                await self.sleepMs(interval)
            }
        }
        lock.unlock()
    }
}
