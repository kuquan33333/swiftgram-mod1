import XCTest
import SGBusinessCore
@testable import SGUnifiedInbox

final class TelegramInboxAdapterTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func snapshot(
        accountID: String = "acc-1",
        peerID: Int64 = 123,
        kind: SGConversationKind = .direct,
        title: String = "Minh Hằng",
        preview: String = "Còn hàng không ạ?",
        unread: Int = 2,
        muted: Bool = false
    ) -> SGTelegramConversationSnapshot {
        SGTelegramConversationSnapshot(
            accountID: accountID,
            peerID: peerID,
            kind: kind,
            title: title,
            lastMessagePreview: preview,
            lastMessageAt: now,
            unreadCount: unread,
            isMuted: muted
        )
    }

    func testSummaryKeepsAccountAndPeerIdentity() throws {
        let summary = try XCTUnwrap(SGTelegramInboxAdapter.summary(from: snapshot(peerID: -100123)))
        XCTAssertEqual(summary.key.account, SGAccountKey(platform: .telegram, localAccountID: "acc-1"))
        XCTAssertEqual(summary.key.remoteConversationID, "-100123")
        XCTAssertTrue(summary.needsReply)
        XCTAssertEqual(
            SGUnifiedInboxContainer.route(for: summary),
            .telegram(accountID: "acc-1", peerID: -100123)
        )
    }

    func testInvalidIdentityIsDroppedAndPreviewIsBounded() {
        XCTAssertNil(SGTelegramInboxAdapter.summary(from: snapshot(accountID: "  ")))
        XCTAssertNil(SGTelegramInboxAdapter.summary(from: snapshot(peerID: 0)))

        let long = SGTelegramInboxAdapter.summary(
            from: snapshot(preview: String(repeating: "a ", count: 200), unread: -3)
        )
        XCTAssertEqual(long?.lastMessagePreview.count, SGTelegramInboxAdapter.previewLimit)
        XCTAssertEqual(long?.unreadCount, 0)
        XCTAssertEqual(long?.needsReply, false)
    }

    func testChannelUnreadDoesNotNeedReplyByDefault() {
        let summary = SGTelegramInboxAdapter.summary(from: snapshot(kind: .channel, unread: 9))
        XCTAssertEqual(summary?.needsReply, false)
    }

    func testDiffOnlyEmitsChangedAndRemoved() {
        let previous = [snapshot(peerID: 1), snapshot(peerID: 2, title: "Cũ")]
        let current = [snapshot(peerID: 1), snapshot(peerID: 2, title: "Mới"), snapshot(peerID: 3)]
        let changes = SGTelegramInboxAdapter.diffChanges(previous: previous, current: current)
        XCTAssertEqual(changes.count, 2)

        let removals = SGTelegramInboxAdapter.diffChanges(previous: current, current: [snapshot(peerID: 1)])
        XCTAssertEqual(removals.count, 2)
        XCTAssertTrue(removals.allSatisfy {
            if case .remove = $0 { return true }
            return false
        })
    }

    func testContainerPresentationProtectsNativeTelegramList() {
        var container = SGUnifiedInboxContainer()
        XCTAssertEqual(container.presentation(hasExternalAccounts: false), .nativeTelegram)
        XCTAssertEqual(container.presentation(hasExternalAccounts: true), .unifiedSummary)

        container.select(.telegram)
        XCTAssertEqual(container.presentation(hasExternalAccounts: true), .nativeTelegram)

        container.select(.zalo)
        XCTAssertEqual(container.presentation(hasExternalAccounts: false), .unifiedSummary)
    }

    func testContainerBadgeDoesNotDoubleCountTelegram() {
        let telegram = SGTelegramInboxAdapter.summary(from: snapshot(unread: 4))!
        let zalo = SGConversationSummary(
            key: SGConversationKey(
                account: SGAccountKey(platform: .zalo, localAccountID: "shop"),
                remoteConversationID: "z1"
            ),
            title: "Khách Zalo",
            lastMessageAt: now,
            unreadCount: 3
        )
        let mutedZalo = SGConversationSummary(
            key: SGConversationKey(
                account: SGAccountKey(platform: .zalo, localAccountID: "shop"),
                remoteConversationID: "z2"
            ),
            title: "Nhóm ồn",
            lastMessageAt: now,
            unreadCount: 50,
            isMuted: true
        )
        let container = SGUnifiedInboxContainer(
            store: SGUnifiedInboxStore(items: [telegram, zalo, mutedZalo])
        )
        XCTAssertEqual(container.tabBadge(nativeTelegramBadge: 4), 7)
        XCTAssertEqual(container.tabBadge(nativeTelegramBadge: nil), 7)
        XCTAssertEqual(container.filterChips().first { $0.filter == .zalo }?.unreadBadge, 3)
    }

    func testSelectingOtherPlatformClearsAccountFilter() {
        var container = SGUnifiedInboxContainer()
        container.account = SGAccountKey(platform: .zalo, localAccountID: "shop")
        container.select(.facebook)
        XCTAssertNil(container.account)
    }
}
