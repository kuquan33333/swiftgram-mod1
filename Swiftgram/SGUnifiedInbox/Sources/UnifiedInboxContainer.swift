import Foundation
import SGBusinessCore

/// Cách tab Chat trình bày nội dung dưới hàng lọc nền tảng.
///
/// Điểm quan trọng để không phá Swiftgram gốc: lọc Telegram luôn dùng
/// ChatListController gốc. Lọc Tất cả khi chưa kết nối Zalo/Facebook cũng dùng
/// danh sách gốc, nên người dùng cũ không thấy thay đổi hành vi. Chỉ khi đã có
/// tài khoản ngoài Telegram mới hiện danh sách tóm tắt chung.
public enum SGUnifiedInboxPresentation: Equatable, Sendable {
    case nativeTelegram
    case unifiedSummary
}

/// Đích mở chat khi bấm một dòng hộp thư. Tầng TelegramUI chỉ xử lý `.telegram`,
/// Zalo/Facebook mở màn hình của module tương ứng; không giả lập peer Telegram.
public enum SGUnifiedInboxRoute: Equatable, Sendable {
    case telegram(accountID: String, peerID: Int64)
    case zalo(SGConversationKey)
    case facebookPage(SGConversationKey)
    case facebookPersonal(SGConversationKey)
}

public struct SGInboxFilterChip: Equatable, Sendable, Identifiable {
    public var filter: SGInboxPlatformFilter
    public var title: String
    public var unreadBadge: Int
    public var isSelected: Bool

    public var id: String { filter.rawValue }

    public init(filter: SGInboxPlatformFilter, unreadBadge: Int, isSelected: Bool) {
        self.filter = filter
        self.title = filter.title
        self.unreadBadge = max(0, unreadBadge)
        self.isSelected = isSelected
    }
}

/// Container logic cho tab Chat: giữ store, bộ lọc đang chọn, truy vấn phụ,
/// badge từng nền tảng và quyết định native/unified. Không chứa UIKit/SwiftUI,
/// nên patch TelegramUI sau này chỉ là lớp vỏ mỏng gắn hàng lọc + danh sách.
public struct SGUnifiedInboxContainer: Sendable {
    public private(set) var store: SGUnifiedInboxStore
    public private(set) var selectedFilter: SGInboxPlatformFilter
    public var searchText: String
    public var onlyUnread: Bool
    public var onlyNeedsReply: Bool
    public var account: SGAccountKey?
    public var tag: String?

    public init(
        store: SGUnifiedInboxStore = SGUnifiedInboxStore(),
        selectedFilter: SGInboxPlatformFilter = .all
    ) {
        self.store = store
        self.selectedFilter = selectedFilter
        self.searchText = ""
        self.onlyUnread = false
        self.onlyNeedsReply = false
        self.account = nil
        self.tag = nil
    }

    public var query: SGInboxQuery {
        SGInboxQuery(
            platform: selectedFilter,
            searchText: searchText,
            onlyUnread: onlyUnread,
            onlyNeedsReply: onlyNeedsReply,
            account: account,
            tag: tag
        )
    }

    public var hasExternalConversations: Bool {
        store.allItems.contains { $0.key.account.platform != .telegram }
    }

    /// `hasExternalAccounts` lấy từ sổ tài khoản Business, không suy ra chỉ từ
    /// hội thoại: nick Zalo mới kết nối chưa có tin vẫn phải hiện lọc Zalo rỗng
    /// kèm gợi ý, thay vì âm thầm quay về danh sách Telegram.
    public func presentation(hasExternalAccounts: Bool) -> SGUnifiedInboxPresentation {
        switch selectedFilter {
        case .telegram:
            return .nativeTelegram
        case .all:
            return hasExternalAccounts || hasExternalConversations ? .unifiedSummary : .nativeTelegram
        case .zalo, .facebook:
            return .unifiedSummary
        }
    }

    public mutating func select(_ filter: SGInboxPlatformFilter) {
        selectedFilter = filter
        // Lọc theo một nick cụ thể của nền tảng khác sẽ làm danh sách rỗng khó hiểu.
        if let account, !filter.matches(account.platform) {
            self.account = nil
        }
    }

    @discardableResult
    public mutating func apply(_ changes: [SGInboxChange]) -> SGInboxApplyResult {
        store.apply(changes)
    }

    public func page(offset: Int = 0, limit: Int = 50) -> SGInboxPage {
        store.page(query: query, offset: offset, limit: limit)
    }

    public func filterChips() -> [SGInboxFilterChip] {
        SGInboxPlatformFilter.allCases.map { filter in
            SGInboxFilterChip(
                filter: filter,
                unreadBadge: SGInboxLogic.unreadBadge(store.allItems, filter: filter),
                isSelected: filter == selectedFilter
            )
        }
    }

    /// Badge tab Chat không cộng trùng Telegram: khi TelegramUI đã có badge gốc,
    /// chỉ cộng chưa đọc Zalo/Facebook từ store. Khi chưa nối badge gốc, dùng
    /// toàn bộ store làm dự phòng.
    public func tabBadge(nativeTelegramBadge: Int?) -> Int {
        let external = store.allItems
            .filter { $0.key.account.platform != .telegram }
        let externalBadge = SGInboxLogic.unreadBadge(external)
        if let nativeTelegramBadge {
            return max(0, nativeTelegramBadge) + externalBadge
        }
        return store.unreadBadge
    }

    public static func route(for summary: SGConversationSummary) -> SGUnifiedInboxRoute? {
        switch summary.key.account.platform {
        case .telegram:
            guard let peerID = Int64(summary.key.remoteConversationID), peerID != 0 else {
                return nil
            }
            return .telegram(accountID: summary.key.account.localAccountID, peerID: peerID)
        case .zalo:
            return .zalo(summary.key)
        case .facebookPage:
            return .facebookPage(summary.key)
        case .facebookPersonal:
            return .facebookPersonal(summary.key)
        }
    }
}
