import Foundation

/// Nơi lưu bền vững trạng thái an toàn (rate-limit, dedupe, takeover,
/// cửa sổ Facebook, private-replied, circuit breaker...).
///
/// Các module client (Zalo/Facebook) chỉ phụ thuộc SGBusinessCore nên giao
/// diện này nằm ở Core; bản SQLite thật ở SGBusinessStorage (bảng
/// `safety_state`, migration v2), tầng app nối vào khi tạo client/coordinator.
/// Trạng thái này KHÔNG chứa bí mật (cookie/token/key vẫn ở Keychain).
///
/// Ngoài đọc/ghi key-value thường, giao diện có các nguyên tử (primitive)
/// nguyên tử thật ở bản SQLite/bộ nhớ:
/// - `claimSafetyData`: chèn-nếu-chưa-có (hoặc đã hết hạn) trong một lệnh,
///   dùng cho private-reply-once và dedupe: hai instance cùng DB cũng chỉ
///   một bên chiếm được.
/// - `compareAndSwapSafetyData`: ghi có điều kiện theo giá trị cũ, dùng cho
///   mốc đơn điệu (takeover, cửa sổ Facebook) không bị ghi đè lùi.
/// - `acquireSafetyRateLimitSlot`: đếm + ghi sự kiện gửi trong một giao
///   dịch, trần phút/ngày không bị vượt khi nhiều instance cùng gửi.
/// Bản mặc định trong extension chỉ đúng trong một tiến trình; bản SQLite
/// ghi đè bằng lệnh/giao dịch nguyên tử.
public protocol SGSafetyStateStore: AnyObject, Sendable {
    func safetyData(forKey key: String) -> Data?
    /// Truyền `nil` để xoá khoá. Ghi thường xoá luôn hạn hết hạn cũ.
    func setSafetyData(_ data: Data?, forKey key: String)
    /// Ghi kèm hạn hết hạn; sau `expiresAt` khoá coi như không tồn tại.
    func setSafetyData(_ data: Data?, forKey key: String, expiresAt: Date?)
    /// Chiếm khoá nguyên tử: chỉ thành công khi khoá chưa có hoặc đã hết
    /// hạn tại `now`. Trả về true nếu bên gọi là người chiếm được.
    func claimSafetyData(_ data: Data, forKey key: String, expiresAt: Date?, now: Date) -> Bool
    /// Ghi nguyên tử chỉ khi giá trị hiện tại đúng bằng `expected`
    /// (`nil` = chưa có/đã hết hạn). `newValue` nil nghĩa là xoá.
    func compareAndSwapSafetyData(
        forKey key: String, expected: Data?, newValue: Data?,
        expiresAt: Date?, now: Date
    ) -> Bool
    /// Mọi khoá còn hạn có tiền tố cho trước (khôi phục takeover theo nick...).
    func safetyEntries(withPrefix prefix: String, now: Date) -> [(key: String, data: Data)]
    /// Chiếm một suất gửi theo trần phút/ngày cho `namespace` nguyên tử:
    /// đếm sự kiện 60 giây/24 giờ gần nhất và ghi sự kiện mới cùng lúc.
    func acquireSafetyRateLimitSlot(
        namespace: String, perMinute: Int, perDay: Int, now: Date
    ) -> Bool
    /// Nhả một suất đã chiếm tại `date` trong namespace (xếp job thất bại
    /// sau khi chiếm suất) để không đốt trần gửi oan.
    func releaseSafetyRateLimitSlot(namespace: String, at date: Date)
    /// Xoá mọi khoá đã hết hạn tại `now`, trả về số khoá đã xoá.
    @discardableResult
    func pruneExpiredSafetyData(now: Date) -> Int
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
        // Encode lỗi tuyệt đối không được biến thành xoá dữ liệu cũ:
        // consent/proxy snapshot/rate-limit cũ vẫn an toàn hơn trạng
        // thái rỗng khiến hệ thống tưởng chưa từng có giới hạn.
        guard let data = try? JSONEncoder().encode(value) else { return }
        setSafetyData(data, forKey: key)
    }

    // MARK: - Bản mặc định (một tiến trình; SQLite/bộ nhớ ghi đè nguyên tử)

    func setSafetyData(_ data: Data?, forKey key: String, expiresAt: Date?) {
        setSafetyData(data, forKey: key)
    }

    func claimSafetyData(_ data: Data, forKey key: String, expiresAt: Date?, now: Date) -> Bool {
        guard safetyData(forKey: key) == nil else { return false }
        setSafetyData(data, forKey: key, expiresAt: expiresAt)
        return true
    }

    func compareAndSwapSafetyData(
        forKey key: String, expected: Data?, newValue: Data?,
        expiresAt: Date?, now: Date
    ) -> Bool {
        guard safetyData(forKey: key) == expected else { return false }
        setSafetyData(newValue, forKey: key, expiresAt: expiresAt)
        return true
    }

    func safetyEntries(withPrefix prefix: String, now: Date) -> [(key: String, data: Data)] {
        []
    }

    func acquireSafetyRateLimitSlot(
        namespace: String, perMinute: Int, perDay: Int, now: Date
    ) -> Bool {
        let key = namespace + ".events"
        var events = safetyValue([Date].self, forKey: key) ?? []
        // Giữ suất hẹn tương lai (campaign giãn cách); chỉ đếm sự kiện
        // trong (now - cửa sổ, now] cho lần chiếm tại `now`.
        events = events.filter { $0 > now.addingTimeInterval(-24 * 60 * 60) }
        let due = events.filter { $0 <= now }
        let lastMinute = due.filter { now.timeIntervalSince($0) < 60 }.count
        let lastDay = due.filter { now.timeIntervalSince($0) < 24 * 60 * 60 }.count
        guard lastMinute < perMinute, lastDay < perDay else { return false }
        events.append(now)
        setSafetyValue(events, forKey: key)
        return true
    }

    func releaseSafetyRateLimitSlot(namespace: String, at date: Date) {
        let key = namespace + ".events"
        var events = safetyValue([Date].self, forKey: key) ?? []
        if let index = events.firstIndex(of: date) {
            events.remove(at: index)
            setSafetyValue(events, forKey: key)
        }
    }

    @discardableResult
    func pruneExpiredSafetyData(now: Date) -> Int { 0 }
}

