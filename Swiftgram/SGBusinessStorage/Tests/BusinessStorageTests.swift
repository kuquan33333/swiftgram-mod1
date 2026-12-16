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

    /// Job bền vững qua restart SQLite: payload còn nguyên, claim không
    /// trùng, job running quá lease -> unknown, idempotency vĩnh viễn.
    func testDurableJobsSurviveRestartClaimAndRecovery() throws {
        let accountKey = SGAccountKey(platform: .zalo, localAccountID: "shop1")
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let job = SGJob(
            idempotencyKey: "durable-1", account: accountKey, state: .queued,
            createdAt: now,
            payload: SGJobPayload(channel: .zaloText, recipientID: "c9",
                                  text: "Dạ shop còn hàng ạ",
                                  metadata: ["campaignID": "x"]))
        do {
            let store = try makeStore()
            XCTAssertTrue(store.enqueueJob(job))
            XCTAssertFalse(store.enqueueJob(job))
            let claimed = store.claimNextJob(account: accountKey, owner: "w1",
                                             now: now, leaseDuration: 60)
            XCTAssertEqual(claimed?.state, .running)
            XCTAssertEqual(claimed?.payload?.recipientID, "c9")
            // Claim trùng cùng lúc: không worker nào lấy thêm được.
            XCTAssertNil(store.claimNextJob(account: accountKey, owner: "w2",
                                            now: now, leaseDuration: 60))
            store.close()
        }
        // Restart: job vẫn running với payload; quá lease -> unknown.
        let reopened = try makeStore()
        XCTAssertEqual(reopened.job(idempotencyKey: "durable-1")?.state, .running)
        XCTAssertEqual(reopened.job(idempotencyKey: "durable-1")?.payload?.text,
                       "Dạ shop còn hàng ạ")
        XCTAssertFalse(reopened.enqueueJob(job))
        let recovered = reopened.recoverExpiredJobLeases(now: now.addingTimeInterval(61))
        XCTAssertEqual(recovered.first?.state, .unknown)
        XCTAssertNil(reopened.claimNextJob(account: accountKey, owner: "w2",
                                           now: now.addingTimeInterval(3600),
                                           leaseDuration: 60))
        reopened.close()
    }

    /// Claim/CAS/chiếm suất nguyên tử qua hai kết nối SQLite cùng file:
    /// gọi đồng thời cũng chỉ đúng một bên thắng, trần không bị vượt.
    func testSafetyAtomicClaimAndRateSlotAcrossConnections() throws {
        let first = try makeStore()
        let second = try makeStore()
        let now = Date()
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var value = 0
            func increment() { lock.lock(); value += 1; lock.unlock() }
        }

        let claims = Counter()
        DispatchQueue.concurrentPerform(iterations: 50) { index in
            let store = index % 2 == 0 ? first : second
            if store.claimSafetyPrivateReply(pageID: "p1", commentID: "c1", now: now) {
                claims.increment()
            }
        }
        XCTAssertEqual(claims.value, 1)
        XCTAssertTrue(second.hasSafetyPrivateReplyClaim(pageID: "p1", commentID: "c1"))

        let accountKey = SGAccountKey(platform: .zalo, localAccountID: "shop1")
        let slots = Counter()
        DispatchQueue.concurrentPerform(iterations: 50) { index in
            let store = index % 2 == 0 ? first : second
            if store.acquireRateLimitSlot(
                scope: "zalo", account: accountKey,
                perMinute: 3, perDay: 100, now: now) {
                slots.increment()
            }
        }
        XCTAssertEqual(slots.value, 3)

        // CAS: giá trị cũ sai thì không ghi đè.
        first.setSafetyData(Data("a".utf8), forKey: "cas.k")
        XCTAssertFalse(second.compareAndSwapSafetyData(
            forKey: "cas.k", expected: Data("x".utf8),
            newValue: Data("b".utf8), expiresAt: nil, now: now))
        XCTAssertTrue(second.compareAndSwapSafetyData(
            forKey: "cas.k", expected: Data("a".utf8),
            newValue: Data("b".utf8), expiresAt: nil, now: now))
        XCTAssertEqual(first.safetyData(forKey: "cas.k"), Data("b".utf8))
        first.close()
        second.close()
    }

    /// TTL: khoá hết hạn coi như không có, claim lại được, prune dọn thật.
    func testSafetyTTLExpiryAndPrune() throws {
        let store = try makeStore()
        let now = Date()
        XCTAssertTrue(store.registerSafetyDedupeKey("evt1", ttl: 60, now: now))
        XCTAssertFalse(store.registerSafetyDedupeKey(
            "evt1", ttl: 60, now: now.addingTimeInterval(30)))
        XCTAssertTrue(store.registerSafetyDedupeKey(
            "evt1", ttl: 60, now: now.addingTimeInterval(61)))

        store.setSafetyData(
            Data("x".utf8), forKey: "ttl.k", expiresAt: now.addingTimeInterval(10))
        XCTAssertNotNil(store.safetyData(forKey: "ttl.k"))
        XCTAssertGreaterThanOrEqual(
            store.pruneExpiredSafetyData(now: now.addingTimeInterval(11)), 1)
        XCTAssertNil(store.safetyData(forKey: "ttl.k"))

        // Trần ngày qua cửa sổ trượt 24 giờ bằng mốc thời gian tường minh.
        let accountKey = SGAccountKey(platform: .zalo, localAccountID: "shop1")
        XCTAssertTrue(store.acquireRateLimitSlot(
            scope: "coordinator", account: accountKey,
            perMinute: 100, perDay: 1, now: now))
        XCTAssertFalse(store.acquireRateLimitSlot(
            scope: "coordinator", account: accountKey,
            perMinute: 100, perDay: 1, now: now.addingTimeInterval(3600)))
        XCTAssertTrue(store.acquireRateLimitSlot(
            scope: "coordinator", account: accountKey,
            perMinute: 100, perDay: 1, now: now.addingTimeInterval(24 * 3600 + 1)))
        store.close()
    }

    /// Trạng thái an toàn typed sống qua đóng/mở DB thật (restart).
    func testSafetyTypedStateSurvivesReopen() throws {
        let accountKey = SGAccountKey(platform: .zalo, localAccountID: "shop1")
        let conversation = SGConversationKey(account: accountKey, remoteConversationID: "u1")
        let now = Date()
        do {
            let store = try makeStore()
            XCTAssertTrue(store.registerSafetyDedupeKey("evt9", now: now))
            XCTAssertTrue(store.claimSafetyPrivateReply(pageID: "p1", commentID: "c9", now: now))
            store.recordSafetyTakeover(conversation: conversation, at: now)
            store.recordSafetyFacebookWindow(pageID: "p1", psid: "u1", at: now)
            store.setSafetyFacebookNeedsLogin(pageID: "p1", true)
            store.close()
        }
        let reopened = try makeStore()
        XCTAssertFalse(reopened.registerSafetyDedupeKey("evt9", now: now))
        XCTAssertFalse(reopened.claimSafetyPrivateReply(pageID: "p1", commentID: "c9", now: now))
        XCTAssertEqual(reopened.safetyTakeoverDate(conversation: conversation), now)
        XCTAssertEqual(reopened.safetyFacebookWindowDate(pageID: "p1", psid: "u1"), now)
        XCTAssertEqual(reopened.safetyFacebookNeedsLogin(pageID: "p1"), true)
        reopened.close()
    }

    /// Migration v1 -> v2 trên DB có dữ liệu thật: giữ nguyên account,
    /// tạo bảng safety_state, có file sao lưu trước nâng cấp, mở lại
    /// lần nữa idempotent. DB từ bản mới hơn bị từ chối rõ ràng.
    func testMigrationFromV1PreservesDataAndBacksUp() throws {
        let accountKey = SGAccountKey(platform: .zalo, localAccountID: "shop1")
        let account = SGBusinessAccount(key: accountKey, displayName: "Shop Zalo")
        do {
            let store = try makeStore()
            store.upsertAccount(account)
            store.close()
        }
        // Hạ xuống đúng hình dạng DB v1: chưa có safety_state, version 1.
        SGBusinessSQLiteStore.simulateLegacySchemaForTesting(path: path, version: 1)

        let migrated = try makeStore()
        XCTAssertEqual(migrated.schemaVersion(), SGBusinessSchema.currentVersion)
        XCTAssertEqual(migrated.account(for: accountKey), account)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path + ".pre-v2.bak"))
        XCTAssertTrue(migrated.claimSafetyPrivateReply(pageID: "p1", commentID: "c1"))
        migrated.close()

        // Mở lại: không migration lại, dữ liệu + claim còn nguyên.
        let reopened = try makeStore()
        XCTAssertEqual(reopened.schemaVersion(), SGBusinessSchema.currentVersion)
        XCTAssertEqual(reopened.account(for: accountKey), account)
        XCTAssertTrue(reopened.hasSafetyPrivateReplyClaim(pageID: "p1", commentID: "c1"))
        reopened.close()

        // DB của bản app mới hơn: từ chối mở thay vì phá dữ liệu.
        SGBusinessSQLiteStore.simulateLegacySchemaForTesting(path: path, version: 99)
        let future = SGBusinessSQLiteStore(path: path)
        XCTAssertThrowsError(try future.openAndMigrate()) { error in
            XCTAssertEqual(
                error as? SGBusinessStorageError, .unsupportedSchemaVersion(99))
        }
        // Hạ về v1 thì nâng cấp lại được, account vẫn còn.
        SGBusinessSQLiteStore.simulateLegacySchemaForTesting(path: path, version: 1)
        let recovered = try makeStore()
        XCTAssertEqual(recovered.account(for: accountKey), account)
        recovered.close()
    }
}

