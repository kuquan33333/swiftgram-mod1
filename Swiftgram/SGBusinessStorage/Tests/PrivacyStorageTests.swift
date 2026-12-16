import XCTest
import SGBusinessCore
@testable import SGBusinessStorage

final class PrivacyStorageTests: XCTestCase {
    private var directory: String!
    private var path: String!
    private let accountKey = SGAccountKey(platform: .zalo, localAccountID: "shop1")
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        directory = NSTemporaryDirectory() + "sg-privacy-\(UUID().uuidString)"
        path = directory + "/business.sqlite"
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: directory)
    }

    private func makeStore() throws -> SGBusinessSQLiteStore {
        let store = SGBusinessSQLiteStore(path: path)
        try store.openAndMigrate()
        return store
    }

    private func conversation(
        id: String, daysAgo: Double, pinned: Bool = false
    ) -> SGConversationSummary {
        SGConversationSummary(
            key: SGConversationKey(account: accountKey, remoteConversationID: id),
            title: "Khách \(id)", lastMessagePreview: "xin chào",
            lastMessageAt: now.addingTimeInterval(-daysAgo * 86_400),
            unreadCount: 0, isPinned: pinned)
    }

    // MARK: - Cache avatar/media

    func testMediaCacheHashKnownVector() {
        // SHA-256("abc") theo chuẩn FIPS 180-4.
        XCTAssertEqual(
            SGMediaCacheHash.sha256Hex("abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(
            SGMediaCacheHash.sha256Hex(""),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    func testMediaCacheStoreReadAndUsage() throws {
        let cache = SGMediaCacheStore(
            directory: URL(fileURLWithPath: directory + "/cache"),
            limitBytes: 1_000)
        XCTAssertTrue(cache.store(Data(repeating: 1, count: 100),
                                  key: "https://example.com/a.jpg", kind: .avatar))
        XCTAssertEqual(
            cache.data(key: "https://example.com/a.jpg", kind: .avatar)?.count, 100)
        XCTAssertNil(cache.data(key: "https://example.com/missing.jpg", kind: .avatar))
        // Cùng khoá khác loại là hai tệp riêng.
        XCTAssertNil(cache.data(key: "https://example.com/a.jpg", kind: .media))
        XCTAssertEqual(cache.usage(), SGMediaCacheUsage(totalBytes: 100, fileCount: 1))
        // Tên tệp không lộ khoá/URL gốc.
        let names = try FileManager.default.contentsOfDirectory(
            atPath: directory + "/cache")
        XCTAssertEqual(names.count, 1)
        XCTAssertFalse(names[0].contains("example"))
    }

    func testMediaCacheRejectsOversizedAndEmpty() {
        let cache = SGMediaCacheStore(
            directory: URL(fileURLWithPath: directory + "/cache"),
            limitBytes: 100)
        XCTAssertFalse(cache.store(Data(repeating: 1, count: 101),
                                   key: "big", kind: .media))
        XCTAssertFalse(cache.store(Data(), key: "empty", kind: .avatar))
        XCTAssertEqual(cache.usage().fileCount, 0)
    }

    func testMediaCacheEvictsLRUAndRespectsNewLimit() throws {
        let cacheDirectory = URL(fileURLWithPath: directory + "/cache")
        let cache = SGMediaCacheStore(directory: cacheDirectory, limitBytes: 250)
        XCTAssertTrue(cache.store(Data(repeating: 1, count: 100), key: "a", kind: .avatar))
        XCTAssertTrue(cache.store(Data(repeating: 2, count: 100), key: "b", kind: .avatar))
        // Đọc "a" để "b" thành lâu không dùng nhất, rồi ghi "c" vượt trần.
        XCTAssertNotNil(cache.data(key: "a", kind: .avatar))
        // mtime có độ phân giải giây trên một số hệ tệp: chờ ngắn để
        // thứ tự LRU xác định thay vì hoà tuổi.
        Thread.sleep(forTimeInterval: 1.1)
        XCTAssertNotNil(cache.data(key: "a", kind: .avatar))
        XCTAssertTrue(cache.store(Data(repeating: 3, count: 100), key: "c", kind: .avatar))
        XCTAssertLessThanOrEqual(cache.usage().totalBytes, 250)
        XCTAssertNil(cache.data(key: "b", kind: .avatar))
        XCTAssertNotNil(cache.data(key: "a", kind: .avatar))
        XCTAssertNotNil(cache.data(key: "c", kind: .avatar))

        // Hạ trần xuống 100: dọn ngay về dưới trần mới.
        let usage = cache.setLimitBytes(100)
        XCTAssertLessThanOrEqual(usage.totalBytes, 100)
        XCTAssertEqual(usage.fileCount, 1)
    }

    func testMediaCacheClearAll() {
        let cache = SGMediaCacheStore(
            directory: URL(fileURLWithPath: directory + "/cache"),
            limitBytes: 1_000)
        XCTAssertTrue(cache.store(Data(repeating: 1, count: 10), key: "a", kind: .avatar))
        XCTAssertTrue(cache.store(Data(repeating: 2, count: 10), key: "b", kind: .media))
        cache.clearAll()
        XCTAssertEqual(cache.usage(), SGMediaCacheUsage())
        XCTAssertNil(cache.data(key: "a", kind: .avatar))
    }

    // MARK: - Retention lịch sử

    func testPruneHistory30DaysKeepsBusinessRecords() throws {
        let store = try makeStore()
        store.upsertAccount(SGBusinessAccount(
            key: accountKey, displayName: "Shop", state: .active))
        let customer = SGCustomer(displayName: "Chị Lan")
        store.upsertCustomer(customer)
        store.upsertConversation(conversation(id: "old", daysAgo: 40))
        store.upsertConversation(conversation(id: "old-pinned", daysAgo: 40, pinned: true))
        store.upsertConversation(conversation(id: "recent", daysAgo: 2))
        store.upsertJob(SGJob(
            idempotencyKey: "done-old", account: accountKey, state: .succeeded,
            createdAt: now.addingTimeInterval(-40 * 86_400),
            lastError: "lỗi cũ",
            payload: SGJobPayload(
                channel: .zaloText, recipientID: "khach-cu",
                text: "nội dung cũ", metadata: ["campaignID": "c1"])))
        store.upsertJob(SGJob(
            idempotencyKey: "unknown-old", account: accountKey, state: .unknown,
            createdAt: now.addingTimeInterval(-40 * 86_400)))
        store.upsertJob(SGJob(
            idempotencyKey: "done-recent", account: accountKey, state: .succeeded,
            createdAt: now.addingTimeInterval(-1 * 86_400)))

        let cutoff = SGHistoryRetention.days30.cutoff(now: now)!
        let result = store.pruneHistory(before: cutoff)

        XCTAssertEqual(result.conversations, 1)
        XCTAssertEqual(result.jobs, 1)
        let remaining = store.conversations(platform: nil)
            .map { $0.key.remoteConversationID }.sorted()
        XCTAssertEqual(remaining, ["old-pinned", "recent"])
        let jobKeys = store.jobs(account: nil, state: nil)
            .map(\.idempotencyKey).sorted()
        XCTAssertEqual(jobKeys, ["done-old", "done-recent", "unknown-old"]) // done-old scrubbed, khoá idempotency giữ lại
        let scrubbed = store.jobs(account: nil, state: nil)
            .first { $0.idempotencyKey == "done-old" }
        XCTAssertEqual(scrubbed?.payload?.recipientID, "")
        XCTAssertNil(scrubbed?.payload?.text)
        XCTAssertEqual(scrubbed?.payload?.metadata, [:])
        XCTAssertNil(scrubbed?.lastError)
        // Dữ liệu kinh doanh không thuộc lịch sử: vẫn nguyên.
        XCTAssertEqual(store.allCustomers().map(\.id), [customer.id])
        XCTAssertEqual(store.allAccounts().count, 1)
        store.close()
    }

    func testPruneHistory90DaysBoundary() throws {
        let store = try makeStore()
        store.upsertConversation(conversation(id: "d89", daysAgo: 89))
        store.upsertConversation(conversation(id: "d91", daysAgo: 91))
        let result = store.pruneHistory(
            before: SGHistoryRetention.days90.cutoff(now: now)!)
        XCTAssertEqual(result.conversations, 1)
        XCTAssertEqual(
            store.conversations(platform: nil).map { $0.key.remoteConversationID },
            ["d89"])
        store.close()
    }

    // MARK: - Xoá toàn bộ

    func testWipeAllBusinessDataEmptiesEveryTable() throws {
        let store = try makeStore()
        store.upsertAccount(SGBusinessAccount(
            key: accountKey, displayName: "Shop", state: .active))
        store.upsertCustomer(SGCustomer(displayName: "Chị Lan"))
        store.upsertConversation(conversation(id: "c1", daysAgo: 0))
        store.upsertJob(SGJob(
            idempotencyKey: "j1", account: accountKey, state: .queued,
            createdAt: now))
        store.setSafetyData(Data("secret-state".utf8), forKey: "consent.records.v1")
        XCTAssertNotNil(store.safetyData(forKey: "consent.records.v1"))

        XCTAssertTrue(store.wipeAllBusinessData())
        XCTAssertNil(store.lastError)
        XCTAssertTrue(store.allAccounts().isEmpty)
        XCTAssertTrue(store.allCustomers().isEmpty)
        XCTAssertTrue(store.conversations(platform: nil).isEmpty)
        XCTAssertTrue(store.jobs(account: nil, state: nil).isEmpty)
        XCTAssertNil(store.safetyData(forKey: "consent.records.v1"))
        XCTAssertTrue(store.allOrders().isEmpty)
        XCTAssertTrue(store.allAppointments().isEmpty)

        // DB dùng tiếp được ngay như mới: ghi/đọc lại bình thường.
        store.upsertCustomer(SGCustomer(displayName: "Khách mới"))
        XCTAssertEqual(store.allCustomers().count, 1)
        store.close()

        // Mở lại bằng instance mới: dữ liệu cũ không sống lại.
        let reopened = try makeStore()
        XCTAssertTrue(reopened.allAccounts().isEmpty)
        XCTAssertEqual(reopened.allCustomers().map(\.displayName), ["Khách mới"])
        reopened.close()
    }
}

extension PrivacyStorageTests {
    func testWipeDeletesEveryMigrationBackup() throws {
        let store = try makeStore()
        for version in [2, 3, 99] {
            try Data("old-db".utf8).write(
                to: URL(fileURLWithPath: path + ".pre-v\(version).bak"))
        }
        XCTAssertTrue(store.wipeAllBusinessData())
        for version in [2, 3, 99] {
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: path + ".pre-v\(version).bak"))
        }
        store.close()
    }

    func testDeleteAccountAndCustomerScrubChatAndAutomation() throws {
        let store = try makeStore()
        let customer = SGCustomer(
            displayName: "Chị Lan",
            identities: [SGCustomerIdentity(
                platform: .zalo, remoteUserID: "u1", account: accountKey)])
        store.upsertCustomer(customer)
        var summary = conversation(id: "u1", daysAgo: 0)
        summary.customerID = customer.id
        store.upsertConversation(summary)
        let chatKey = "chat-history.v1.zalo.shop1.dTE"
        store.setSafetyData(Data("private-chat".utf8), forKey: chatKey)
        let log: [[String: Any]] = [[
            "conversation": [
                "account": ["platform": "zalo", "localAccountID": "shop1"],
                "remoteConversationID": "u1",
            ],
            "customerID": customer.id.uuidString,
            "preview": "private",
        ], [
            "conversation": [
                "account": ["platform": "zalo", "localAccountID": "other"],
                "remoteConversationID": "u2",
            ],
            "preview": "keep",
        ]]
        store.setSafetyData(
            try JSONSerialization.data(withJSONObject: log),
            forKey: "automation.log.v1")

        store.deleteCustomer(id: customer.id)
        XCTAssertNil(store.safetyData(forKey: chatKey))
        let keptData = try XCTUnwrap(store.safetyData(forKey: "automation.log.v1"))
        let kept = try XCTUnwrap(
            JSONSerialization.jsonObject(with: keptData) as? [[String: Any]])
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(kept.first?["preview"] as? String, "keep")

        store.setSafetyData(Data("x".utf8), forKey: chatKey)
        store.setSafetyData(Data("x".utf8), forKey: "rateLimit.telegram-automation.zalo:shop1.events")
        store.deleteAccount(accountKey)
        XCTAssertNil(store.safetyData(forKey: chatKey))
        XCTAssertNil(store.safetyData(
            forKey: "rateLimit.telegram-automation.zalo:shop1.events"))
        store.close()
    }

    func testPruneHistoryDeletesStaleChatHistoryKeys() throws {
        let store = try makeStore()
        let chatKey = "chat-history.v1.zalo.shop1.dTE"
        store.setSafetyData(Data("private-chat".utf8), forKey: chatKey)
        _ = store.pruneHistory(before: Date().addingTimeInterval(31 * 86_400))
        XCTAssertNil(store.safetyData(forKey: chatKey))
        store.close()
    }
}
