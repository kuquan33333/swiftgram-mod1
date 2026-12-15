import Foundation

/// Nơi lưu bền vững trạng thái an toàn (rate-limit, dedupe, takeover,
/// cửa sổ Facebook, private-replied, circuit breaker...).
///
/// Các module client (Zalo/Facebook) chỉ phụ thuộc SGBusinessCore nên giao
/// diện này nằm ở Core; bản SQLite thật ở SGBusinessStorage (bảng
/// `safety_state`, migration v2), tầng app nối vào khi tạo client/coordinator.
/// Trạng thái này KHÔNG chứa bí mật (cookie/token/key vẫn ở Keychain).
public protocol SGSafetyStateStore: AnyObject {
    func safetyData(forKey key: String) -> Data?
    /// Truyền `nil` để xoá khoá.
    func setSafetyData(_ data: Data?, forKey key: String)
}

public extension SGSafetyStateStore {
    func safetyValue<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = safetyData(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    func setSafetyValue<T: Encodable>(_ value: T?, forKey key: String) {
        guard let value else {
            setSafetyData(nil, forKey: key)
            return
        }
        setSafetyData(try? JSONEncoder().encode(value), forKey: key)
    }
}

/// Bản bộ nhớ cho test/xem trước. Dùng chung một instance giữa hai client
/// mô phỏng đúng việc restart app đọc lại cùng một DB.
public final class SGInMemorySafetyStateStore: SGSafetyStateStore, @unchecked Sendable {
    private var values: [String: Data] = [:]
    private let lock = NSLock()

    public init() {}

    public func safetyData(forKey key: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        return values[key]
    }

    public func setSafetyData(_ data: Data?, forKey key: String) {
        lock.lock(); defer { lock.unlock() }
        values[key] = data
    }
}

/// Ảnh chụp rate-limit để lưu bền vững: trần phút/ngày không reset khi
/// restart app (tránh bắn dồn dập sau khi app bị giết).
public struct SGRateLimiterSnapshot: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        public var account: SGAccountKey
        public var events: [Date]
        public init(account: SGAccountKey, events: [Date]) {
            self.account = account
            self.events = events
        }
    }

    public var entries: [Entry]
    public init(entries: [Entry] = []) { self.entries = entries }
}

/// Ảnh chụp dedupe: giữ thứ tự để cắt trần bộ nhớ đúng như bản RAM.
public struct SGDedupeSnapshot: Codable, Sendable, Equatable {
    public var keys: [String]
    public init(keys: [String] = []) { self.keys = keys }
}

/// Ảnh chụp takeover theo hội thoại: người thật đã chen vào thì AI vẫn
/// dừng đủ cooldown kể cả khi app restart giữa chừng.
public struct SGTakeoverSnapshot: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        public var conversation: SGConversationKey
        public var lastManualReplyAt: Date
        public init(conversation: SGConversationKey, lastManualReplyAt: Date) {
            self.conversation = conversation
            self.lastManualReplyAt = lastManualReplyAt
        }
    }

    public var entries: [Entry]
    public init(entries: [Entry] = []) { self.entries = entries }
}
