import Foundation
import SGBusinessCore

/// Loại proxy hỗ trợ. HTTP/SOCKS5 cho Zalo/Facebook, SOCKS5/MTProto cho Telegram.
public enum SGProxyKind: String, Codable, CaseIterable, Sendable {
    case http
    case socks5
    case mtproto
}

/// Hồ sơ proxy. Mật khẩu KHÔNG lưu ở đây: chỉ giữ `secretRef` trỏ vào Keychain
/// (xem docs/swiftgram-muse/04-data-and-security.md).
public struct SGProxyProfile: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var name: String
    public var kind: SGProxyKind
    public var host: String
    public var port: Int
    public var username: String?
    /// Khoá tham chiếu bí mật trong Keychain, không phải mật khẩu thật.
    public var secretRef: String?
    public var countryCode: String?

    public init(
        id: String = UUID().uuidString,
        name: String,
        kind: SGProxyKind,
        host: String,
        port: Int,
        username: String? = nil,
        secretRef: String? = nil,
        countryCode: String? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.host = host
        self.port = port
        self.username = username
        self.secretRef = secretRef
        self.countryCode = countryCode
    }

    public var isValid: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty && (1...65535).contains(port)
    }
}

public enum SGProxyHealthStatus: String, Codable, Sendable {
    case unknown
    case healthy
    case failed
}

public struct SGProxyHealth: Codable, Sendable, Equatable {
    public var status: SGProxyHealthStatus
    public var exitIP: String?
    public var latencyMs: Int?
    public var checkedAt: Date?
    public var lastError: String?

    public init(
        status: SGProxyHealthStatus = .unknown,
        exitIP: String? = nil,
        latencyMs: Int? = nil,
        checkedAt: Date? = nil,
        lastError: String? = nil
    ) {
        self.status = status
        self.exitIP = exitIP
        self.latencyMs = latencyMs
        self.checkedAt = checkedAt
        self.lastError = lastError
    }
}

public struct SGProxyProbeResult: Sendable, Equatable {
    public var exitIP: String?
    public var latencyMs: Int

    public init(exitIP: String? = nil, latencyMs: Int) {
        self.exitIP = exitIP
        self.latencyMs = latencyMs
    }
}

/// Lớp mạng thật (URLSession gắn proxy / kiểm tra IP thoát) nối ở tầng app.
/// Module này không tự mở kết nối để test được trên Linux.
public protocol SGProxyTransport: Sendable {
    func probe(profile: SGProxyProfile) async throws -> SGProxyProbeResult
}

public enum SGProxyError: Error, Equatable, Sendable {
    case invalidProfile
    case profileNotFound(String)
    /// Fail-closed: proxy lỗi/chưa kiểm tra thì nick không được chạy.
    case proxyNotHealthy(account: SGAccountKey)
    case proxyRequired(account: SGAccountKey)
}

/// Quản lý gắn proxy theo tài khoản.
///
/// Quy tắc cứng theo kế hoạch:
/// - Một nick gắn ổn định với một proxy, không có API xoay IP.
/// - Proxy lỗi hoặc chưa kiểm tra sức khoẻ thì nick dừng (fail-closed),
///   tuyệt đối không fallback chạy bằng IP thật.
/// - Đổi proxy cho nick phải là thao tác rõ ràng của người dùng (`assign`),
///   sau đó phải kiểm tra sức khoẻ lại mới được chạy.
public final class SGProxyManager: @unchecked Sendable {
    private let lock = NSLock()
    private var profilesByID: [String: SGProxyProfile] = [:]
    private var healthByID: [String: SGProxyHealth] = [:]
    private var assignment: [SGAccountKey: String] = [:]

    public init() {}

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    // MARK: - Hồ sơ

    public func upsert(_ profile: SGProxyProfile) throws {
        guard profile.isValid else { throw SGProxyError.invalidProfile }
        lock.lock(); defer { lock.unlock() }
        let previous = profilesByID[profile.id]
        profilesByID[profile.id] = profile
        if previous == nil || previous != profile {
            // Đổi host/port/username/secret là proxy khác: phải kiểm tra lại.
            healthByID[profile.id] = SGProxyHealth()
        }
    }

