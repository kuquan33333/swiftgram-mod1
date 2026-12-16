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
    /// IP thoát đã ghim sau lần probe healthy đầu tiên (hoặc do người dùng
    /// ghim rõ). Probe sau trả IP khác/thiếu IP thì fail-closed, không chạy
    /// tiếp bằng IP lạ. Xoá ghim là thao tác rõ ràng `resetPinnedExitIP`.
    public var pinnedExitIP: String?

    public init(
        id: String = UUID().uuidString,
        name: String,
        kind: SGProxyKind,
        host: String,
        port: Int,
        username: String? = nil,
        secretRef: String? = nil,
        countryCode: String? = nil,
        pinnedExitIP: String? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.host = host
        self.port = port
        self.username = username
        self.secretRef = secretRef
        self.countryCode = countryCode
        self.pinnedExitIP = pinnedExitIP
    }

    /// Trường ảnh hưởng đường mạng thật; đổi một trong các trường này là
    /// proxy khác, phải probe lại và ghim lại IP thoát.
    func sameConnection(as other: SGProxyProfile) -> Bool {
        kind == other.kind && host == other.host && port == other.port
            && username == other.username && secretRef == other.secretRef
    }

    public var isValid: Bool {
        // Host phải là hostname/IP trần: "http://1.2.3.4", "host:8080",
        // "user@host", host chứa khoảng trắng/path đều làm
        // connectionProxyDictionary sai lặng lẽ.
        let trimmed = host.trimmingCharacters(in: .whitespaces)
        guard trimmed == host, !host.isEmpty, host.count <= 253,
              (1...65535).contains(port) else { return false }
        if host.contains(":") {
            // IPv6 trần (không ngoặc vuông).
            return SGProxyProbeBuilder.isPlausibleIP(host)
        }
        return host.allSatisfy {
            $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_"
        } && !host.hasPrefix(".") && !host.hasSuffix(".")
            && !host.contains("..")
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
    /// Chặn xoá profile đang gắn cho nick: xoá lặng lẽ sẽ gỡ assignment và
    /// nick có thể chạy bằng IP thật. Phải unassign rõ ràng trước.
    case profileInUse(String)
    /// IP thoát khác IP đã ghim (hoặc probe không trả IP khi đã ghim).
    case exitIPMismatch(profileID: String)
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
    /// Thế hệ (generation) theo profile: tăng mỗi khi profile/assignment/
    /// health bị thay đổi hoặc một probe mới bắt đầu. Probe hoàn thành chỉ
    /// được ghi health khi thế hệ còn nguyên, nên kết quả cũ (probe trước
    /// khi sửa host, probe chậm hơn probe mới, probe trước markFailed)
    /// không ghi đè trạng thái mới.
    private var generationByID: [String: UInt64] = [:]
    /// Nơi persist profiles/assignments/health/pin qua restart. Tầng app
    /// truyền SQLite (bảng safety_state); nil thì chỉ giữ trong RAM.
    /// Snapshot không chứa mật khẩu proxy (chỉ secretRef trỏ Keychain).
    private let store: (any SGSafetyStateStore)?
    public let healthTTL: TimeInterval

    private static let snapshotKey = "proxy.manager.v1"

    private struct AssignmentRecord: Codable {
        var account: SGAccountKey
        var profileID: String
    }

    private struct Snapshot: Codable {
        var profiles: [SGProxyProfile] = []
        var health: [String: SGProxyHealth] = [:]
        var assignments: [AssignmentRecord] = []
        var generations: [String: UInt64] = [:]
    }

    public init(store: (any SGSafetyStateStore)? = nil, healthTTL: TimeInterval = 15 * 60) {
        self.store = store
        self.healthTTL = healthTTL
        restore()
    }

    private func restore() {
        guard let snapshot = store?.safetyValue(Snapshot.self, forKey: Self.snapshotKey) else { return }
        for profile in snapshot.profiles where profile.isValid {
            profilesByID[profile.id] = profile
        }
        for (id, health) in snapshot.health where profilesByID[id] != nil {
            healthByID[id] = health
        }
        for record in snapshot.assignments where profilesByID[record.profileID] != nil {
            assignment[record.account] = record.profileID
        }
        generationByID = snapshot.generations.filter { profilesByID[$0.key] != nil }
    }

    /// Ghi snapshot khi đang giữ lock. Store SQLite tự có serial queue riêng
    /// và không gọi ngược vào manager nên không deadlock.
    private func persistLocked() {
        guard let store else { return }
        let snapshot = Snapshot(
            profiles: profilesByID.values.sorted { $0.id < $1.id },
            health: healthByID,
            assignments: assignment
                .map { AssignmentRecord(account: $0.key, profileID: $0.value) }
                .sorted { $0.account.description < $1.account.description },
            generations: generationByID)
        store.setSafetyValue(snapshot, forKey: Self.snapshotKey)
    }

    private func bumpGenerationLocked(_ profileID: String) -> UInt64 {
        let next = (generationByID[profileID] ?? 0) &+ 1
        generationByID[profileID] = next
        return next
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    // MARK: - Hồ sơ

    public func upsert(_ profile: SGProxyProfile) throws {
        guard profile.isValid else { throw SGProxyError.invalidProfile }
        lock.lock(); defer { lock.unlock() }
        var incoming = profile
        if let previous = profilesByID[profile.id] {
            if previous.sameConnection(as: profile) {
                // Đổi tên/quốc gia không đổi đường mạng: giữ health + pin cũ
                // trừ khi người dùng ghim IP khác rõ ràng.
                if incoming.pinnedExitIP == nil {
                    incoming.pinnedExitIP = previous.pinnedExitIP
                }
                profilesByID[profile.id] = incoming
                if incoming.pinnedExitIP != previous.pinnedExitIP {
                    // Ghim IP khác: health cũ đo với IP thoát khác, giữ
                    // nguyên sẽ cho nick chạy dù IP thoát không khớp pin
                    // mới. Phải probe lại (fail-closed).
                    healthByID[profile.id] = SGProxyHealth()
                    _ = bumpGenerationLocked(profile.id)
                } else if healthByID[profile.id] == nil {
                    healthByID[profile.id] = SGProxyHealth()
                }
            } else {
                // Đổi host/port/username/secret là proxy khác: phải kiểm tra
                // lại, pin cũ không còn ý nghĩa, probe đang chạy bị huỷ hiệu lực.
                if incoming.pinnedExitIP == previous.pinnedExitIP {
                    incoming.pinnedExitIP = nil
                }
                profilesByID[profile.id] = incoming
                healthByID[profile.id] = SGProxyHealth()
                _ = bumpGenerationLocked(profile.id)
            }
        } else {
            profilesByID[profile.id] = incoming
            healthByID[profile.id] = SGProxyHealth()
        }
        persistLocked()
    }

    /// Xoá profile. Đang gắn cho nick thì ném `profileInUse` thay vì lặng lẽ
    /// gỡ assignment (nick có thể chạy IP thật). Unassign rõ ràng trước.
    public func removeProfile(id: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard profilesByID[id] != nil else { throw SGProxyError.profileNotFound(id) }
        guard !assignment.values.contains(id) else { throw SGProxyError.profileInUse(id) }
        profilesByID.removeValue(forKey: id)
        healthByID.removeValue(forKey: id)
        // Giữ thế hệ làm mộ bia: xoá hẳn rồi tạo lại profile cùng id +
        // probe mới có thể trùng số thế hệ với probe cũ đang bay, kết
        // quả cũ ghi đè profile mới.
        _ = bumpGenerationLocked(id)
        persistLocked()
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

    /// Nick đang gắn profile này (hiển thị UI, chặn xoá, cảnh báo dùng chung).
    public func accounts(using profileID: String) -> [SGAccountKey] {
        lock.lock(); defer { lock.unlock() }
        return assignment.filter { $0.value == profileID }.map(\.key)
            .sorted { $0.description < $1.description }
    }

    /// Xoá ghim IP thoát là thao tác rõ ràng của người dùng khi nhà cung cấp
    /// đổi IP hợp lệ: health về unknown, phải probe lại mới chạy tiếp.
    public func resetPinnedExitIP(profileID: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard var profile = profilesByID[profileID] else {
            throw SGProxyError.profileNotFound(profileID)
        }
        profile.pinnedExitIP = nil
        profilesByID[profileID] = profile
        healthByID[profileID] = SGProxyHealth()
        _ = bumpGenerationLocked(profileID)
        persistLocked()
    }

    /// Mật khẩu proxy vừa đổi nhưng host/port/secretRef giữ nguyên:
    /// health và pin cũ không còn là bằng chứng cho credential mới.
    public func invalidateHealth(profileID: String) {
        lock.lock(); defer { lock.unlock() }
        guard var profile = profilesByID[profileID] else { return }
        profile.pinnedExitIP = nil
        profilesByID[profileID] = profile
        healthByID[profileID] = SGProxyHealth()
        _ = bumpGenerationLocked(profileID)
        persistLocked()
    }

    // MARK: - Gắn theo tài khoản

    /// Gắn proxy cho một nick. Health thuộc về profile (đường mạng), không
    /// thuộc nick, nên gắn thêm nick vào profile đang healthy không reset;
    /// cổng chạy vẫn kiểm tra health còn hạn + IP ghim khớp lúc probe.
    public func assign(profileID: String, to account: SGAccountKey) throws {
        lock.lock(); defer { lock.unlock() }
        guard profilesByID[profileID] != nil else {
            throw SGProxyError.profileNotFound(profileID)
        }
        if assignment[account] != profileID {
            assignment[account] = profileID
            persistLocked()
        }
    }

    public func unassign(account: SGAccountKey) {
        lock.lock(); defer { lock.unlock() }
        if assignment.removeValue(forKey: account) != nil {
            persistLocked()
        }
    }

    public func profile(for account: SGAccountKey) -> SGProxyProfile? {
        lock.lock(); defer { lock.unlock() }
        guard let id = assignment[account] else { return nil }
        return profilesByID[id]
    }

    private func isFreshHealthyLocked(_ health: SGProxyHealth?, now: Date) -> Bool {
        guard let health, health.status == .healthy,
              let checkedAt = health.checkedAt else { return false }
        let age = now.timeIntervalSince(checkedAt)
        // checkedAt ở tương lai (lệch đồng hồ/dữ liệu hỏng) không được coi
        // là tươi vô hạn.
        return age >= 0 && age < healthTTL
    }

    /// Nick có được phép chạy/gửi không.
    /// - Có gắn proxy: chỉ chạy khi proxy `healthy` còn hạn.
    /// - Không gắn proxy: chỉ chạy khi nick không bắt buộc proxy.
    public func canRun(account: SGAccountKey, requiresProxy: Bool, now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let id = assignment[account] else {
            return !requiresProxy
        }
        return isFreshHealthyLocked(healthByID[id], now: now)
    }

    /// Ném lỗi rõ ràng thay vì âm thầm chạy tiếp (fail-closed).
    public func assertCanRun(account: SGAccountKey, requiresProxy: Bool, now: Date = Date()) throws {
        lock.lock(); defer { lock.unlock() }
        guard let id = assignment[account] else {
            if requiresProxy { throw SGProxyError.proxyRequired(account: account) }
            return
        }
        if !isFreshHealthyLocked(healthByID[id], now: now) {
            throw SGProxyError.proxyNotHealthy(account: account)
        }
    }

    // MARK: - Kiểm tra sức khoẻ

    @discardableResult
    public func checkHealth(profileID: String, transport: any SGProxyTransport, now: Date = Date()) async -> SGProxyHealth {
        // Chiếm thế hệ mới ngay khi bắt đầu: probe cũ hơn hoàn thành sau
        // không ghi đè được kết quả của probe này hay thay đổi xen giữa.
        let started: (profile: SGProxyProfile, generation: UInt64)? = withLock {
            guard let profile = profilesByID[profileID] else { return nil }
            return (profile, bumpGenerationLocked(profileID))
        }
        guard let started else {
            return SGProxyHealth(status: .failed, checkedAt: now, lastError: "profile-not-found")
        }
        do {
            let result = try await transport.probe(profile: started.profile)
            return withLock {
                guard generationByID[profileID] == started.generation,
                      var current = profilesByID[profileID] else {
                    // Profile đã đổi/bị xoá/probe mới hơn đã bắt đầu: bỏ kết
                    // quả cũ, trả trạng thái hiện tại.
                    return healthByID[profileID] ?? SGProxyHealth()
                }
                if let exitIP = result.exitIP, !exitIP.isEmpty,
                   !SGProxyProbeBuilder.isPlausibleIP(exitIP) {
                    // IP thoát rác không được ghim/coi là healthy.
                    let health = SGProxyHealth(
                        status: .failed, exitIP: exitIP,
                        latencyMs: result.latencyMs, checkedAt: now,
                        lastError: "invalid-exit-ip")
                    healthByID[profileID] = health
                    persistLocked()
                    return health
                }
                if let pinned = current.pinnedExitIP {
                    guard result.exitIP == pinned else {
                        let health = SGProxyHealth(
                            status: .failed, exitIP: result.exitIP,
                            latencyMs: result.latencyMs, checkedAt: now,
                            lastError: "exit-ip-mismatch")
                        healthByID[profileID] = health
                        persistLocked()
                        return health
                    }
                } else if let exitIP = result.exitIP, !exitIP.isEmpty {
                    // Ghim IP thoát lần đầu thấy được; từ nay IP đổi là dừng.
                    current.pinnedExitIP = exitIP
                    profilesByID[profileID] = current
                }
                let health = SGProxyHealth(
                    status: .healthy,
                    exitIP: result.exitIP,
                    latencyMs: result.latencyMs,
                    checkedAt: now,
                    lastError: nil
                )
                healthByID[profileID] = health
                persistLocked()
                return health
            }
        } catch {
            return withLock {
                guard generationByID[profileID] == started.generation,
                      profilesByID[profileID] != nil else {
                    return healthByID[profileID] ?? SGProxyHealth()
                }
                let health = SGProxyHealth(
                    status: .failed,
                    checkedAt: now,
                    lastError: String(describing: error)
                )
                healthByID[profileID] = health
                persistLocked()
                return health
            }
        }
    }

    /// Đánh dấu proxy lỗi từ lỗi mạng thực tế khi gửi tin, để nick dừng ngay.
    /// Tăng thế hệ để probe đang chạy không ghi healthy đè lên lỗi thật này.
    public func markFailed(profileID: String, error: String, now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        guard profilesByID[profileID] != nil else { return }
        _ = bumpGenerationLocked(profileID)
        healthByID[profileID] = SGProxyHealth(status: .failed, checkedAt: now, lastError: error)
        persistLocked()
    }
}
