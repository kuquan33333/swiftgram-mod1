import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Kho bí mật theo tham chiếu. Tầng app bọc Keychain; test dùng bản bộ nhớ.
/// Cookie/secretKey/session metadata của từng nick chỉ đi qua kho này.
public protocol SGZaloSecretStore: Sendable {
    func zaloSecret(forRef ref: String) throws -> Data?
    func setZaloSecret(_ data: Data, forRef ref: String) throws
    func deleteZaloSecret(forRef ref: String)
}

public final class SGZaloInMemorySecretStore: SGZaloSecretStore, @unchecked Sendable {
    private var values: [String: Data] = [:]
    private let lock = NSLock()
    public init() {}
    public func zaloSecret(forRef ref: String) throws -> Data? {
        lock.lock(); defer { lock.unlock() }; return values[ref]
    }
    public func setZaloSecret(_ data: Data, forRef ref: String) throws {
        lock.lock(); defer { lock.unlock() }; values[ref] = data
    }
    public func deleteZaloSecret(forRef ref: String) {
        lock.lock(); defer { lock.unlock() }; values.removeValue(forKey: ref)
    }
}

public struct SGZaloCookieRecord: Codable, Sendable, Equatable {
    public var name: String
    public var value: String
    public var domain: String
    public var path: String
    public var expiresAt: Date?
    public var isSecure: Bool
    public var isHTTPOnly: Bool

    public init(name: String, value: String, domain: String, path: String = "/",
                expiresAt: Date? = nil, isSecure: Bool = false, isHTTPOnly: Bool = false) {
        self.name = name; self.value = value; self.domain = domain; self.path = path
        self.expiresAt = expiresAt; self.isSecure = isSecure; self.isHTTPOnly = isHTTPOnly
    }
}

/// Cookie jar riêng từng nick, không dùng HTTPCookieStorage.shared.
/// Serialize JSON để cất Keychain qua SGZaloSecretStore.
public final class SGZaloCookieJar: @unchecked Sendable {
    private var records: [SGZaloCookieRecord] = []
    private let lock = NSLock()

    public init(records: [SGZaloCookieRecord] = []) { self.records = records }

    public var allRecords: [SGZaloCookieRecord] {
        lock.lock(); defer { lock.unlock() }; return records
    }

    public func replaceAll(_ newRecords: [SGZaloCookieRecord]) {
        lock.lock(); defer { lock.unlock() }; records = newRecords
    }

    public func clear() { replaceAll([]) }

    /// Nhận Set-Cookie từ response/redirect. Parse bằng HTTPCookie để
    /// không vỡ cookie có Expires chứa dấu phẩy (zpsid/zpw_sek).
    public func capture(setCookieHeaders: [String], responseURL: URL, now: Date = Date()) {
        guard !setCookieHeaders.isEmpty else { return }
        var parsed: [HTTPCookie] = []
        for header in setCookieHeaders {
            parsed += HTTPCookie.cookies(
                withResponseHeaderFields: ["Set-Cookie": header], for: responseURL)
        }
        lock.lock(); defer { lock.unlock() }
        for cookie in parsed {
            let domain = cookie.domain.hasPrefix(".")
                ? String(cookie.domain.dropFirst()) : cookie.domain
            let record = SGZaloCookieRecord(
                name: cookie.name, value: cookie.value, domain: domain,
                path: cookie.path.isEmpty ? "/" : cookie.path,
                expiresAt: cookie.expiresDate, isSecure: cookie.isSecure,
                isHTTPOnly: cookie.isHTTPOnly)
            records.removeAll {
                $0.name == record.name && $0.domain == record.domain && $0.path == record.path
            }
            if let expires = record.expiresAt, expires <= now { continue }
            if record.value.isEmpty, record.expiresAt != nil { continue }
            records.append(record)
        }
    }

    public func cookieHeader(for url: URL, now: Date = Date()) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        let isSecureScheme = ["https", "wss"].contains(url.scheme?.lowercased() ?? "")
        lock.lock(); defer { lock.unlock() }
        let matching = records.filter { record in
            let domain = record.domain.lowercased()
            let domainOK = host == domain || host.hasSuffix("." + domain)
            // Path-match RFC 6265: "/api" không khớp "/apix".
            let pathOK = url.path.isEmpty || record.path == "/"
                || url.path == record.path
                || (url.path.hasPrefix(record.path)
                    && (record.path.hasSuffix("/")
                        || url.path.dropFirst(record.path.count).first == "/"))
            let expiryOK = record.expiresAt.map { $0 > now } ?? true
            return domainOK && pathOK && expiryOK && (!record.isSecure || isSecureScheme)
        }
        guard !matching.isEmpty else { return nil }
        return matching.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    public func serialized() throws -> Data {
        try JSONEncoder().encode(allRecords)
    }

    public static func deserialize(_ data: Data) throws -> [SGZaloCookieRecord] {
        try JSONDecoder().decode([SGZaloCookieRecord].self, from: data)
    }
}

public struct SGZaloHTTPResponse: Sendable {
    public var data: Data
    public var statusCode: Int
    public var headers: [String: String]
    public var capturedSetCookies: [String]
    public var finalURL: URL?

    public init(data: Data, statusCode: Int, headers: [String: String] = [:],
                capturedSetCookies: [String] = [], finalURL: URL? = nil) {
        self.data = data; self.statusCode = statusCode; self.headers = headers
        self.capturedSetCookies = capturedSetCookies; self.finalURL = finalURL
    }
}

