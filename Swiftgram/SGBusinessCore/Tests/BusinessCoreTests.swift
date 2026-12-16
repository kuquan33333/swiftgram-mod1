import XCTest
@testable import SGBusinessCore

final class BusinessCoreTests: XCTestCase {
    private let zaloAccount = SGAccountKey(platform: .zalo, localAccountID: "shop-01")
    private let telegramAccount = SGAccountKey(platform: .telegram, localAccountID: "main")

    func testAccountKeyDescription() {
        XCTAssertEqual(zaloAccount.description, "zalo:shop-01")
    }

    func testProxyFailedAccountCannotSend() {
        let account = SGBusinessAccount(key: zaloAccount, displayName: "Shop", state: .proxyFailed)
        XCTAssertFalse(account.canSend)
    }

    func testKillSwitchDisablesPlatforms() {
        var flags = SGFeatureFlags(zalo: true, facebookPage: true)
        XCTAssertTrue(flags.platformEnabled(.zalo))
        flags.killSwitch = true
        XCTAssertFalse(flags.platformEnabled(.zalo))
        XCTAssertFalse(flags.platformEnabled(.telegram))
    }

    func testConsentCampaignRequiresGrant() {
        let customer = SGCustomer(displayName: "Lan")
        let policy = SGConsentPolicy()
        XCTAssertTrue(policy.canContact(customer: customer, purpose: .reply, records: []))
        XCTAssertFalse(policy.canContact(customer: customer, purpose: .campaign, records: []))
        let grant = SGConsentRecord(customerID: customer.id, purpose: .campaign, granted: true, updatedAt: Date())
        XCTAssertTrue(policy.canContact(customer: customer, purpose: .campaign, records: [grant]))
        var optedOut = customer
        optedOut.optedOut = true
        XCTAssertFalse(policy.canContact(customer: optedOut, purpose: .reply, records: [grant]))
    }

    func testConsentScopedByAccountAndPlatform() {
        let customer = SGCustomer(displayName: "Lan")
        let policy = SGConsentPolicy()
        let now = Date(timeIntervalSince1970: 100_000)
        let otherZalo = SGAccountKey(platform: .zalo, localAccountID: "shop-02")
        // Đồng ý chỉ cho một nick Zalo: nick khác và nền tảng khác không được gửi campaign.
        let grant = SGConsentRecord(
            customerID: customer.id, purpose: .campaign, granted: true,
            updatedAt: now, account: zaloAccount, source: "crm-ui")
        XCTAssertTrue(policy.canContact(customer: customer, purpose: .campaign, records: [grant], account: zaloAccount))
        XCTAssertFalse(policy.canContact(customer: customer, purpose: .campaign, records: [grant], account: otherZalo))
        XCTAssertFalse(policy.canContact(customer: customer, purpose: .campaign, records: [grant], account: telegramAccount))
        // Thu hồi theo nick thắng đồng ý chung cũ hơn.
        let generic = SGConsentRecord(customerID: customer.id, purpose: .campaign, granted: true, updatedAt: now)
        let revoke = SGConsentRecord(
            customerID: customer.id, purpose: .campaign, granted: false,
            updatedAt: now.addingTimeInterval(-3600), account: zaloAccount)
        XCTAssertFalse(policy.canContact(
            customer: customer, purpose: .campaign, records: [generic, revoke], account: zaloAccount))
        XCTAssertTrue(policy.canContact(
            customer: customer, purpose: .campaign, records: [generic, revoke], account: otherZalo))
        // Đồng ý theo nền tảng áp cho mọi nick của nền tảng đó, không lan nền tảng khác.
        let platformGrant = SGConsentRecord(
            customerID: customer.id, purpose: .campaign, granted: true,
            updatedAt: now, platform: .zalo)
        XCTAssertTrue(policy.canContact(customer: customer, purpose: .campaign, records: [platformGrant], account: otherZalo))
        XCTAssertFalse(policy.canContact(customer: customer, purpose: .campaign, records: [platformGrant], account: telegramAccount))
    }

    func testTakeoverCooldown() {
        let policy = SGTakeoverPolicy(cooldown: 1800)
        let now = Date(timeIntervalSince1970: 100_000)
        XCTAssertTrue(policy.isTakenOver(lastManualReplyAt: now.addingTimeInterval(-600), now: now))
        XCTAssertFalse(policy.isTakenOver(lastManualReplyAt: now.addingTimeInterval(-3600), now: now))
        XCTAssertFalse(policy.isTakenOver(lastManualReplyAt: nil, now: now))
    }

