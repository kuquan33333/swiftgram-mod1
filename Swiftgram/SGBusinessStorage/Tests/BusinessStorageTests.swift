import XCTest
import SGBusinessCore
@testable import SGBusinessStorage

final class BusinessStorageTests: XCTestCase {
    private var directory: String!
    private var path: String!

    override func setUpWithError() throws {
        directory = NSTemporaryDirectory() + "sg-storage-\(UUID().uuidString)"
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

    func testAccountCustomerConversationRoundTripAndReopen() throws {
        let accountKey = SGAccountKey(platform: .zalo, localAccountID: "nick1")
        let account = SGBusinessAccount(key: accountKey, displayName: "Shop Zalo",
                                        state: .active, proxyID: "px1", dailySendLimit: 80)
        let customer = SGCustomer(displayName: "Chị Lan", phone: "0901234567",
                                  stage: .consulting, score: 70, tags: ["vip"],
                                  identities: [SGCustomerIdentity(platform: .zalo,
                                                                  remoteUserID: "u1",
                                                                  account: accountKey)])
        let conversation = SGConversationSummary(
            key: SGConversationKey(account: accountKey, remoteConversationID: "c1"),
            title: "Chị Lan", lastMessagePreview: "Giá bao nhiêu?",
            lastMessageAt: Date(timeIntervalSince1970: 1_700_000_000),
            unreadCount: 2, isPinned: true, customerID: customer.id,
            tags: ["vip"], needsReply: true)

        do {
            let store = try makeStore()
            store.upsertAccount(account)
            store.upsertCustomer(customer)
            store.upsertConversation(conversation)
            XCTAssertNil(store.lastError)
            store.close()
            store.close() // idempotent
        }

        // Mở lại bằng instance mới: dữ liệu phải còn nguyên.
        let reopened = try makeStore()
        XCTAssertEqual(reopened.account(for: accountKey), account)
        XCTAssertEqual(reopened.allAccounts(), [account])
        XCTAssertEqual(reopened.customer(id: customer.id), customer)
        XCTAssertEqual(reopened.allCustomers(), [customer])
        XCTAssertEqual(reopened.conversations(platform: .zalo), [conversation])
        XCTAssertEqual(reopened.conversations(platform: .telegram), [])
        XCTAssertEqual(reopened.conversations(platform: nil), [conversation])

        // Cập nhật tại chỗ không tạo bản ghi trùng.
        var updated = account
        updated.state = .proxyFailed
        reopened.upsertAccount(updated)
        XCTAssertEqual(reopened.allAccounts().count, 1)
        XCTAssertEqual(reopened.account(for: accountKey)?.state, .proxyFailed)
        XCTAssertFalse(reopened.account(for: accountKey)?.canSend ?? true)

        reopened.deleteConversation(conversation.key)
        reopened.deleteCustomer(id: customer.id)
        reopened.deleteAccount(accountKey)
        XCTAssertTrue(reopened.allAccounts().isEmpty)
        XCTAssertTrue(reopened.allCustomers().isEmpty)
        XCTAssertTrue(reopened.conversations(platform: nil).isEmpty)
        reopened.close()
    }

    func testJobsPersistDedupeAndReadyOrder() throws {
        let accountKey = SGAccountKey(platform: .facebookPage, localAccountID: "page1")
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let campaign = SGJob(idempotencyKey: "camp-1", account: accountKey,
                             priority: .campaign, state: .queued, createdAt: now)
        let waiting = SGJob(idempotencyKey: "reply-1", account: accountKey,
                            priority: .customerWaiting, state: .queued,
                            createdAt: now.addingTimeInterval(60))
        let future = SGJob(idempotencyKey: "later-1", account: accountKey,
                           priority: .manual, state: .queued, createdAt: now,
                           notBefore: now.addingTimeInterval(3600))

        let store = try makeStore()
        store.upsertJob(campaign)
        store.upsertJob(waiting)
        store.upsertJob(future)
        // Xếp lại cùng idempotency key: không trùng, bản mới thắng.
        var retried = campaign
        retried.attempts = 1
        store.upsertJob(retried)
        XCTAssertEqual(store.jobs(account: accountKey).count, 3)
        XCTAssertEqual(store.job(idempotencyKey: "camp-1")?.attempts, 1)
        XCTAssertEqual(store.job(id: waiting.id), waiting)

        let ready = store.readyJobs(account: accountKey, now: now.addingTimeInterval(120))
        XCTAssertEqual(ready.map(\.idempotencyKey), ["reply-1", "camp-1"])
        XCTAssertEqual(store.jobs(state: .queued).count, 3)
        XCTAssertTrue(store.jobs(state: .succeeded).isEmpty)
        store.close()

        let reopened = try makeStore()
        XCTAssertEqual(reopened.jobs(account: accountKey).count, 3)
        reopened.deleteJob(id: future.id)
        XCTAssertEqual(reopened.jobs(account: accountKey).count, 2)
        reopened.close()
    }

    func testClosedStoreRecordsErrorAndReopens() throws {
        let store = try makeStore()
        store.close()
        XCTAssertTrue(store.allAccounts().isEmpty)
        XCTAssertEqual(store.lastError, .closed)
        try store.openAndMigrate()
        XCTAssertTrue(store.allAccounts().isEmpty)
        XCTAssertNil(store.lastError)
        store.close()
    }

    /// Bảng safety_state (migration v2): ghi/đọc/xoá bền qua đóng-mở DB,
    /// xoá theo tiền tố không xoá lan khoá khác.
    func testSafetyStateKeyValueRoundTripAndReopen() throws {
        let store = try makeStore()
        XCTAssertEqual(store.schemaVersion(), SGBusinessSchema.currentVersion)
        XCTAssertEqual(SGBusinessSchema.currentVersion, 2)
        store.setSafetyData(Data("circuit".utf8), forKey: "zalo.shop1.safety.v1")
        store.setSafetyData(Data("window".utf8), forKey: "facebookPage.page1.safety.v1")
        store.setSafetyData(Data("rate".utf8), forKey: "coordinator.rateLimiter.v1")
        // Ghi đè cùng khoá không tạo bản ghi trùng.
        store.setSafetyData(Data("circuit2".utf8), forKey: "zalo.shop1.safety.v1")
        XCTAssertNil(store.lastError)
        store.close()

        let reopened = try makeStore()
        XCTAssertEqual(
            reopened.safetyData(forKey: "zalo.shop1.safety.v1"),
            Data("circuit2".utf8))
        XCTAssertEqual(
            reopened.safetyData(forKey: "facebookPage.page1.safety.v1"),
            Data("window".utf8))
        reopened.removeSafetyValues(withPrefix: "zalo.shop1.")
        XCTAssertNil(reopened.safetyData(forKey: "zalo.shop1.safety.v1"))
        XCTAssertNotNil(reopened.safetyData(forKey: "facebookPage.page1.safety.v1"))
        reopened.setSafetyData(nil, forKey: "coordinator.rateLimiter.v1")
        XCTAssertNil(reopened.safetyData(forKey: "coordinator.rateLimiter.v1"))
        reopened.close()
    }

    /// Restart thật qua SQLite: coordinator mới + store mới cùng file DB
    /// vẫn nhớ dedupe/trần gửi/takeover (không truyền safetyStore riêng,
    /// coordinator tự nhận từ SQLite store).
    func testCoordinatorSafetyStateSurvivesSQLiteRestart() throws {
        let accountKey = SGAccountKey(platform: .zalo, localAccountID: "shop1")
        let conversation = SGConversationKey(account: accountKey, remoteConversationID: "u1")
        let now = Date()
        let event = SGInboundEvent(
            message: SGMessageKey(conversation: conversation, remoteMessageID: "m1"),
            senderID: "u1", text: "hi", receivedAt: now)
        let summary = SGConversationSummary(
            key: conversation, title: "U1", lastMessageAt: now, unreadCount: 1)
        let flags = SGFeatureFlags(automation: true, aiAutoReply: true, zalo: true)

        do {
            let store = try makeStore()
            store.upsertAccount(SGBusinessAccount(key: accountKey, displayName: "Shop"))
            let coordinator = SGBusinessCoordinator(flags: flags, store: store)
            XCTAssertEqual(
                coordinator.handleInbound(event: event, summary: summary, customer: nil, now: now),
                .aiReply)
            for i in 0..<6 {
                XCTAssertTrue(coordinator.enqueueReply(
                    account: accountKey, conversation: conversation,
                    idempotencyKey: "r\(i)", priority: .automation, now: now))
            }
            coordinator.recordManualReply(conversation: conversation, at: now)
            store.close()
        }

        let store = try makeStore()
        let restarted = SGBusinessCoordinator(flags: flags, store: store)
        XCTAssertEqual(
            restarted.handleInbound(event: event, summary: summary, customer: nil, now: now),
            .ignore(reason: "duplicate"))
        XCTAssertFalse(restarted.enqueueReply(
            account: accountKey, conversation: conversation,
            idempotencyKey: "r6", priority: .automation, now: now))
        XCTAssertNotNil(restarted.lastManualReplyAt(for: conversation))
        store.close()
    }

    func testConcurrentWritesAreSerialized() throws {
        let store = try makeStore()
        DispatchQueue.concurrentPerform(iterations: 50) { index in
            store.upsertCustomer(SGCustomer(displayName: "Khách \(index)", score: index))
        }
        XCTAssertEqual(store.allCustomers().count, 50)
        XCTAssertNil(store.lastError)
        store.close()
    }
}
