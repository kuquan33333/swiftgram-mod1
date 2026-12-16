import XCTest
import SGBusinessCore
@testable import SGUnifiedInbox

final class InboxLogicTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    private func item(
        platform: SGPlatform,
        accountID: String = "main",
        id: String,
        title: String,
        preview: String = "",
        minutesAgo: TimeInterval,
        unread: Int = 0,
        pinned: Bool = false,
        muted: Bool = false,
        tags: [String] = [],
        needsReply: Bool = false
    ) -> SGConversationSummary {
        SGConversationSummary(
            key: SGConversationKey(
                account: SGAccountKey(platform: platform, localAccountID: accountID),
                remoteConversationID: id
            ),
            title: title,
            lastMessagePreview: preview,
            lastMessageAt: base.addingTimeInterval(-minutesAgo * 60),
            unreadCount: unread,
            isPinned: pinned,
            isMuted: muted,
            tags: tags,
            needsReply: needsReply
        )
    }

    private var sample: [SGConversationSummary] {
        [
            item(platform: .telegram, id: "t1", title: "ChatOne Store", preview: "Đơn hàng mới", minutesAgo: 30, unread: 2),
            item(platform: .zalo, accountID: "shop01", id: "z1", title: "Minh Hằng", preview: "Còn màu đen size M không ạ?", minutesAgo: 5, unread: 3, tags: ["Khách nóng"], needsReply: true),
            item(platform: .facebookPage, accountID: "page01", id: "f1", title: "Lan Anh", preview: "Ship Hải Phòng bao lâu?", minutesAgo: 10, unread: 1, needsReply: true),
            item(platform: .facebookPersonal, accountID: "fb01", id: "f2", title: "Phương Ngọc", preview: "Em nhận hàng rồi", minutesAgo: 60),
            item(platform: .telegram, id: "t2", title: "Hội khách sỉ", preview: "Mai lấy thêm 50 bộ", minutesAgo: 1, unread: 48, muted: true),
            item(platform: .zalo, accountID: "shop01", id: "z2", title: "Đức Nam", preview: "Đã tạo đơn", minutesAgo: 120, pinned: true),
        ]
    }

    func testPlatformFilters() {
        XCTAssertEqual(SGInboxLogic.filtered(sample, query: SGInboxQuery(platform: .all)).count, 6)
        XCTAssertEqual(SGInboxLogic.filtered(sample, query: SGInboxQuery(platform: .telegram)).count, 2)
        XCTAssertEqual(SGInboxLogic.filtered(sample, query: SGInboxQuery(platform: .zalo)).count, 2)
        // Facebook gộp Fanpage + cá nhân ở tầng lọc.
        XCTAssertEqual(SGInboxLogic.filtered(sample, query: SGInboxQuery(platform: .facebook)).count, 2)
    }

    func testSortPinnedFirstThenNewest() {
        let sorted = SGInboxLogic.sorted(sample)
        XCTAssertEqual(sorted.first?.title, "Đức Nam")
        XCTAssertEqual(sorted[1].title, "Hội khách sỉ")
        XCTAssertEqual(sorted[2].title, "Minh Hằng")
    }

    func testSearchVietnameseWithoutDiacritics() {
        let byName = SGInboxLogic.filtered(sample, query: SGInboxQuery(searchText: "minh hang"))
        XCTAssertEqual(byName.map(\.title), ["Minh Hằng"])

        let byPreview = SGInboxLogic.filtered(sample, query: SGInboxQuery(searchText: "hai phong"))
        XCTAssertEqual(byPreview.map(\.title), ["Lan Anh"])

        let byTag = SGInboxLogic.filtered(sample, query: SGInboxQuery(searchText: "khach nong"))
        XCTAssertEqual(byTag.map(\.title), ["Minh Hằng"])
    }

    func testSecondaryFilters() {
        XCTAssertEqual(SGInboxLogic.filtered(sample, query: SGInboxQuery(onlyUnread: true)).count, 4)
        XCTAssertEqual(SGInboxLogic.filtered(sample, query: SGInboxQuery(onlyNeedsReply: true)).count, 2)
        XCTAssertEqual(
            SGInboxLogic.filtered(sample, query: SGInboxQuery(tag: "khách nóng")).map(\.title),
            ["Minh Hằng"]
        )
        let shop = SGAccountKey(platform: .zalo, localAccountID: "shop01")
        XCTAssertEqual(SGInboxLogic.filtered(sample, query: SGInboxQuery(account: shop)).count, 2)
    }

    func testUnreadBadgeExcludesMutedByDefault() {
        XCTAssertEqual(SGInboxLogic.unreadBadge(sample), 6)
        XCTAssertEqual(SGInboxLogic.unreadBadge(sample, includingMuted: true), 54)
        XCTAssertEqual(SGInboxLogic.unreadBadge(sample, filter: .zalo), 3)
        XCTAssertEqual(SGInboxLogic.needsReplyCount(sample), 2)
    }

    func testPagination() {
        let first = SGInboxLogic.page(sample, offset: 0, limit: 2)
        XCTAssertEqual(first.items.count, 2)
        XCTAssertEqual(first.totalCount, 6)
        XCTAssertTrue(first.hasMore)
        XCTAssertEqual(first.nextOffset, 2)

        let last = SGInboxLogic.page(sample, offset: 4, limit: 2)
        XCTAssertEqual(last.items.count, 2)
        XCTAssertFalse(last.hasMore)
        XCTAssertNil(last.nextOffset)

        let beyond = SGInboxLogic.page(sample, offset: 99, limit: 10)
        XCTAssertTrue(beyond.items.isEmpty)
        XCTAssertEqual(beyond.offset, 6)
    }

    func testBatchAccumulatorCoalescesSameConversation() {
        var batch = SGInboxBatchAccumulator()
        let original = sample[1]
        var updated = original
        updated.unreadCount = 9
        batch.add(.upsert(original))
        batch.add(.upsert(updated))
        batch.add(.remove(sample[0].key))
        XCTAssertEqual(batch.pendingCount, 2)

        let changes = batch.flush()
        XCTAssertEqual(changes.count, 2)
        XCTAssertTrue(batch.isEmpty)
        guard case .upsert(let flushed) = changes[0] else {
            return XCTFail("Thay đổi đầu tiên phải là upsert")
        }
        XCTAssertEqual(flushed.unreadCount, 9)
    }

    func testStoreApplyMarkReadPinMute() {
        var store = SGUnifiedInboxStore(items: sample)
        XCTAssertEqual(store.count, 6)
        XCTAssertEqual(store.unreadBadge, 6)

        let zaloKey = sample[1].key
        XCTAssertTrue(store.markRead(zaloKey))
        XCTAssertEqual(store.unreadBadge, 3)
        XCTAssertFalse(store.item(for: zaloKey)?.needsReply ?? true)

        XCTAssertTrue(store.setMuted(sample[0].key, muted: true))
        XCTAssertEqual(store.unreadBadge, 1)

        var renamed = sample[0]
        renamed.title = "ChatOne Store VIP"
        let result = store.apply([.upsert(renamed), .remove(sample[3].key)])
        XCTAssertEqual(result.updated, 1)
        XCTAssertEqual(result.removed, 1)
        XCTAssertEqual(store.count, 5)
        XCTAssertEqual(store.page(query: SGInboxQuery(platform: .facebook)).totalCount, 1)
    }
}