    func testRateLimiterMinuteAndDay() {
        var limiter = SGRateLimiter(perMinute: 2, perDay: 3)
        let now = Date(timeIntervalSince1970: 100_000)
        XCTAssertTrue(limiter.canSend(account: zaloAccount, now: now))
        limiter.record(account: zaloAccount, now: now)
        limiter.record(account: zaloAccount, now: now)
        XCTAssertFalse(limiter.canSend(account: zaloAccount, now: now))
        XCTAssertTrue(limiter.canSend(account: telegramAccount, now: now))
        XCTAssertTrue(limiter.canSend(account: zaloAccount, now: now.addingTimeInterval(61)))
    }

    func testWorkingHoursOvernight() {
        let hours = SGWorkingHours(startMinute: 22 * 60, endMinute: 6 * 60)
        XCTAssertTrue(hours.contains(minuteOfDay: 23 * 60))
        XCTAssertTrue(hours.contains(minuteOfDay: 5 * 60))
        XCTAssertFalse(hours.contains(minuteOfDay: 12 * 60))
    }

    func testJobStateMachineUnknownDoesNotRetry() {
        var job = SGJob(idempotencyKey: "k1", account: zaloAccount, createdAt: Date())
        XCTAssertTrue(job.transition(to: .validated))
        XCTAssertTrue(job.transition(to: .queued))
        XCTAssertTrue(job.transition(to: .running))
        XCTAssertTrue(job.transition(to: .unknown))
        XCTAssertFalse(job.transition(to: .queued))
        XCTAssertTrue(job.transition(to: .succeeded))
    }

    func testDedupeRegistryCapacity() {
        var registry = SGDedupeRegistry(capacity: 2)
        XCTAssertTrue(registry.register("a"))
        XCTAssertFalse(registry.register("a"))
        XCTAssertTrue(registry.register("b"))
        XCTAssertTrue(registry.register("c"))
        XCTAssertFalse(registry.contains("a"))
        XCTAssertTrue(registry.contains("c"))
    }

    func testJobQueuePriorityAndAccountIsolation() {
        var queue = SGJobQueue()
        let now = Date(timeIntervalSince1970: 100_000)
        var campaign = SGJob(idempotencyKey: "c", account: zaloAccount, priority: .campaign, createdAt: now)
        campaign.state = .queued
        var waiting = SGJob(idempotencyKey: "w", account: zaloAccount, priority: .customerWaiting, createdAt: now.addingTimeInterval(10))
        waiting.state = .queued
        var other = SGJob(idempotencyKey: "o", account: telegramAccount, priority: .customerWaiting, createdAt: now)
        other.state = .queued
        XCTAssertTrue(queue.enqueue(campaign))
        XCTAssertTrue(queue.enqueue(waiting))
        XCTAssertTrue(queue.enqueue(other))
        XCTAssertFalse(queue.enqueue(waiting))
        XCTAssertEqual(queue.nextReady(account: zaloAccount, now: now.addingTimeInterval(20))?.idempotencyKey, "w")
        XCTAssertEqual(queue.activeCount(account: telegramAccount), 1)
    }

    func testAutomationDecisionOrder() {
        let now = Date(timeIntervalSince1970: 100_000)
        let account = SGBusinessAccount(key: zaloAccount, displayName: "Shop")
        let conversation = SGConversationKey(account: zaloAccount, remoteConversationID: "u1")
        let event = SGInboundEvent(
            message: SGMessageKey(conversation: conversation, remoteMessageID: "m1"),
            senderID: "u1",
            text: "Shop ơi giá bao nhiêu?",
            receivedAt: now
        )
        let engine = SGAutomationEngine(rules: [
            SGKeywordRule(id: "price", keywords: ["giá"], replyTemplate: "Dạ giá là {price}")
        ])
        var flags = SGFeatureFlags(automation: true, zalo: true)
        var context = SGAutomationContext(flags: flags, account: account, now: now)
        XCTAssertEqual(engine.decide(event: event, context: context), .fixedRule(ruleID: "price"))

        context.lastManualReplyAt = now.addingTimeInterval(-60)
        XCTAssertEqual(engine.decide(event: event, context: context), .ignore(reason: "manual-takeover"))

        flags.killSwitch = true
        context.flags = flags
        context.lastManualReplyAt = nil
        XCTAssertEqual(engine.decide(event: event, context: context), .ignore(reason: "kill-switch"))
    }

    func testAutomationStaleAndSelfIgnored() {
        let now = Date(timeIntervalSince1970: 100_000)
        let account = SGBusinessAccount(key: zaloAccount, displayName: "Shop")
        let conversation = SGConversationKey(account: zaloAccount, remoteConversationID: "u1")
        let stale = SGInboundEvent(
            message: SGMessageKey(conversation: conversation, remoteMessageID: "m2"),
            senderID: "u1",
            text: "hi",
            receivedAt: now.addingTimeInterval(-3600)
        )
        let engine = SGAutomationEngine()
        let context = SGAutomationContext(
            flags: SGFeatureFlags(automation: true, aiAutoReply: true, zalo: true),
            account: account,
            now: now
        )
        XCTAssertEqual(engine.decide(event: stale, context: context), .ignore(reason: "stale-event"))
    }

