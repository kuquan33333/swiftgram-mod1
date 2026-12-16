import Foundation

/// Quyền riêng tư Business Suite: khoá Face ID/mật mã, che màn hình đa
/// nhiệm, trần cache avatar/media, thời gian giữ lịch sử, xoá toàn bộ
/// dữ liệu Business.
///
/// File này chỉ chứa logic thuần (Foundation) để test được trên Linux:
/// quyết định khoá/che/dọn cache/dọn lịch sử không chạm UIKit hay
/// LocalAuthentication. Tầng app (SGBusinessApp) thực thi quyết định
/// bằng LAContext + lớp phủ UIKit; tầng lưu trữ thực thi dọn/xoá thật.

// MARK: - Cài đặt

/// Sau bao lâu rời Business Suite thì phải xác thực lại.
public enum SGAppLockDelay: Int, Codable, CaseIterable, Sendable {
    case immediately = 0
    case afterOneMinute = 60
    case afterFiveMinutes = 300
    case afterFifteenMinutes = 900

    public var title: String {
        switch self {
        case .immediately: return "Ngay lập tức"
        case .afterOneMinute: return "Sau 1 phút"
        case .afterFiveMinutes: return "Sau 5 phút"
        case .afterFifteenMinutes: return "Sau 15 phút"
        }
    }
}

/// Giữ lịch sử hội thoại/tác vụ/nhật ký bao lâu. Mặc định không tự xoá:
/// xoá là hành động phá dữ liệu, chỉ chạy khi người dùng tự chọn 30/90.
/// Hồ sơ khách, đơn hàng, lịch hẹn, đồng ý nhận tin KHÔNG thuộc lịch sử
/// và không bị retention xoá (xem SGBusinessSQLiteStore.pruneHistory).
public enum SGHistoryRetention: Int, Codable, CaseIterable, Sendable {
    case unlimited = 0
    case days30 = 30
    case days90 = 90

    public var title: String {
        switch self {
        case .unlimited: return "Giữ tất cả"
        case .days30: return "30 ngày"
        case .days90: return "90 ngày"
        }
    }

    /// Mốc cắt: bản ghi cũ hơn mốc này bị xoá. nil = không tự xoá.
    public func cutoff(now: Date) -> Date? {
        guard rawValue > 0 else { return nil }
        return now.addingTimeInterval(-Double(rawValue) * 86_400)
    }

    public func isExpired(_ date: Date, now: Date) -> Bool {
        guard let cutoff = cutoff(now: now) else { return false }
        return date < cutoff
    }
}

public struct SGPrivacySettings: Codable, Equatable, Sendable {
    /// Trần cache avatar/media cho phép chọn, MB. Ngoài khoảng này bị kẹp.
    public static let mediaCacheLimitMBRange = 100...200

    /// Khoá Business Suite bằng Face ID/Touch ID/mật mã máy.
    public var appLockEnabled: Bool
    public var lockDelay: SGAppLockDelay
    /// Che nội dung khi app ở màn hình đa nhiệm (app switcher) và khi
    /// hệ thống chụp ảnh màn hình xem trước. Mặc định bật.
    public var hideInAppSwitcher: Bool
    /// Trần dung lượng cache avatar/media trên máy, MB (100–200).
    public var mediaCacheLimitMB: Int
    public var historyRetention: SGHistoryRetention

    public init(
        appLockEnabled: Bool = false,
        lockDelay: SGAppLockDelay = .immediately,
        hideInAppSwitcher: Bool = true,
        mediaCacheLimitMB: Int = 150,
        historyRetention: SGHistoryRetention = .unlimited
    ) {
        self.appLockEnabled = appLockEnabled
        self.lockDelay = lockDelay
        self.hideInAppSwitcher = hideInAppSwitcher
        self.mediaCacheLimitMB = mediaCacheLimitMB
        self.historyRetention = historyRetention
    }

    private enum CodingKeys: String, CodingKey {
        case appLockEnabled, lockDelay, hideInAppSwitcher
        case mediaCacheLimitMB, historyRetention
    }