extension BusinessStorageTests {
    func testDeleteAccountAndCustomerCascade() throws {
        let store = try makeStore()
        let key = SGAccountKey(platform: .zalo, localAccountID: "nick-del")
        let other = SGAccountKey(platform: .zalo, localAccountID: "nick-keep")
        store.upsertAccount(SGBusinessAccount(key: key, displayName: "Del"))
        store.upsertAccount(SGBusinessAccount(key: other, displayName: "Keep"))
        let customer = SGCustomer(displayName: "Khách", identities: [
            SGCustomerIdentity(platform: .zalo, remoteUserID: "u1", account: key),
            SGCustomerIdentity(platform: .zalo, remoteUserID: "u2", account: other),
        ])
        store.upsertCustomer(customer)
        let conv = SGConversationSummary(
            key: SGConversationKey(account: key, remoteConversationID: "u1"),
            title: "Khách", lastMessageAt: Date(), customerID: customer.id)
        store.upsertConversation(conv)
        var job = SGJob(idempotencyKey: "del-1", account: key, conversation: conv.key,
                        priority: .automation, createdAt: Date(),
                        payload: SGJobPayload(channel: .zaloText, recipientID: "u1", text: "hi",
                                              metadata: ["customerID": customer.id.uuidString]))
        job.state = .queued
        XCTAssertTrue(store.enqueueJob(job))
        store.setSafetyData(Data("x".utf8), forKey: "zalo.nick-del.safety.v1")
        store.setSafetyData(Data("y".utf8), forKey: "takeover.zalo:nick-del/u1")
        store.setSafetyData(Data("z".utf8), forKey: "zalo.nick-keep.safety.v1")

        store.deleteAccount(key)
        XCTAssertNil(store.account(for: key))
        XCTAssertNotNil(store.account(for: other))
        XCTAssertTrue(store.jobs(account: key).isEmpty)
        XCTAssertTrue(store.conversations(platform: nil).isEmpty)
        XCTAssertEqual(store.customer(id: customer.id)?.identities.map { $0.account }, [other])
        XCTAssertNil(store.safetyData(forKey: "zalo.nick-del.safety.v1"))
        XCTAssertNil(store.safetyData(forKey: "takeover.zalo:nick-del/u1"))
        XCTAssertNotNil(store.safetyData(forKey: "zalo.nick-keep.safety.v1"))

        // Xoá khách: job/hội thoại gắn khách cũng biến mất.
        let conv2 = SGConversationSummary(
            key: SGConversationKey(account: other, remoteConversationID: "u2"),
            title: "Khách", lastMessageAt: Date(), customerID: customer.id)
        store.upsertConversation(conv2)
        var job2 = SGJob(idempotencyKey: "del-2", account: other, conversation: conv2.key,
                         priority: .automation, createdAt: Date(),
                         payload: SGJobPayload(channel: .zaloText, recipientID: "u2", text: "hi",
                                               metadata: ["customerID": customer.id.uuidString]))
        job2.state = .queued
        XCTAssertTrue(store.enqueueJob(job2))
        store.deleteCustomer(id: customer.id)
        XCTAssertNil(store.customer(id: customer.id))
        XCTAssertTrue(store.jobs(account: other).isEmpty)
        XCTAssertTrue(store.conversations(platform: nil).isEmpty)
        store.close()
    }
}

