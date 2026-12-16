import Foundation
import SGBusinessCore

/// Nội dung tab Chat hiển thị dưới hàng lọc nền tảng.
///
/// `nativeChatList` nghĩa là giữ nguyên `ChatListController` gốc của
/// Swiftgram/Telegram (tìm kiếm, stories, soạn tin, badge, chuyển tài khoản
/// đều đi qua controller đó). Adapter này không bao giờ yêu cầu thay
/// controller trong mảng tab; lớp vỏ TelegramUI chỉ ẩn/hiện danh sách tóm
/// tắt chung đè lên vùng nội dung khi trạng thái là `unifiedSummary`.
public enum SGChatTabContent: Equatable, Sendable {
    case nativeChatList
    case unifiedSummary
}

/// Ảnh chụp trạng thái để lớp vỏ TelegramUI render trong một lần cập nhật:
/// hàng chip lọc, nội dung cần hiện và badge tab.
///
/// `tabBadgeValue` theo đúng quy ước `UITabBarItem.badgeValue`: `nil` khi
/// không có chưa đọc, ngược lại là chuỗi số. Lớp vỏ chỉ gán giá trị này,
/// không tự cộng badge Telegram gốc với badge trong store (tránh cộng trùng).
public struct SGChatTabAttachmentState: Equatable, Sendable {
    public let selectedFilter: SGInboxPlatformFilter
    public let content: SGChatTabContent
    public let chips: [SGInboxFilterChip]
    public let tabBadgeValue: String?

    public init(
        selectedFilter: SGInboxPlatformFilter,
        content: SGChatTabContent,
        chips: [SGInboxFilterChip],
        tabBadgeValue: String?
    ) {
        self.selectedFilter = selectedFilter
        self.content = content
        self.chips = chips
        self.tabBadgeValue = tabBadgeValue
    }
}

/// Adapter điểm nối tab Chat: bọc `SGUnifiedInboxContainer` cùng hai tín hiệu
/// chỉ tầng TelegramUI mới biết — đã kết nối nick Zalo/Facebook hay chưa và
/// badge Telegram gốc hiện tại.
///
/// Thuần Foundation, không import UIKit/ChatListUI/TelegramCore: mọi quyết
/// định hiển thị test được trên Linux, còn patch TelegramUI sau này chỉ là
/// lớp vỏ mỏng (gắn hàng lọc, ẩn/hiện danh sách chung, gán badge, mở route).
/// Xem `docs/swiftgram-muse/16-chat-tab-attachment-audit.md` để biết vì sao
/// chưa patch trực tiếp TelegramUI và công thức patch khi có code nhánh đích.
public struct SGChatTabAttachment: Sendable {
    public private(set) var container: SGUnifiedInboxContainer
    public private(set) var hasExternalAccounts: Bool
    public private(set) var nativeTelegramBadge: Int?

    public init(
        container: SGUnifiedInboxContainer = SGUnifiedInboxContainer(),
        hasExternalAccounts: Bool = false,
        nativeTelegramBadge: Int? = nil
    ) {
        self.container = container
        self.hasExternalAccounts = hasExternalAccounts
        self.nativeTelegramBadge = nativeTelegramBadge.map { max(0, $0) }
    }

    public var state: SGChatTabAttachmentState {
        let content: SGChatTabContent
        switch container.presentation(hasExternalAccounts: hasExternalAccounts) {
        case .nativeTelegram:
            content = .nativeChatList
        case .unifiedSummary:
            content = .unifiedSummary
        }
        let badge = container.tabBadge(nativeTelegramBadge: nativeTelegramBadge)
        return SGChatTabAttachmentState(
            selectedFilter: container.selectedFilter,
            content: content,
            chips: container.filterChips(),
            tabBadgeValue: badge > 0 ? String(badge) : nil
        )
    }

    /// Người dùng chạm một chip lọc. Lọc Telegram luôn quay về danh sách gốc;
    /// lọc Tất cả khi chưa có nick ngoài Telegram cũng vậy.
    @discardableResult
    public mutating func select(_ filter: SGInboxPlatformFilter) -> SGChatTabAttachmentState {
        container.select(filter)
        return state
    }

