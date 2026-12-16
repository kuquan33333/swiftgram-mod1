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
    /// Hiện tab CRM ở thanh dưới. Mặc định tắt, giữ tab gốc.
    public var crmBottomTab: Bool

    public init(
        killSwitch: Bool = false,
        unifiedInbox: Bool = true,
        crm: Bool = true,
        automation: Bool = false,
        aiAutoReply: Bool = false,
        campaigns: Bool = false,
        zalo: Bool = false,
        facebookPage: Bool = false,
        facebookPersonalExperiment: Bool = false,
        crmBottomTab: Bool = false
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
        self.crmBottomTab = crmBottomTab
    }

    private enum CodingKeys: String, CodingKey {
        case killSwitch, unifiedInbox, crm, automation, aiAutoReply, campaigns, zalo, facebookPage, facebookPersonalExperiment, crmBottomTab
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        killSwitch = try c.decodeIfPresent(Bool.self, forKey: .killSwitch) ?? false
        unifiedInbox = try c.decodeIfPresent(Bool.self, forKey: .unifiedInbox) ?? true
        crm = try c.decodeIfPresent(Bool.self, forKey: .crm) ?? true
        automation = try c.decodeIfPresent(Bool.self, forKey: .automation) ?? false
        aiAutoReply = try c.decodeIfPresent(Bool.self, forKey: .aiAutoReply) ?? false
        campaigns = try c.decodeIfPresent(Bool.self, forKey: .campaigns) ?? false
        zalo = try c.decodeIfPresent(Bool.self, forKey: .zalo) ?? false
        facebookPage = try c.decodeIfPresent(Bool.self, forKey: .facebookPage) ?? false
        facebookPersonalExperiment = try c.decodeIfPresent(Bool.self, forKey: .facebookPersonalExperiment) ?? false
        crmBottomTab = try c.decodeIfPresent(Bool.self, forKey: .crmBottomTab) ?? false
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

/// Đồng ý theo khách + mục đích, có thể thu hẹp theo nền tảng và nick gửi.
/// Bản ghi cũ không có platform/account là đồng ý chung (tương thích dữ liệu
/// đã lưu); bản ghi theo nick cụ thể thắng bản ghi theo nền tảng, thắng bản
/// ghi chung — thu hồi ở một nick không bị đồng ý chung cũ ghi đè.
public struct SGConsentRecord: Codable, Sendable, Equatable {
    public var customerID: UUID
    public var purpose: SGConsentPurpose
    public var granted: Bool
    public var updatedAt: Date
    public var platform: SGPlatform?
    public var account: SGAccountKey?
    /// Nguồn ghi nhận đồng ý (vd "crm-ui", "khách nhắn ĐĂNG KÝ") để audit.
    public var source: String?

    public init(
        customerID: UUID, purpose: SGConsentPurpose, granted: Bool, updatedAt: Date,
        platform: SGPlatform? = nil, account: SGAccountKey? = nil, source: String? = nil
    ) {
        self.customerID = customerID
        self.purpose = purpose
        self.granted = granted
        self.updatedAt = updatedAt
        self.platform = platform ?? account?.platform
        self.account = account
        self.source = source
    }

    /// Độ cụ thể: theo nick > theo nền tảng > chung.
    var specificity: Int { account != nil ? 2 : (platform != nil ? 1 : 0) }

    func matches(platform queryPlatform: SGPlatform?, account queryAccount: SGAccountKey?) -> Bool {
        if let account {
            return queryAccount == account
        }
        if let platform {
            return queryPlatform == platform || queryAccount?.platform == platform
        }
        return true
    }
}

public struct SGConsentPolicy: Sendable {
    public init() {}

    public func canContact(
        customer: SGCustomer, purpose: SGConsentPurpose, records: [SGConsentRecord],
        platform: SGPlatform? = nil, account: SGAccountKey? = nil
    ) -> Bool {
        if customer.optedOut { return false }
        let relevant = records
            .filter {
                $0.customerID == customer.id && $0.purpose == purpose
                    && $0.matches(platform: platform, account: account)
            }
            .sorted {
                if $0.specificity != $1.specificity { return $0.specificity > $1.specificity }
                return $0.updatedAt > $1.updatedAt
            }
        if let latest = relevant.first {
            return latest.granted
        }
        // Trả lời khách đang nhắn là mặc định được phép; chiến dịch/mời nhóm phải có đồng ý rõ.
        return purpose == .reply
    }

    /// Bản ghi đang có hiệu lực cho một phạm vi (hiển thị UI/audit).
    public func effectiveRecord(
        customerID: UUID, purpose: SGConsentPurpose, records: [SGConsentRecord],
        platform: SGPlatform? = nil, account: SGAccountKey? = nil
    ) -> SGConsentRecord? {
        records
            .filter {
                $0.customerID == customerID && $0.purpose == purpose
                    && $0.matches(platform: platform, account: account)
            }
            .sorted {
                if $0.specificity != $1.specificity { return $0.specificity > $1.specificity }
                return $0.updatedAt > $1.updatedAt
            }
            .first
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

/// Mô tả tab CRM tuỳ chọn ở thanh dưới. Tầng TelegramUI chỉ gắn khi
/// `shouldShow` đúng; tắt chỉ ẩn tab, không xoá dữ liệu CRM.
public struct SGCRMTabDescriptor: Equatable, Sendable {
    public let title = "CRM"
    public let systemImage = "person.2.fill"
    public let badge: Int
    public init(followUpCount: Int) { badge = max(0, followUpCount) }
    public static func shouldShow(flags: SGFeatureFlags) -> Bool {
        flags.crmBottomTab && flags.crm && !flags.killSwitch
    }
}