extension BusinessStorageTests {
    /// Worker cũ không ghi đè unknown thành queued; job mới trùng khoá
    /// idempotency với job khác không xoá/thay job cũ.
    func testJobUpdateGuardAndIdempotencyKeyConflict() throws {
        let store = try makeStore()
        let key = SGAccountKey(platform: .zalo, localAccountID: "nick-guard")
        let now = Date()
        var job = SGJob(idempotencyKey: "guard-1", account: key, state: .queued,
                        createdAt: now,
                        payload: SGJobPayload(channel: .zaloText, recipientID: "u1", text: "hi"))
        XCTAssertTrue(store.enqueueJob(job))
        let claimed = store.claimNextJob(account: key, owner: "w1", now: now, leaseDuration: 60)!
        _ = store.recoverExpiredJobLeases(now: now.addingTimeInterval(61))
        XCTAssertEqual(store.job(id: job.id)?.state, .unknown)
        var stale = claimed
        sgApplyTransientFailure(&stale, error: "not-connected", now: now.addingTimeInterval(62))
        store.updateJob(stale)
        XCTAssertEqual(store.job(id: job.id)?.state, .unknown)

        let impostor = SGJob(idempotencyKey: "guard-1", account: key, state: .queued,
                             createdAt: now,
                             payload: SGJobPayload(channel: .zaloText, recipientID: "u2", text: "again"))
        store.upsertJob(impostor)
        XCTAssertEqual(store.jobs(account: key).count, 1)
        XCTAssertEqual(store.job(idempotencyKey: "guard-1")?.id, job.id)
        job = claimed
        _ = job.transition(to: .succeeded)
        job.updatedAt = now.addingTimeInterval(63)
        store.updateJob(job)
        XCTAssertEqual(store.job(id: job.id)?.state, .succeeded)
        store.close()
    }