    /// Tìm kiếm phụ trong danh sách chung (không đụng tìm kiếm gốc của
    /// ChatListController, vốn chỉ hoạt động ở nội dung `nativeChatList`).
    @discardableResult
    public mutating func setSearchText(_ text: String) -> SGChatTabAttachmentState {
        container.searchText = text
        return state
    }

    /// Adapter Telegram/Zalo/Facebook đẩy thay đổi tóm tắt vào. Lớp vỏ nên
    /// gộp sự kiện 100–250 ms (xem `SGInboxBatchAccumulator`) rồi mới gọi.
    @discardableResult
    public mutating func apply(_ changes: [SGInboxChange]) -> SGChatTabAttachmentState {
        container.apply(changes)
        return state
    }

    /// Sổ tài khoản Business báo đã kết nối/ngắt nick Zalo/Facebook.
    /// Ngắt hết nick ngoài trong lúc đang lọc Tất cả thì quay về danh sách
    /// gốc; đang lọc riêng Zalo/Facebook thì vẫn hiện danh sách chung rỗng
    /// kèm gợi ý kết nối, không âm thầm nhảy về Telegram.
    @discardableResult
    public mutating func setHasExternalAccounts(_ value: Bool) -> SGChatTabAttachmentState {
        hasExternalAccounts = value
        return state
    }

    /// Badge Telegram gốc đổi (đọc từ `chatListController.tabBarItem`).
    /// Truyền `nil` khi chưa nối được badge gốc để dùng tổng trong store.
    @discardableResult
    public mutating func setNativeTelegramBadge(_ value: Int?) -> SGChatTabAttachmentState {
        nativeTelegramBadge = value.map { max(0, $0) }
        return state
    }

    /// Chuyển nick Telegram: bỏ tóm tắt Telegram của nick cũ để hộp thư chung
    /// không lẫn hội thoại hai nick, giữ nguyên Zalo/Facebook và bộ lọc đang
    /// xem. Tìm kiếm phụ được xoá vì nó thuộc ngữ cảnh nick cũ.
    /// `accountID` nil/rỗng nghĩa là không còn nick Telegram nào đang active.
    @discardableResult
    public mutating func telegramAccountSwitched(to accountID: String?) -> SGChatTabAttachmentState {
        let activeID = accountID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let staleKeys = container.store.allItems
            .filter { item in
                item.key.account.platform == .telegram
                    && item.key.account.localAccountID != activeID
            }
            .map(\.key)
        container.apply(staleKeys.map(SGInboxChange.remove))
        container.searchText = ""
        return state
    }

    /// Trang hội thoại của bộ lọc/tìm kiếm hiện tại để lớp vỏ render
    /// danh sách chung. Chỉ gọi khi `state.content == .unifiedSummary`;
    /// nội dung native dùng danh sách gốc của ChatListController.
    public func page(offset: Int = 0, limit: Int = 50) -> SGInboxPage {
        container.page(offset: offset, limit: limit)
    }

    /// Route mở chat cho một dòng vừa chạm, kiểm tra lại theo store
    /// hiện tại: dòng cũ còn trên màn hình sau khi đổi/đăng xuất nick
    /// hoặc hội thoại đã bị xoá thì trả nil thay vì mở nhầm tài khoản.
    /// Route lấy từ bản tóm tắt mới nhất trong store, không tin bản
    /// sao giao diện đang giữ.
    public func route(for summary: SGConversationSummary) -> SGUnifiedInboxRoute? {
        guard let current = container.store.item(for: summary.key) else {
            return nil
        }
        return SGUnifiedInboxContainer.route(for: current)
    }

    /// Đăng xuất một nick Telegram: xoá tóm tắt của đúng nick đó.
    @discardableResult
    public mutating func telegramAccountLoggedOut(accountID: String) -> SGChatTabAttachmentState {
        let cleanID = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else { return state }
        let keys = container.store.allItems
            .filter {
                $0.key.account.platform == .telegram
                    && $0.key.account.localAccountID == cleanID
            }
            .map(\.key)
        container.apply(keys.map(SGInboxChange.remove))
        return state
    }
}
