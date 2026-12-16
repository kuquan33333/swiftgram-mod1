import Foundation
import SGBusinessCore

/// Bộ lọc nền tảng ở đầu tab Chat. Facebook gộp Fanpage và cá nhân ở tầng giao diện,
/// nhưng dữ liệu bên dưới vẫn tách `facebookPage` / `facebookPersonal`.
public enum SGInboxPlatformFilter: String, CaseIterable, Codable, Sendable {
    case all
    case telegram
    case zalo
    case facebook

    public var title: String {
        switch self {
        case .all: return "Tất cả"
        case .telegram: return "Telegram"
        case .zalo: return "Zalo"
        case .facebook: return "Facebook"
        }
    }

    public func matches(_ platform: SGPlatform) -> Bool {
        switch self {
        case .all:
            return true
        case .telegram:
            return platform == .telegram
        case .zalo:
            return platform == .zalo
        case .facebook:
            return platform == .facebookPage || platform == .facebookPersonal
        }
    }
}

/// Điều kiện lọc phụ, kết hợp được với bộ lọc nền tảng và tìm kiếm.
public struct SGInboxQuery: Equatable, Sendable {
    public var platform: SGInboxPlatformFilter
    public var searchText: String
    public var onlyUnread: Bool
    public var onlyNeedsReply: Bool
    public var account: SGAccountKey?
    public var tag: String?

    public init(
        platform: SGInboxPlatformFilter = .all,
        searchText: String = "",
        onlyUnread: Bool = false,
        onlyNeedsReply: Bool = false,
        account: SGAccountKey? = nil,
        tag: String? = nil
    ) {
        self.platform = platform
        self.searchText = searchText
        self.onlyUnread = onlyUnread
        self.onlyNeedsReply = onlyNeedsReply
        self.account = account
        self.tag = tag
    }
}

public struct SGInboxPage: Equatable, Sendable {
    public let items: [SGConversationSummary]
    public let totalCount: Int
    public let offset: Int
    public let limit: Int

    public var hasMore: Bool { offset + items.count < totalCount }
    public var nextOffset: Int? { hasMore ? offset + items.count : nil }
}

/// Logic hộp thư chung thuần Foundation: lọc, tìm, sắp xếp, phân trang và badge.
/// Không giữ lịch sử chat, chỉ làm việc trên `SGConversationSummary`.
public enum SGInboxLogic {
    public static func sorted(_ items: [SGConversationSummary]) -> [SGConversationSummary] {
        items.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            if lhs.lastMessageAt != rhs.lastMessageAt { return lhs.lastMessageAt > rhs.lastMessageAt }
            let titleOrder = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
            if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
            return lhs.key.description < rhs.key.description
        }
    }

    public static func filtered(_ items: [SGConversationSummary], query: SGInboxQuery) -> [SGConversationSummary] {
        let needle = normalize(query.searchText)
        let wantedTag = query.tag.map(normalize)
        return sorted(items.filter { item in
            guard query.platform.matches(item.key.account.platform) else { return false }
            if query.onlyUnread && item.unreadCount == 0 { return false }
            if query.onlyNeedsReply && !item.needsReply { return false }
            if let account = query.account, item.key.account != account { return false }
            if let wantedTag, !wantedTag.isEmpty,
               !item.tags.contains(where: { normalize($0) == wantedTag }) { return false }
            if !needle.isEmpty && !searchableText(item).contains(needle) { return false }
            return true
        })
    }

    public static func page(
        _ items: [SGConversationSummary],
        query: SGInboxQuery = SGInboxQuery(),
        offset: Int = 0,
        limit: Int = 50
    ) -> SGInboxPage {
        let all = filtered(items, query: query)
        let safeOffset = min(max(0, offset), all.count)
        let safeLimit = max(1, limit)
        let end = min(all.count, safeOffset + safeLimit)
        return SGInboxPage(
            items: Array(all[safeOffset..<end]),
            totalCount: all.count,
            offset: safeOffset,
            limit: safeLimit
        )
    }

    /// Badge tab Chat: tổng chưa đọc cần xử lý. Mặc định bỏ hội thoại đã tắt thông báo
    /// để nhóm ồn không làm badge phình lên.
    public static func unreadBadge(_ items: [SGConversationSummary], includingMuted: Bool = false) -> Int {
        items.reduce(0) { total, item in
            total + ((includingMuted || !item.isMuted) ? item.unreadCount : 0)
        }
    }

    public static func unreadBadge(
        _ items: [SGConversationSummary],
        filter: SGInboxPlatformFilter,
        includingMuted: Bool = false
    ) -> Int {
        unreadBadge(items.filter { filter.matches($0.key.account.platform) }, includingMuted: includingMuted)
    }

    public static func needsReplyCount(_ items: [SGConversationSummary]) -> Int {
        items.filter { $0.needsReply && !$0.isMuted }.count
    }

    /// Chuẩn hoá tìm kiếm tiếng Việt: bỏ dấu, thường hoá, gộp khoảng trắng.
    public static func normalize(_ text: String) -> String {
        let folded = text.folding(
            options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
            locale: Locale(identifier: "vi_VN")
        )
        return folded
            .lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func searchableText(_ item: SGConversationSummary) -> String {
        normalize(
            [
                item.title,
                item.lastMessagePreview,
                item.key.remoteConversationID,
                item.key.account.localAccountID,
                item.tags.joined(separator: " "),
            ].joined(separator: " ")
        )
    }
}

