import Foundation

/// Công tắc tổng và từng module. Kill switch thắng mọi cấu hình khác.
public struct SGFeatureFlags: Codable, Sendable, Equatable {
    public var killSwitch: Bool
    public var unifiedInbox: Bool
    public var crm: Bool
    public var automation: Bool
    public var aiAutoReply: Bool
    public var campaigns: Bool
    public var zalo: Bool
    public var facebookPage: Bool
    public var facebookPersonalExperiment: Bool

    public init(
        killSwitch: Bool = false,
        unifiedInbox: Bool = true,
        crm: Bool = true,
        automation: Bool = false,
        aiAutoReply: Bool = false,
        campaigns: Bool = false,
        zalo: Bool = false,
        facebookPage: Bool = false,
        facebookPersonalExperiment: Bool = false
    ) {
        self.killSwitch = killSwitch
        self.unifiedInbox = unifiedInbox
        self.crm = crm
        self.automation = automation
        self.aiAutoReply = aiAutoReply
        self.campaigns = campaigns
        self.zalo = zalo
        self.facebookPage = facebookPage
        self.facebookPersonalExperiment = facebookPersonalExperiment
    }

    public func platformEnabled(_ platform: SGPlatform) -> Bool {
        if killSwitch { return false }
        switch platform {
        case .telegram: return unifiedInbox
        case .zalo: return zalo
        case .facebookPage: return facebookPage
        case .facebookPersonal: return facebookPersonalExperiment
        }
    }
}

/// Đồng ý nhận tin theo mục đích. Opt-out có hiệu lực ngay và phải kiểm tra lại lúc gửi.
public enum SGConsentPurpose: String, Codable, Sendable {
    case reply
    case campaign
    case groupInvite
}

public struct SGConsentRecord: Codable, Sendable, Equatable {
    public var customerID: UUID
    public var purpose: SGConsentPurpose
    public var granted: Bool
    public var updatedAt: Date

    public init(customerID: UUID, purpose: SGConsentPurpose, granted: Bool, updatedAt: Date) {
        self.customerID = customerID
        self.purpose = purpose
        self.granted = granted
        self.updatedAt = updatedAt
    }
}

public struct SGConsentPolicy: Sendable {
    public init() {}

    public func canContact(customer: SGCustomer, purpose: SGConsentPurpose, records: [SGConsentRecord]) -> Bool {
        if customer.optedOut { return false }
        let relevant = records
            .filter { $0.customerID == customer.id && $0.purpose == purpose }
            .sorted { $0.updatedAt > $1.updatedAt }
        if let latest = relevant.first {
            return latest.granted
        }
        // Trả lời khách đang nhắn là mặc định được phép; chiến dịch/mời nhóm phải có đồng ý rõ.
        return purpose == .reply
    }
}

/// Người thật đã chen vào thì AI dừng theo hội thoại trong thời gian cấu hình.
public struct SGTakeoverPolicy: Sendable {
    public var cooldown: TimeInterval

    public init(cooldown: TimeInterval = 30 * 60) {
        self.cooldown = cooldown
    }

    public func isTakenOver(lastManualReplyAt: Date?, now: Date) -> Bool {
        guard let lastManualReplyAt else { return false }
        return now.timeIntervalSince(lastManualReplyAt) < cooldown
    }
}

/// Giới hạn gửi theo cửa sổ trượt cho từng tài khoản.
public struct SGRateLimiter: Sendable {
    public var perMinute: Int
    public var perDay: Int
    private var events: [SGAccountKey: [Date]] = [:]

    public init(perMinute: Int = 6, perDay: Int = 100) {
        self.perMinute = max(0, perMinute)
        self.perDay = max(0, perDay)
    }

    public mutating func canSend(account: SGAccountKey, now: Date) -> Bool {
        prune(account: account, now: now)
        let list = events[account] ?? []
        let lastMinute = list.filter { now.timeIntervalSince($0) < 60 }.count
        return lastMinute < perMinute && list.count < perDay
    }

    public mutating func record(account: SGAccountKey, now: Date) {
        prune(account: account, now: now)
        events[account, default: []].append(now)
    }

    public func sentToday(account: SGAccountKey, now: Date) -> Int {
        (events[account] ?? []).filter { now.timeIntervalSince($0) < 24 * 60 * 60 }.count
    }

    /// Ảnh chụp để persist; sự kiện quá 24 giờ bị loại ngay khi chụp.
    public func snapshot(now: Date = Date()) -> SGRateLimiterSnapshot {
        SGRateLimiterSnapshot(entries: events.compactMap { account, list in
            let fresh = list.filter { now.timeIntervalSince($0) < 24 * 60 * 60 }
            return fresh.isEmpty ? nil : .init(account: account, events: fresh)
        })
    }

    /// Khôi phục sau restart. Giữ nguyên cấu hình trần hiện tại
    /// (`perMinute`/`perDay`), chỉ nạp lại lịch sử lần thử gửi.
    public mutating func restore(_ snapshot: SGRateLimiterSnapshot, now: Date = Date()) {
        events = [:]
        for entry in snapshot.entries {
            let fresh = entry.events.filter { now.timeIntervalSince($0) < 24 * 60 * 60 }
            if !fresh.isEmpty { events[entry.account] = fresh }
        }
    }

    private mutating func prune(account: SGAccountKey, now: Date) {
        events[account] = (events[account] ?? []).filter { now.timeIntervalSince($0) < 24 * 60 * 60 }
    }
}

/// Giờ làm việc theo phút trong ngày, hỗ trợ khung qua đêm.
public struct SGWorkingHours: Codable, Sendable, Equatable {
    public var startMinute: Int
    public var endMinute: Int
    public var enabled: Bool

    public init(startMinute: Int = 8 * 60, endMinute: Int = 22 * 60, enabled: Bool = true) {
        self.startMinute = min(1439, max(0, startMinute))
        self.endMinute = min(1439, max(0, endMinute))
        self.enabled = enabled
    }

    public func contains(minuteOfDay: Int) -> Bool {
        if !enabled { return true }
        if startMinute == endMinute { return true }
        if startMinute < endMinute {
            return minuteOfDay >= startMinute && minuteOfDay < endMinute
        }
        return minuteOfDay >= startMinute || minuteOfDay < endMinute
    }
}