/// Lớp HTTP trừu tượng để mock test và để tầng app ép URLSession gắn proxy.
/// Không có implementation mặc định dùng URLSession.shared.
public protocol SGZaloHTTPClient: Sendable {
    func perform(_ request: URLRequest, followRedirects: Bool) async throws -> SGZaloHTTPResponse
}

public struct SGZaloWSClose: Error, Equatable, Sendable {
    public var code: Int
    public var reason: String
    public init(code: Int, reason: String = "") { self.code = code; self.reason = reason }
}

public protocol SGZaloWebSocketConnection: Sendable {
    func send(_ data: Data) async throws
    func receive() async throws -> Data
    func close(code: Int)
}

public protocol SGZaloWebSocketClient: Sendable {
    func connect(_ request: URLRequest) throws -> any SGZaloWebSocketConnection
}

/// URLSession thật: configuration do tầng app cấp (đã gắn proxy của nick).
/// Mỗi request một session riêng + delegate bắt cookie ở redirect và
/// chặn redirect khi followRedirects=false (checksession).
public struct SGZaloURLSessionClient: SGZaloHTTPClient, SGZaloWebSocketClient {
    public typealias ConfigurationProvider = @Sendable () throws -> URLSessionConfiguration
    private let configurationProvider: ConfigurationProvider

    public init(configurationProvider: @escaping ConfigurationProvider) {
        self.configurationProvider = configurationProvider
    }

    private final class RedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let followRedirects: Bool
        private(set) var capturedSetCookies: [String] = []
        private let lock = NSLock()
        init(followRedirects: Bool) { self.followRedirects = followRedirects }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            if let header = response.value(forHTTPHeaderField: "Set-Cookie") {
                lock.lock(); capturedSetCookies.append(header); lock.unlock()
            }
            completionHandler(followRedirects ? request : nil)
        }
    }

    public func perform(_ request: URLRequest, followRedirects: Bool) async throws -> SGZaloHTTPResponse {
        let configuration = try configurationProvider()
        // Cookie do SGZaloCookieJar quản lý thủ công theo nick.
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        let delegate = RedirectDelegate(followRedirects: followRedirects)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        var headers: [String: String] = [:]
        http?.allHeaderFields.forEach { key, value in
            headers[String(describing: key)] = String(describing: value)
        }
        var captured = delegate.capturedSetCookies
        if let final = http?.value(forHTTPHeaderField: "Set-Cookie") {
            captured.append(final)
        }
        return SGZaloHTTPResponse(
            data: data, statusCode: http?.statusCode ?? 0, headers: headers,
            capturedSetCookies: captured, finalURL: response.url)
    }

    public func connect(_ request: URLRequest) throws -> any SGZaloWebSocketConnection {
        let configuration = try configurationProvider()
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        let task = session.webSocketTask(with: request)
        task.resume()
        return URLSessionConnection(session: session, task: task)
    }

    private final class URLSessionConnection: SGZaloWebSocketConnection, @unchecked Sendable {
        let session: URLSession
        let task: URLSessionWebSocketTask
        init(session: URLSession, task: URLSessionWebSocketTask) {
            self.session = session; self.task = task
        }
        func send(_ data: Data) async throws {
            try await task.send(.data(data))
        }
        func receive() async throws -> Data {
            do {
                switch try await task.receive() {
                case .data(let data): return data
                case .string(let text): return Data(text.utf8)
                @unknown default: return Data()
                }
            } catch {
                let code = task.closeCode.rawValue
                if code != 0 { throw SGZaloWSClose(code: code) }
                throw error
            }
        }
        func close(code: Int) {
            task.cancel(with: URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure,
                        reason: nil)
            session.invalidateAndCancel()
        }
    }
}

/// Cấu hình socket từ getServerInfo settings.features.socket.
public struct SGZaloSocketSettings: Codable, Sendable, Equatable {
    public var pingIntervalMs: Int
    public var closeAndRetryCodes: [Int]
    public var rotateErrorCodes: [Int]
    public var retries: [String: Retry]

    public struct Retry: Codable, Sendable, Equatable {
        public var timesMs: [Int]
        public var max: Int
        public init(timesMs: [Int], max: Int) { self.timesMs = timesMs; self.max = max }
    }

    public init(pingIntervalMs: Int = 30_000, closeAndRetryCodes: [Int] = [],
                rotateErrorCodes: [Int] = [], retries: [String: Retry] = [:]) {
        self.pingIntervalMs = pingIntervalMs
        self.closeAndRetryCodes = closeAndRetryCodes
        self.rotateErrorCodes = rotateErrorCodes
        self.retries = retries
    }

    /// Delay reconnect cho lần thử thứ `attempt` (1-based), nil nếu không retry.
    public func retryDelayMs(code: Int, attempt: Int) -> Int? {
        guard closeAndRetryCodes.contains(code),
              let retry = retries[String(code)], attempt >= 1, attempt <= retry.max,
              !retry.timesMs.isEmpty else { return nil }
        return max(0, retry.timesMs[min(attempt - 1, retry.timesMs.count - 1)])
    }
}

public enum SGZaloListenerEvent: Sendable {
    case connected
    case cipherKeyReceived
    case message(SGZaloRawMessage)
    case undo(SGZaloRawMessage)
    case typing(conversationID: String, isGroup: Bool)
    case reaction(payload: Data)
    case control(payload: Data)
    case deliveredSeen(payload: Data, isGroup: Bool)
    case duplicateConnection
    case disconnected(code: Int, willRetry: Bool)
    case error(String)
}
