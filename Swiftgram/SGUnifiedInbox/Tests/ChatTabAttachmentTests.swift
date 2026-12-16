import XCTest
import SGBusinessCore
@testable import SGUnifiedInbox

final class ChatTabAttachmentTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func summary(
        platform: SGPlatform,
        accountID: String,
        conversationID: String,
        unread: Int = 0,
        muted: Bool = false
    ) -> SGConversationSummary {
        SGConversationSummary(
            key: SGConversationKey(
                account: SGAccountKey(platform: platform, localAccountID: accountID),
                remoteConversationID: conversationID
            ),
            title: conversationID,
            lastMessageAt: now,
            unreadCount: unread,
            isMuted: muted
        )
    }

    private func attachment(
        items: [SGConversationSummary] = [],
        hasExternalAccounts: Bool = false,
        nativeBadge: Int? = nil
    ) -> SGChatTabAttachment {
        SGChatTabAttachment(
            container: SGUnifiedInboxContainer(store: SGUnifiedInboxStore(items: items)),
            hasExternalAccounts: hasExternalAccounts,
            nativeTelegramBadge: nativeBadge
        )
    }

    func testNoExternalAccountKeepsNativeChatList() {
        var adapter = attachment(items: [
            summary(platform: .telegram, accountID: "acc-1", conversationID: "1", unread: 2),
        ], nativeBadge: 2)
        XCTAssertEqual(adapter.state.content, .nativeChatList)
        XCTAssertEqual(adapter.state.tabBadgeValue, "2")

        // Lọc riêng Zalo vẫn hiện danh sách chung (rỗng + gợi ý kết nối).
        XCTAssertEqual(adapter.select(.zalo).content, .unifiedSummary)
        XCTAssertEqual(adapter.select(.telegram).content, .nativeChatList)
        XCTAssertEqual(adapter.select(.all).content, .nativeChatList)
    }

    func testExternalAccountSwitchesAllToUnifiedButTelegramStaysNative() {
        var adapter = attachment(hasExternalAccounts: true)
        XCTAssertEqual(adapter.state.content, .unifiedSummary)
        XCTAssertEqual(adapter.select(.telegram).content, .nativeChatList)
        XCTAssertEqual(adapter.select(.facebook).content, .unifiedSummary)

        // Ngắt hết nick ngoài khi đang lọc Facebook: vẫn ở danh sách chung,
        // quay về Tất cả mới trở lại danh sách gốc.
        XCTAssertEqual(adapter.setHasExternalAccounts(false).content, .unifiedSummary)
        XCTAssertEqual(adapter.select(.all).content, .nativeChatList)
    }

    func testBadgeNeverDoubleCountsTelegramAndNilWhenZero() {
        var adapter = attachment(items: [
            summary(platform: .telegram, accountID: "acc-1", conversationID: "1", unread: 4),
            summary(platform: .zalo, accountID: "shop", conversationID: "z1", unread: 3),
            summary(platform: .zalo, accountID: "shop", conversationID: "z2", unread: 50, muted: true),
        ], hasExternalAccounts: true, nativeBadge: 4)
        XCTAssertEqual(adapter.state.tabBadgeValue, "7")
        XCTAssertEqual(adapter.state.chips.first { $0.filter == .zalo }?.unreadBadge, 3)
        XCTAssertEqual(adapter.state.chips.first { $0.filter == .all }?.isSelected, true)

        adapter = attachment(nativeBadge: 0)
        XCTAssertNil(adapter.state.tabBadgeValue)
        XCTAssertNil(adapter.setNativeTelegramBadge(-5).tabBadgeValue)
    }

    func testApplyChangesUpdatesContentAndBadge() {
        var adapter = attachment(nativeBadge: 1)
        let zalo = summary(platform: .zalo, accountID: "shop", conversationID: "z1", unread: 2)
        let state = adapter.apply([.upsert(zalo)])
        // Có hội thoại ngoài Telegram thì Tất cả chuyển sang danh sách chung
        // kể cả khi sổ tài khoản chưa kịp báo hasExternalAccounts.
        XCTAssertEqual(state.content, .unifiedSummary)
        XCTAssertEqual(state.tabBadgeValue, "3")

        let removed = adapter.apply([.remove(zalo.key)])
        XCTAssertEqual(removed.content, .nativeChatList)
        XCTAssertEqual(removed.tabBadgeValue, "1")
    }

    func testTelegramAccountSwitchDropsStaleSummariesOnly() {
        var adapter = attachment(items: [
            summary(platform: .telegram, accountID: "acc-1", conversationID: "1", unread: 5),
            summary(platform: .telegram, accountID: "acc-2", conversationID: "2", unread: 1),
            summary(platform: .zalo, accountID: "shop", conversationID: "z1", unread: 3),
        ], hasExternalAccounts: true)
        adapter.setSearchText("khách cũ")

        let state = adapter.telegramAccountSwitched(to: "acc-2")
        XCTAssertEqual(adapter.container.store.count, 2)
        XCTAssertNil(adapter.container.store.item(for: SGConversationKey(
            account: SGAccountKey(platform: .telegram, localAccountID: "acc-1"),
            remoteConversationID: "1"
        )))
        XCTAssertEqual(adapter.container.searchText, "")
        XCTAssertEqual(state.content, .unifiedSummary)
        // Chưa nối badge gốc: badge = tổng store còn lại (1 Telegram + 3 Zalo).
        XCTAssertEqual(state.tabBadgeValue, "4")

        // Route lấy từ store hiện tại: dòng của nick cũ đã bị xoá thì
        // không mở được nữa, dòng còn lại mở đúng nick/nền tảng.
        XCTAssertNil(adapter.route(for: summary(
            platform: .telegram, accountID: "acc-1", conversationID: "1")))
        XCTAssertEqual(
            adapter.route(for: summary(
                platform: .zalo, accountID: "shop", conversationID: "z1")),
            .zalo(SGConversationKey(
                account: SGAccountKey(platform: .zalo, localAccountID: "shop"),
                remoteConversationID: "z1")))
        XCTAssertEqual(adapter.page().totalCount, 2)

        let loggedOut = adapter.telegramAccountLoggedOut(accountID: "acc-2")
        XCTAssertEqual(adapter.container.store.count, 1)
        XCTAssertEqual(loggedOut.tabBadgeValue, "3")
        XCTAssertEqual(adapter.telegramAccountLoggedOut(accountID: "  ").tabBadgeValue, "3")
    }
}