    /// Job payload hỏng đứng đầu hàng không chặn claim job phía sau.
    func testCorruptJobDoesNotBlockClaim() throws {
        let key = SGAccountKey(platform: .zalo, localAccountID: "nick-corrupt")
        let now = Date()
        let corrupt = SGJob(idempotencyKey: "bad-1", account: key,
                            priority: .customerWaiting, state: .queued, createdAt: now,
                            payload: SGJobPayload(channel: .zaloText, recipientID: "u1", text: "hi"))
        let good = SGJob(idempotencyKey: "good-1", account: key,
                         priority: .campaign, state: .queued, createdAt: now,
                         payload: SGJobPayload(channel: .zaloText, recipientID: "u2", text: "hi"))
        do {
            let store = try makeStore()
            XCTAssertTrue(store.enqueueJob(corrupt))
            XCTAssertTrue(store.enqueueJob(good))
            store.close()
        }
        SGBusinessSQLiteStore.simulateCorruptJobPayloadForTesting(path: path, jobID: corrupt.id)
        let reopened = try makeStore()
        let claimed = reopened.claimNextJob(account: key, owner: "w1", now: now, leaseDuration: 60)
        XCTAssertEqual(claimed?.id, good.id)
        reopened.close()
    }

    /// DB v1 không payload: khách/hội thoại/job dựng lại từ cột rời.
    func testLegacyPayloadBackfill() throws {
        let key = SGAccountKey(platform: .zalo, localAccountID: "nick-legacy")
        let customer = SGCustomer(displayName: "Lan", phone: "0901", score: 42,
                                  identities: [SGCustomerIdentity(
                                    platform: .zalo, remoteUserID: "u1", account: key)],
                                  optedOut: true)
        let conversation = SGConversationSummary(
            key: SGConversationKey(account: key, remoteConversationID: "u1"),
            title: "Lan", lastMessageAt: Date(timeIntervalSince1970: 1_700_000_000),
            unreadCount: 3, customerID: customer.id, needsReply: true)
        let job = SGJob(idempotencyKey: "legacy-1", account: key,
                        conversation: conversation.key, state: .queued,
                        createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        do {
            let store = try makeStore()
            store.upsertAccount(SGBusinessAccount(key: key, displayName: "Shop"))
            store.upsertCustomer(customer)
            store.upsertConversation(conversation)
            XCTAssertTrue(store.enqueueJob(job))
            store.close()
        }
        SGBusinessSQLiteStore.simulateLegacySchemaForTesting(path: path, version: 1)
        let migrated = try makeStore()
        XCTAssertEqual(migrated.customer(id: customer.id)?.displayName, "Lan")
        XCTAssertEqual(migrated.customer(id: customer.id)?.optedOut, true)
        XCTAssertEqual(migrated.customer(id: customer.id)?.identities.count, 1)
        XCTAssertEqual(migrated.conversations(platform: .zalo).first?.unreadCount, 3)
        XCTAssertEqual(migrated.job(idempotencyKey: "legacy-1")?.state, .queued)
        migrated.close()
    }

    /// Identity chuyển sang khách mới thì hồ sơ cũ không còn claim nữa.
    func testIdentityOwnershipMovesCleanly() throws {
        let store = try makeStore()
        let key = SGAccountKey(platform: .zalo, localAccountID: "nick-id")
        let identity = SGCustomerIdentity(platform: .zalo, remoteUserID: "u1", account: key)
        let first = SGCustomer(displayName: "Một", identities: [identity])
        let second = SGCustomer(displayName: "Hai", identities: [identity])
        store.upsertCustomer(first)
        store.upsertCustomer(second)
        XCTAssertTrue(store.customer(id: first.id)?.identities.isEmpty ?? false)
        XCTAssertEqual(store.customer(id: second.id)?.identities, [identity])
        store.close()
    }
}