    func testInMemoryStoreInboxOrderAndUnread() {
        let store = SGInMemoryBusinessStore()
        let now = Date(timeIntervalSince1970: 100_000)
        store.upsertConversation(SGConversationSummary(
            key: SGConversationKey(account: zaloAccount, remoteConversationID: "a"),
            title: "A", lastMessageAt: now, unreadCount: 2
        ))
        store.upsertConversation(SGConversationSummary(
            key: SGConversationKey(account: telegramAccount, remoteConversationID: "b"),
            title: "B", lastMessageAt: now.addingTimeInterval(-100), unreadCount: 5, isPinned: true
        ))
        store.upsertConversation(SGConversationSummary(
            key: SGConversationKey(account: zaloAccount, remoteConversationID: "c"),
            title: "C", lastMessageAt: now.addingTimeInterval(100), unreadCount: 9, isMuted: true
        ))
        XCTAssertEqual(store.conversations(platform: nil).first?.title, "B")
        XCTAssertEqual(store.conversations(platform: .zalo).count, 2)
        XCTAssertEqual(store.totalUnread, 7)
    }

    func testSchemaMigrations() {
        XCTAssertEqual(SGBusinessSchema.currentVersion, 3)
        XCTAssertFalse(SGBusinessSchema.statements(fromVersion: 0).isEmpty)
        // DB v1 nâng cấp lên v2 phải có lệnh tạo bảng safety_state.
        XCTAssertTrue(SGBusinessSchema.statements(fromVersion: 1)
            .contains { $0.contains("safety_state") })
        // DB v2 nâng cấp lên v3 phải có bảng đối soát/vận đơn.
        XCTAssertTrue(SGBusinessSchema.statements(fromVersion: 2)
            .contains { $0.contains("CREATE TABLE IF NOT EXISTS payments") })
        XCTAssertTrue(SGBusinessSchema.statements(fromVersion: 2)
            .contains { $0.contains("CREATE TABLE IF NOT EXISTS shipments") })
        XCTAssertTrue(SGBusinessSchema.statements(fromVersion: 3).isEmpty)
    }

    func testCustomerScoreClamped() {
        XCTAssertEqual(SGCustomer(displayName: "X", score: 150).score, 100)
        XCTAssertEqual(SGCustomer(displayName: "X", score: -5).score, 0)
    }

    /// Hàng đợi bền vững: payload, claim trùng, lease recovery -> unknown,
    /// retry backoff/dead-letter, idempotency vĩnh viễn kể cả terminal.
    func testDurableJobQueueClaimLeaseRetryDeadLetter() {
        let store = SGInMemoryJobStore()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var job = SGJob(
            idempotencyKey: "job-1", account: zaloAccount, state: .queued,
            createdAt: now,
            payload: SGJobPayload(channel: .zaloText, recipientID: "c1", text: "Xin chào"))
        XCTAssertTrue(store.enqueueJob(job))
        XCTAssertFalse(store.enqueueJob(job))

        // Claim trùng: worker thứ hai không lấy được job đang chạy.
        let claimed = store.claimNextJob(account: zaloAccount, owner: "w1", now: now, leaseDuration: 60)
        XCTAssertEqual(claimed?.state, .running)
        XCTAssertEqual(claimed?.attempts, 1)
        XCTAssertEqual(claimed?.payload?.text, "Xin chào")
        XCTAssertNil(store.claimNextJob(account: zaloAccount, owner: "w2", now: now, leaseDuration: 60))

        // Lease chưa hết hạn: không recovery. Quá hạn: unknown, không retry.
        XCTAssertTrue(store.recoverExpiredJobLeases(now: now.addingTimeInterval(30)).isEmpty)
        let recovered = store.recoverExpiredJobLeases(now: now.addingTimeInterval(61))
        XCTAssertEqual(recovered.first?.state, .unknown)
        XCTAssertEqual(store.job(idempotencyKey: "job-1")?.state, .unknown)
        XCTAssertNil(store.claimNextJob(account: zaloAccount, owner: "w2",
                                        now: now.addingTimeInterval(3600), leaseDuration: 60))
        // Idempotency vĩnh viễn: job unknown/terminal vẫn không xếp lại.
        XCTAssertFalse(store.enqueueJob(job))

        // Retry backoff: lỗi tạm lần 1 chờ 30s, lần 2 chờ 60s, hết lượt dead-letter.
        job = SGJob(idempotencyKey: "job-2", account: zaloAccount, state: .queued,
                    createdAt: now, maxAttempts: 3)
        XCTAssertTrue(store.enqueueJob(job))
        var attempt = store.claimNextJob(account: zaloAccount, owner: "w1", now: now, leaseDuration: 60)!
        sgApplyTransientFailure(&attempt, error: "not-connected", now: now)
        XCTAssertEqual(attempt.state, .queued)
        XCTAssertEqual(attempt.notBefore, now.addingTimeInterval(30))
        store.updateJob(attempt)
        XCTAssertNil(store.claimNextJob(account: zaloAccount, owner: "w1",
                                        now: now.addingTimeInterval(29), leaseDuration: 60))
        attempt = store.claimNextJob(account: zaloAccount, owner: "w1",
                                     now: now.addingTimeInterval(30), leaseDuration: 60)!
        sgApplyTransientFailure(&attempt, error: "not-connected", now: now.addingTimeInterval(30))
        XCTAssertEqual(attempt.notBefore, now.addingTimeInterval(90))
        store.updateJob(attempt)
        attempt = store.claimNextJob(account: zaloAccount, owner: "w1",
                                     now: now.addingTimeInterval(90), leaseDuration: 60)!
        sgApplyTransientFailure(&attempt, error: "not-connected", now: now.addingTimeInterval(90))
        XCTAssertEqual(attempt.state, .deadLetter)
        XCTAssertTrue(attempt.state.isTerminal)
    }
}

