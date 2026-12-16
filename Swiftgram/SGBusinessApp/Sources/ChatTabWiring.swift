import Foundation
import SGBusinessCore
import SGUnifiedInbox

/// API hộp thư chung tab Chat cho lớp vỏ TelegramUI.
///
/// Một chủ sở hữu duy nhất (`SGBusinessApp.chatTabAttachment`) dưới
/// `inboxLock`: listener Zalo/Facebook và đồng bộ Telegram đẩy tóm tắt
/// qua `applyInboxChanges`, lớp vỏ chỉ đọc state/page và báo sự kiện
/// chạm chip/badge gốc/đổi nick qua các hàm dưới đây. Mọi hàm đều an
/// toàn gọi từ luồng chính hay luồng nền.
///
/// Lớp vỏ KHÔNG thay `ChatListController` trong mảng tab và không chèn
/// peer giả vào Postbox: `state.content == .nativeChatList` thì hiện
/// danh sách gốc, `.unifiedSummary` thì hiện `chatTabPage()` đè lên
/// vùng nội dung, badge tab gán `state.tabBadgeValue`, chạm dòng mở
/// theo `chatTabRoute(for:)`. Công thức patch đầy đủ:
/// docs/swiftgram-muse/17-telegram-sender-and-chat-tab.md.
extension SGBusinessApp {
    private func withChatTab<T>(_ body: (inout SGChatTabAttachment) -> T) -> T {
        inboxLock.lock()
        defer { inboxLock.unlock() }
        // Sổ tài khoản có thể đổi ngoài đường inbox (kết nối/ngắt nick
        // trong Cài đặt): đồng bộ lại trước mỗi lần đọc/ghi state.
        chatTabAttachment.setHasExternalAccounts(hasExternalBusinessAccountsLocked())
        return body(&chatTabAttachment)
    }

    /// Ảnh chụp render hiện tại: chip lọc + badge từng nền tảng,
    /// nội dung native/unified, badge tab không cộng trùng Telegram.
    public func chatTabState() -> SGChatTabAttachmentState {
        withChatTab { $0.state }
    }

    /// Người dùng chạm chip Tất cả/Telegram/Zalo/Facebook.
    @discardableResult
    public func selectChatTabFilter(
        _ filter: SGInboxPlatformFilter
    ) -> SGChatTabAttachmentState {
        withChatTab { $0.select(filter) }
    }

    /// Tìm kiếm phụ trong danh sách chung (không đụng tìm kiếm gốc).
    @discardableResult
    public func setChatTabSearchText(_ text: String) -> SGChatTabAttachmentState {
        withChatTab { $0.setSearchText(text) }
    }

    /// Badge Telegram gốc đổi: lớp vỏ đọc từ
    /// `chatListController.tabBarItem.badgeValue` rồi báo vào đây.
    /// Truyền nil khi chưa nối được để dùng tổng trong store.
    @discardableResult
    public func setChatTabNativeTelegramBadge(
        _ value: Int?
    ) -> SGChatTabAttachmentState {
        withChatTab { $0.setNativeTelegramBadge(value) }
    }

    /// Trang hội thoại danh sách chung theo lọc/tìm kiếm hiện tại.
    public func chatTabPage(offset: Int = 0, limit: Int = 50) -> SGInboxPage {
        withChatTab { $0.page(offset: offset, limit: limit) }
    }

    /// Route mở đúng nền tảng/nick cho dòng vừa chạm; nil nếu dòng đã
    /// cũ (đổi nick, hội thoại bị xoá) — lớp vỏ chỉ cần reload trang.
    public func chatTabRoute(
        for summary: SGConversationSummary
    ) -> SGUnifiedInboxRoute? {
        withChatTab { $0.route(for: summary) }
    }

    /// Chuyển nick Telegram đang active (`String(account.id.int64)`,
    /// nil khi không còn nick): bỏ tóm tắt Telegram của nick cũ khỏi
    /// hộp thư chung và store gương, giữ Zalo/Facebook + bộ lọc.
    @discardableResult
    public func telegramAccountSwitched(
        to accountID: String?
    ) -> SGChatTabAttachmentState {
        inboxLock.lock()
        defer { inboxLock.unlock() }
        let staleKeys = inboxStore.allItems
            .filter {
                $0.key.account.platform == .telegram
                    && $0.key.account.localAccountID
                        != accountID?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .map(\.key)
        inboxStore.apply(staleKeys.map(SGInboxChange.remove))
        chatTabAttachment.setHasExternalAccounts(hasExternalBusinessAccountsLocked())
        return chatTabAttachment.telegramAccountSwitched(to: accountID)
    }

    /// Đăng xuất một nick Telegram: xoá tóm tắt của đúng nick đó ở cả
    /// hai store, đồng thời huỷ sender nếu đó là nick đang gửi (lớp vỏ
    /// đăng ký lại sender cho nick mới sau khi chuyển).
    @discardableResult
    public func telegramAccountLoggedOut(
        accountID: String
    ) -> SGChatTabAttachmentState {
        inboxLock.lock()
        defer { inboxLock.unlock() }
        let cleanID = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        let keys = inboxStore.allItems
            .filter {
                $0.key.account.platform == .telegram
                    && $0.key.account.localAccountID == cleanID
            }
            .map(\.key)
        inboxStore.apply(keys.map(SGInboxChange.remove))
        chatTabAttachment.setHasExternalAccounts(hasExternalBusinessAccountsLocked())
        return chatTabAttachment.telegramAccountLoggedOut(accountID: accountID)
    }
}