// MARK: - API typed theo nghiệp vụ an toàn

public extension SGSafetyStateStore {
    /// TTL mặc định cho khoá dedupe: đủ dài qua restart/webhook gửi lại,
    /// không giữ vĩnh viễn. Trần số lượng vẫn do registry RAM + prune giữ.
    static var dedupeTTL: TimeInterval { 7 * 24 * 60 * 60 }
    /// Takeover quá 24 giờ thì cooldown nào cũng đã hết.
    static var takeoverTTL: TimeInterval { 24 * 60 * 60 }

    /// Đăng ký khoá dedupe nguyên tử. True = lần đầu thấy (hoặc khoá cũ
    /// đã hết TTL), false = trùng, phải bỏ qua sự kiện.
    func registerSafetyDedupeKey(
        _ key: String, ttl: TimeInterval = dedupeTTL, now: Date = Date()
    ) -> Bool {
        claimSafetyData(
            Data(String(now.timeIntervalSince1970).utf8),
            forKey: "dedupe." + key,
            // TTL <= 0 sẽ làm khoá hết hạn ngay và dedupe mất tác dụng.
            expiresAt: now.addingTimeInterval(max(1, ttl)),
            now: now
        )
    }

    /// Chiếm quyền private reply cho một bình luận nguyên tử, không hết
    /// hạn (Meta chỉ cho một lần). App chết sau khi chiếm mà chưa rõ kết
    /// quả thì khoá vẫn giữ: không bao giờ gửi lần hai.
    func claimSafetyPrivateReply(pageID: String, commentID: String, now: Date = Date()) -> Bool {
        claimSafetyData(
            Data(String(now.timeIntervalSince1970).utf8),
            forKey: "facebookPage.\(pageID).privateReply.\(commentID)",
            expiresAt: nil,
            now: now
        )
    }

    /// Mở khoá private reply khi transport chắc chắn báo chưa gửi
    /// (rejected/token hết hạn) để được thử lại sau.
    func releaseSafetyPrivateReply(pageID: String, commentID: String) {
        setSafetyData(nil, forKey: "facebookPage.\(pageID).privateReply.\(commentID)")
    }

    func hasSafetyPrivateReplyClaim(pageID: String, commentID: String) -> Bool {
        safetyData(forKey: "facebookPage.\(pageID).privateReply.\(commentID)") != nil
    }