/// Một thay đổi hộp thư. Nhiều sự kiện đến gần nhau được gộp trước khi cập nhật giao diện.
public enum SGInboxChange: Equatable, Sendable {
    case upsert(SGConversationSummary)
    case remove(SGConversationKey)

    public var key: SGConversationKey {
        switch self {
        case .upsert(let item): return item.key
        case .remove(let key): return key
        }
    }
}

/// Bộ gộp cập nhật theo lô: cùng một hội thoại chỉ giữ thay đổi mới nhất.
/// Tầng giao diện gọi `flush()` theo nhịp ngắn (ví dụ 100–250 ms) để tránh reload liên tục.
public struct SGInboxBatchAccumulator: Sendable {
    private var pending: [SGConversationKey: SGInboxChange] = [:]
    private var order: [SGConversationKey] = []

    public init() {}

    public var pendingCount: Int { pending.count }
    public var isEmpty: Bool { pending.isEmpty }

    public mutating func add(_ change: SGInboxChange) {
        if pending[change.key] == nil {
            order.append(change.key)
        }
        pending[change.key] = change
    }

    public mutating func add(contentsOf changes: [SGInboxChange]) {
        for change in changes { add(change) }
    }

    public mutating func flush() -> [SGInboxChange] {
        let result = order.compactMap { pending[$0] }
        pending.removeAll(keepingCapacity: true)
        order.removeAll(keepingCapacity: true)
        return result
    }
}

public struct SGInboxApplyResult: Equatable, Sendable {
    public let inserted: Int
    public let updated: Int
    public let removed: Int
    public let unreadBadge: Int
}

/// Kho tóm tắt hộp thư trong bộ nhớ. Adapter Telegram/Zalo/Facebook đẩy thay đổi vào đây,
/// giao diện chỉ đọc qua `page(query:offset:limit:)`.
public struct SGUnifiedInboxStore: Sendable {
    private var itemsByKey: [SGConversationKey: SGConversationSummary] = [:]

    public init(items: [SGConversationSummary] = []) {
        for item in items {
            itemsByKey[item.key] = item
        }
    }

    public var count: Int { itemsByKey.count }
    public var allItems: [SGConversationSummary] { SGInboxLogic.sorted(Array(itemsByKey.values)) }
    public var unreadBadge: Int { SGInboxLogic.unreadBadge(Array(itemsByKey.values)) }

    public func item(for key: SGConversationKey) -> SGConversationSummary? {
        itemsByKey[key]
    }

    public func page(query: SGInboxQuery = SGInboxQuery(), offset: Int = 0, limit: Int = 50) -> SGInboxPage {
        SGInboxLogic.page(Array(itemsByKey.values), query: query, offset: offset, limit: limit)
    }

    @discardableResult
    public mutating func apply(_ changes: [SGInboxChange]) -> SGInboxApplyResult {
        var inserted = 0
        var updated = 0
        var removed = 0
        for change in changes {
            switch change {
            case .upsert(let item):
                if itemsByKey[item.key] == nil { inserted += 1 } else { updated += 1 }
                itemsByKey[item.key] = item
            case .remove(let key):
                if itemsByKey.removeValue(forKey: key) != nil { removed += 1 }
            }
        }
        return SGInboxApplyResult(
            inserted: inserted,
            updated: updated,
            removed: removed,
            unreadBadge: unreadBadge
        )
    }

    @discardableResult
    public mutating func markRead(_ key: SGConversationKey) -> Bool {
        guard var item = itemsByKey[key] else { return false }
        item.unreadCount = 0
        item.needsReply = false
        itemsByKey[key] = item
        return true
    }

    @discardableResult
    public mutating func setPinned(_ key: SGConversationKey, pinned: Bool) -> Bool {
        guard var item = itemsByKey[key] else { return false }
        item.isPinned = pinned
        itemsByKey[key] = item
        return true
    }

    @discardableResult
    public mutating func setMuted(_ key: SGConversationKey, muted: Bool) -> Bool {
        guard var item = itemsByKey[key] else { return false }
        item.isMuted = muted
        itemsByKey[key] = item
        return true
    }
}