    /// Giải mã khoan dung: bản cũ thiếu trường mới vẫn đọc được, giá trị
    /// lạ (delay/retention không thuộc enum) rơi về mặc định an toàn
    /// thay vì làm mất toàn bộ cài đặt quyền riêng tư.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        appLockEnabled = try container.decodeIfPresent(Bool.self, forKey: .appLockEnabled) ?? false
        lockDelay = try container.decodeIfPresent(SGAppLockDelay.self, forKey: .lockDelay) ?? .immediately
        hideInAppSwitcher = try container.decodeIfPresent(Bool.self, forKey: .hideInAppSwitcher) ?? true
        mediaCacheLimitMB = try container.decodeIfPresent(Int.self, forKey: .mediaCacheLimitMB) ?? 150
        historyRetention = try container.decodeIfPresent(SGHistoryRetention.self, forKey: .historyRetention) ?? .unlimited
    }

    /// Kẹp trần cache vào 100–200MB; mọi đường lưu/áp dụng đều qua đây
    /// để không nơi nào đặt trần 0 (xoá sạch liên tục) hay trần vô hạn.
    public func normalized() -> SGPrivacySettings {
        var copy = self
        copy.mediaCacheLimitMB = min(
            max(mediaCacheLimitMB, Self.mediaCacheLimitMBRange.lowerBound),
            Self.mediaCacheLimitMBRange.upperBound)
        return copy
    }

    public var mediaCacheLimitBytes: Int64 {
        Int64(normalized().mediaCacheLimitMB) * 1_024 * 1_024
    }
}

// MARK: - Quyết định khoá / che

/// Trạng thái hiển thị của app, tách khỏi UIKit để test được.
/// Tầng app/UI ánh xạ scenePhase + thông báo UIApplication vào đây.
public enum SGAppVisibility: Sendable {
    case active
    case inactive
    case background
}

public enum SGPrivacyPolicy {
    /// Có phải xác thực khi vào lại Business Suite không.
    /// - Chưa từng mở khoá trong phiên này (lastUnlockedAt nil): khoá.
    /// - Rời app chưa quá lockDelay tính từ lúc rời (backgroundedAt):
    ///   không khoá lại. Không biết lúc rời thì tính từ lần mở khoá cuối.
    /// - Đồng hồ máy lùi (now < mốc): coi như hết hạn, khoá lại —
    ///   không để chỉnh giờ máy thành cách vòng qua khoá.
    public static func requiresUnlock(
        settings: SGPrivacySettings,
        lastUnlockedAt: Date?,
        backgroundedAt: Date?,
        now: Date
    ) -> Bool {
        guard settings.appLockEnabled else { return false }
        guard let lastUnlockedAt else { return true }
        let anchor = backgroundedAt ?? lastUnlockedAt
        let elapsed = now.timeIntervalSince(anchor)
        if elapsed < 0 { return true }
        return elapsed >= Double(settings.lockDelay.rawValue)
    }

    /// Có che nội dung ở trạng thái hiển thị này không. Che ngay từ
    /// .inactive (trước khi hệ thống chụp ảnh cho app switcher), không
    /// chờ tới .background. Đang khoá thì luôn che ngoài .active kể cả
    /// khi người dùng tắt tuỳ chọn che riêng.
    public static func shouldCover(
        settings: SGPrivacySettings,
        visibility: SGAppVisibility,
        isLocked: Bool
    ) -> Bool {
        guard visibility != .active else { return false }
        return settings.hideInAppSwitcher || (settings.appLockEnabled && isLocked)
    }
}

// MARK: - Cache avatar/media

public enum SGMediaCacheKind: String, Codable, Sendable {
    case avatar
    case media
}

/// Một tệp trong cache. `key` là khoá logic (URL avatar, id media);
/// tầng lưu trữ ánh xạ sang tên tệp, logic dọn chỉ nhìn key/size/tuổi.
public struct SGMediaCacheEntry: Equatable, Sendable {
    public var key: String
    public var kind: SGMediaCacheKind
    public var sizeBytes: Int64
    public var lastAccessAt: Date

    public init(key: String, kind: SGMediaCacheKind, sizeBytes: Int64, lastAccessAt: Date) {
        self.key = key
        self.kind = kind
        self.sizeBytes = sizeBytes
        self.lastAccessAt = lastAccessAt
    }
}

public struct SGMediaCacheUsage: Equatable, Sendable {
    public var totalBytes: Int64
    public var fileCount: Int

    public init(totalBytes: Int64 = 0, fileCount: Int = 0) {
        self.totalBytes = totalBytes
        self.fileCount = fileCount
    }

    public var megabytesText: String {
        String(format: "%.1f MB", Double(totalBytes) / 1_024 / 1_024)
    }
}