    /// Ghi mốc người thật chen vào theo hội thoại, đơn điệu (không ghi
    /// lùi) và tự hết hạn sau TTL.
    func recordSafetyTakeover(
        conversation: SGConversationKey, at date: Date,
        ttl: TimeInterval = takeoverTTL
    ) {
        let key = "takeover." + conversation.description
        let entry = SGTakeoverSnapshot.Entry(conversation: conversation, lastManualReplyAt: date)
        guard let data = try? JSONEncoder().encode(entry) else { return }
        for _ in 0..<8 {
            let current = safetyData(forKey: key)
            if let current,
               let existing = try? JSONDecoder().decode(SGTakeoverSnapshot.Entry.self, from: current),
               existing.lastManualReplyAt >= date {
                return
            }
            if compareAndSwapSafetyData(
                forKey: key, expected: current, newValue: data,
                expiresAt: date.addingTimeInterval(ttl), now: date
            ) { return }
        }
    }

    func safetyTakeoverDate(conversation: SGConversationKey) -> Date? {
        safetyValue(
            SGTakeoverSnapshot.Entry.self,
            forKey: "takeover." + conversation.description
        )?.lastManualReplyAt
    }

    /// Mọi mốc takeover còn hạn, để khôi phục sau restart.
    func safetyTakeoverEntries(now: Date = Date()) -> [SGTakeoverSnapshot.Entry] {
        safetyEntries(withPrefix: "takeover.", now: now).compactMap {
            try? JSONDecoder().decode(SGTakeoverSnapshot.Entry.self, from: $0.data)
        }
    }

    /// Ghi mốc tin cuối của khách mở cửa sổ 24h Facebook, đơn điệu,
    /// tự hết hạn đúng lúc cửa sổ đóng.
    func recordSafetyFacebookWindow(pageID: String, psid: String, at date: Date) {
        let key = "facebookPage.\(pageID).window.\(psid)"
        guard let data = try? JSONEncoder().encode(date) else { return }
        for _ in 0..<8 {
            let current = safetyData(forKey: key)
            if let current,
               let existing = try? JSONDecoder().decode(Date.self, from: current),
               existing >= date {
                return
            }
            if compareAndSwapSafetyData(
                forKey: key, expected: current, newValue: data,
                expiresAt: date.addingTimeInterval(24 * 60 * 60), now: date
            ) { return }
        }
    }

    func safetyFacebookWindowDate(pageID: String, psid: String) -> Date? {
        safetyValue(Date.self, forKey: "facebookPage.\(pageID).window.\(psid)")
    }

    /// Trạng thái token Page hết hạn, đọc/ghi theo khoá riêng để instance
    /// khác cùng DB thấy ngay, không phụ thuộc ảnh chụp snapshot.
    func setSafetyFacebookNeedsLogin(pageID: String, _ needsLogin: Bool) {
        setSafetyData(
            Data((needsLogin ? "1" : "0").utf8),
            forKey: "facebookPage.\(pageID).needsLogin"
        )
    }

    func safetyFacebookNeedsLogin(pageID: String) -> Bool? {
        guard let data = safetyData(forKey: "facebookPage.\(pageID).needsLogin") else {
            return nil
        }
        return data == Data("1".utf8)
    }

    /// Chiếm suất gửi nguyên tử theo tài khoản. `scope` tách trần của
    /// coordinator (xếp hàng) khỏi trần client gửi thật (Zalo) để không
    /// tính trùng hai lần cho cùng một tin trong luồng kết hợp.
    func acquireRateLimitSlot(
        scope: String, account: SGAccountKey,
        perMinute: Int, perDay: Int, now: Date
    ) -> Bool {
        acquireSafetyRateLimitSlot(
            namespace: "rateLimit.\(scope).\(account)",
            perMinute: perMinute, perDay: perDay, now: now
        )
    }

    func releaseRateLimitSlot(scope: String, account: SGAccountKey, at date: Date) {
        releaseSafetyRateLimitSlot(
            namespace: "rateLimit.\(scope).\(account)", at: date)
    }
}