extension BusinessCoreTests {
    func testDedupeRestoreWithDuplicateKeys() {
        var registry = SGDedupeRegistry(capacity: 3)
        registry.restore(SGDedupeSnapshot(keys: ["a", "b", "a", "c"]))
        XCTAssertTrue(registry.contains("a"))
        XCTAssertFalse(registry.register("a"))
        XCTAssertTrue(registry.register("d"))
        // "b" cũ nhất bị evict, "a" vẫn còn.
        XCTAssertFalse(registry.contains("b"))
        XCTAssertTrue(registry.contains("a"))
    }

    func testRateLimiterFutureEventsDoNotBlockPresent() {
        var limiter = SGRateLimiter(perMinute: 1, perDay: 100)
        let now = Date()
        limiter.record(account: zaloAccount, now: now.addingTimeInterval(3600))
        XCTAssertTrue(limiter.canSend(account: zaloAccount, now: now))
        limiter.record(account: zaloAccount, now: now)
        XCTAssertFalse(limiter.canSend(account: zaloAccount, now: now))
        limiter.release(account: zaloAccount, at: now)
        XCTAssertTrue(limiter.canSend(account: zaloAccount, now: now))
        XCTAssertEqual(limiter.sentToday(account: zaloAccount, now: now), 0)
    }

    func testIdentityNormalizationAndTransientFailureGuard() throws {
        let identity = SGCustomerIdentity(
            platform: .telegram, remoteUserID: "  u1  ", account: zaloAccount)
        XCTAssertEqual(identity.platform, .zalo)
        XCTAssertEqual(identity.remoteUserID, "u1")

        let policy = try JSONDecoder().decode(
            SGJobRetryPolicy.self,
            from: Data(#"{"maxAttempts":0,"baseDelay":-5,"maxDelay":-1}"#.utf8))
        XCTAssertEqual(policy.maxAttempts, 1)
        XCTAssertEqual(policy.delay(afterAttempt: 1), 0)

        var job = SGJob(
            idempotencyKey: "k", account: zaloAccount, state: .queued,
            createdAt: Date(timeIntervalSince1970: 1000))
        let notBefore = job.notBefore
        sgApplyTransientFailure(&job, error: "x", now: Date())
        XCTAssertEqual(job.state, .queued)
        XCTAssertEqual(job.notBefore, notBefore)
    }

    /// Bản sao cũ của worker không ghi đè unknown thành queued.
    func testInMemoryJobUpdateGuard() {
        let store = SGInMemoryJobStore()
        let now = Date()
        var job = SGJob(
            idempotencyKey: "k1", account: zaloAccount, state: .queued, createdAt: now)
        XCTAssertTrue(store.enqueueJob(job))
        let claimed = store.claimNextJob(
            account: zaloAccount, owner: "w1", now: now, leaseDuration: 60)!
        _ = store.recoverExpiredJobLeases(now: now.addingTimeInterval(61))
        XCTAssertEqual(store.job(id: job.id)?.state, .unknown)
        var stale = claimed
        sgApplyTransientFailure(&stale, error: "not-connected", now: now.addingTimeInterval(62))
        XCTAssertEqual(stale.state, .queued)
        store.updateJob(stale)
        XCTAssertEqual(store.job(id: job.id)?.state, .unknown)
        job = claimed
        _ = job.transition(to: .succeeded)
        job.updatedAt = now.addingTimeInterval(63)
        store.updateJob(job)
        XCTAssertEqual(store.job(id: job.id)?.state, .succeeded)
    }
}