public enum SGMediaCachePolicy {
    /// Tệp đơn lẻ lớn hơn trần thì không cache: giữ nó là phá trần ngay
    /// và đẩy toàn bộ avatar khác ra. Tệp rỗng cũng không cache.
    public static func canStore(sizeBytes: Int64, limitBytes: Int64) -> Bool {
        sizeBytes > 0 && sizeBytes <= limitBytes
    }

    /// Danh sách khoá phải xoá để tổng dung lượng về dưới trần, theo
    /// LRU: lâu không dùng nhất xoá trước; hoà tuổi thì tệp lớn hơn
    /// xoá trước; hoà nữa thì theo key để kết quả xác định khi test.
    /// `protecting` là tệp vừa ghi/đang dùng, không bao giờ bị dọn
    /// trong cùng lượt (trừ khi chính nó đã vượt trần — canStore chặn
    /// từ đầu nên không xảy ra ở đường ghi bình thường).
    public static func evictionKeys(
        entries: [SGMediaCacheEntry],
        limitBytes: Int64,
        protecting protectedKey: String? = nil
    ) -> [String] {
        var total = entries.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes) }
        guard total > limitBytes else { return [] }
        let candidates = entries
            .filter { $0.key != protectedKey }
            .sorted {
                if $0.lastAccessAt != $1.lastAccessAt {
                    return $0.lastAccessAt < $1.lastAccessAt
                }
                if $0.sizeBytes != $1.sizeBytes {
                    return $0.sizeBytes > $1.sizeBytes
                }
                return $0.key < $1.key
            }
        var evict: [String] = []
        for entry in candidates {
            if total <= limitBytes { break }
            evict.append(entry.key)
            total -= max(0, entry.sizeBytes)
        }
        return evict
    }
}

// MARK: - Dọn lịch sử / xoá toàn bộ

/// Kết quả một lượt dọn lịch sử theo retention, để báo đúng số đã xoá.
public struct SGHistoryPruneResult: Equatable, Sendable {
    public var conversations: Int
    public var jobs: Int
    public var auditEntries: Int

    public init(conversations: Int = 0, jobs: Int = 0, auditEntries: Int = 0) {
        self.conversations = conversations
        self.jobs = jobs
        self.auditEntries = auditEntries
    }

    public var total: Int { conversations + jobs + auditEntries }
}

/// Kế hoạch xoá toàn bộ dữ liệu Business. Logic thuần: tầng app đưa
/// danh sách khoá UserDefaults hiện có, nhận lại đúng các khoá thuộc
/// Business để xoá — không chạm cài đặt của Telegram/Swiftgram gốc.
public enum SGBusinessDataWipe {
    /// Mọi khoá UserDefaults của Business Suite đều mang tiền tố này
    /// (flags, rules, AI, campaign, Fanpage, push, privacy...).
    public static let defaultsKeyPrefix = "sg.business."

    public static func defaultsKeysToRemove(from allKeys: [String]) -> [String] {
        allKeys.filter { $0.hasPrefix(defaultsKeyPrefix) }.sorted()
    }

    /// Cụm từ người dùng phải gõ để xác nhận xoá toàn bộ. So khớp không
    /// phân biệt hoa/thường và khoảng trắng thừa, nhưng phải đủ chữ:
    /// một lần chạm nhầm không bao giờ xoá được dữ liệu.
    public static let confirmationPhrase = "XOA DU LIEU"

    public static func isConfirmationValid(_ text: String) -> Bool {
        let normalized = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return normalized == confirmationPhrase
    }
}

/// Tóm tắt quyền riêng tư truyền vào giao diện: cài đặt hiện tại, dung
/// lượng cache thật, loại xác thực máy có (Face ID/Touch ID/mật mã),
/// và có phải xác thực ngay khi mở Business Suite lần này không.
public struct SGPrivacySummary: Equatable, Sendable {
    public var settings: SGPrivacySettings
    public var cacheUsage: SGMediaCacheUsage
    /// "Face ID", "Touch ID", "mật mã máy" hoặc nil nếu máy chưa đặt
    /// mật mã/không xác thực được (khi đó không cho bật khoá).
    public var authenticationLabel: String?
    public var lockRequiredAtEntry: Bool

    public init(
        settings: SGPrivacySettings = SGPrivacySettings(),
        cacheUsage: SGMediaCacheUsage = SGMediaCacheUsage(),
        authenticationLabel: String? = nil,
        lockRequiredAtEntry: Bool = false
    ) {
        self.settings = settings
        self.cacheUsage = cacheUsage
        self.authenticationLabel = authenticationLabel
        self.lockRequiredAtEntry = lockRequiredAtEntry
    }
}