/// Bản bộ nhớ cho test/xem trước. Dùng chung một instance giữa hai client
/// mô phỏng đúng việc restart app đọc lại cùng một DB. Mọi nguyên tử chạy
/// dưới một lock nên claim/CAS/chiếm suất không trùng khi gọi đồng thời.
public final class SGInMemorySafetyStateStore: SGSafetyStateStore, @unchecked Sendable {
    private struct Entry {
        var data: Data
        var createdAt: Date
        var expiresAt: Date?
    }

    private var values: [String: Entry] = [:]
    private let lock = NSLock()

    public init() {}

    private func liveEntryLocked(forKey key: String, now: Date) -> Entry? {
        guard let entry = values[key] else { return nil }
        if let expiresAt = entry.expiresAt, expiresAt <= now {
            values[key] = nil
            return nil
        }
        return entry
    }

    public func safetyData(forKey key: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        return liveEntryLocked(forKey: key, now: Date())?.data
    }

    public func setSafetyData(_ data: Data?, forKey key: String) {
        setSafetyData(data, forKey: key, expiresAt: nil)
    }

    public func setSafetyData(_ data: Data?, forKey key: String, expiresAt: Date?) {
        lock.lock(); defer { lock.unlock() }
        guard let data else {
            values[key] = nil
            return
        }
        let createdAt = values[key]?.createdAt ?? Date()
        values[key] = Entry(data: data, createdAt: createdAt, expiresAt: expiresAt)
    }

    public func claimSafetyData(
        _ data: Data, forKey key: String, expiresAt: Date?, now: Date
    ) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard liveEntryLocked(forKey: key, now: now) == nil else { return false }
        values[key] = Entry(data: data, createdAt: now, expiresAt: expiresAt)
        return true
    }

    public func compareAndSwapSafetyData(
        forKey key: String, expected: Data?, newValue: Data?,
        expiresAt: Date?, now: Date
    ) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard liveEntryLocked(forKey: key, now: now)?.data == expected else { return false }
        if let newValue {
            let createdAt = values[key]?.createdAt ?? now
            values[key] = Entry(data: newValue, createdAt: createdAt, expiresAt: expiresAt)
        } else {
            values[key] = nil
        }
        return true
    }

    public func safetyEntries(
        withPrefix prefix: String, now: Date
    ) -> [(key: String, data: Data)] {
        lock.lock(); defer { lock.unlock() }
        return values.keys
            .filter { $0.hasPrefix(prefix) }
            .sorted()
            .compactMap { key in
                liveEntryLocked(forKey: key, now: now).map { (key: key, data: $0.data) }
            }
    }

    public func acquireSafetyRateLimitSlot(
        namespace: String, perMinute: Int, perDay: Int, now: Date
    ) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let prefix = namespace + "."
        // Dọn sự kiện đã hết hạn theo giờ thật: `now` có thể là giờ hẹn
        // tương lai của campaign, không được xoá sự kiện còn tính hôm nay.
        let pruneCutoff = min(now, Date())
        for key in values.keys.filter({ $0.hasPrefix(prefix) }) {
            _ = liveEntryLocked(forKey: key, now: pruneCutoff)
        }
        // Chỉ đếm sự kiện trong (now - cửa sổ, now]; suất hẹn tương lai
        // chưa tính cho lần chiếm hiện tại.
        let events = values
            .filter { $0.key.hasPrefix(prefix) }
            .map(\.value.createdAt)
            .filter { $0 <= now && now.timeIntervalSince($0) < 24 * 60 * 60 }
        let lastMinute = events.filter { now.timeIntervalSince($0) < 60 }.count
        guard lastMinute < perMinute, events.count < perDay else { return false }
        values[prefix + UUID().uuidString] = Entry(
            data: Data("1".utf8), createdAt: now,
            expiresAt: now.addingTimeInterval(24 * 60 * 60)
        )
        return true
    }

    public func releaseSafetyRateLimitSlot(namespace: String, at date: Date) {
        lock.lock(); defer { lock.unlock() }
        let prefix = namespace + "."
        if let key = values.first(where: {
            $0.key.hasPrefix(prefix) && $0.value.createdAt == date
        })?.key {
            values[key] = nil
        }
    }

    @discardableResult
    public func pruneExpiredSafetyData(now: Date) -> Int {
        lock.lock(); defer { lock.unlock() }
        let expired = values.filter { entry in
            entry.value.expiresAt.map { $0 <= now } ?? false
        }
        for key in expired.keys { values[key] = nil }
        return expired.count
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