    public func removeProfile(id: String) {
        lock.lock(); defer { lock.unlock() }
        profilesByID.removeValue(forKey: id)
        healthByID.removeValue(forKey: id)
        assignment = assignment.filter { $0.value != id }
    }

    public var profiles: [SGProxyProfile] {
        lock.lock(); defer { lock.unlock() }
        return profilesByID.values.sorted { $0.name < $1.name }
    }

    public func profile(id: String) -> SGProxyProfile? {
        lock.lock(); defer { lock.unlock() }
        return profilesByID[id]
    }

    public func health(id: String) -> SGProxyHealth {
        lock.lock(); defer { lock.unlock() }
        return healthByID[id] ?? SGProxyHealth()
    }

    // MARK: - Gắn theo tài khoản

    /// Gắn proxy cho một nick. Gắn lại proxy khác sẽ đặt sức khoẻ về `unknown`
    /// cho tới khi kiểm tra lại, nên nick tạm dừng trong lúc chờ kiểm tra.
    public func assign(profileID: String, to account: SGAccountKey) throws {
        lock.lock(); defer { lock.unlock() }
        guard profilesByID[profileID] != nil else {
            throw SGProxyError.profileNotFound(profileID)
        }
        if assignment[account] != profileID {
            assignment[account] = profileID
            healthByID[profileID] = SGProxyHealth()
        }
    }

    public func unassign(account: SGAccountKey) {
        lock.lock(); defer { lock.unlock() }
        assignment.removeValue(forKey: account)
    }

    public func profile(for account: SGAccountKey) -> SGProxyProfile? {
        lock.lock(); defer { lock.unlock() }
        guard let id = assignment[account] else { return nil }
        return profilesByID[id]
    }

    /// Nick có được phép chạy/gửi không.
    /// - Có gắn proxy: chỉ chạy khi proxy `healthy`.
    /// - Không gắn proxy: chỉ chạy khi nick không bắt buộc proxy.
    public var healthTTL: TimeInterval = 15 * 60

    public func canRun(account: SGAccountKey, requiresProxy: Bool, now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let id = assignment[account] else {
            return !requiresProxy
        }
        guard let health = healthByID[id], health.status == .healthy,
              let checkedAt = health.checkedAt else { return false }
        return now.timeIntervalSince(checkedAt) < healthTTL
    }

    /// Ném lỗi rõ ràng thay vì âm thầm chạy tiếp (fail-closed).
    public func assertCanRun(account: SGAccountKey, requiresProxy: Bool) throws {
        lock.lock()
        let assignedID = assignment[account]
        let health = assignedID.flatMap { healthByID[$0] }
        let status = health?.status
        let fresh = health?.checkedAt.map { Date().timeIntervalSince($0) < healthTTL } ?? false
        lock.unlock()
        guard let _ = assignedID else {
            if requiresProxy { throw SGProxyError.proxyRequired(account: account) }
            return
        }
        if status != .healthy || !fresh {
            throw SGProxyError.proxyNotHealthy(account: account)
        }
    }

    // MARK: - Kiểm tra sức khoẻ

    @discardableResult
    public func checkHealth(profileID: String, transport: SGProxyTransport, now: Date = Date()) async -> SGProxyHealth {
        let profile: SGProxyProfile? = withLock { profilesByID[profileID] }
        guard let profile else {
            return SGProxyHealth(status: .failed, checkedAt: now, lastError: "profile-not-found")
        }
        do {
            let result = try await transport.probe(profile: profile)
            let health = SGProxyHealth(
                status: .healthy,
                exitIP: result.exitIP,
                latencyMs: result.latencyMs,
                checkedAt: now,
                lastError: nil
            )
            withLock { healthByID[profileID] = health }
            return health
        } catch {
            let health = SGProxyHealth(
                status: .failed,
                checkedAt: now,
                lastError: String(describing: error)
            )
            withLock { healthByID[profileID] = health }
            return health
        }
    }

    /// Đánh dấu proxy lỗi từ lỗi mạng thực tế khi gửi tin, để nick dừng ngay.
    public func markFailed(profileID: String, error: String, now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        healthByID[profileID] = SGProxyHealth(status: .failed, checkedAt: now, lastError: error)
    }
}
