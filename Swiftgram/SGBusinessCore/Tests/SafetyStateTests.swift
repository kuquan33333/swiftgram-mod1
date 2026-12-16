import XCTest
@testable import SGBusinessCore

/// Nguyên tử an toàn bền vững: claim/CAS/TTL/chiếm suất phải đúng cả khi
/// nhiều instance dùng chung một safety store (restart, hai client cùng nick).
final class SafetyStateTests: XCTestCase {
    private let account = SGAccountKey(platform: .zalo, localAccountID: "shop1")
    private var conversation: SGConversationKey {
        SGConversationKey(account: account, remoteConversationID: "u1")
    }

    func testDedupeClaimOnceAndTTLExpiry() {
        let safety = SGInMemorySafetyStateStore()
        let now = Date()
        XCTAssertTrue(safety.registerSafetyDedupeKey("k1", ttl: 60, now: now))
        XCTAssertFalse(safety.registerSafetyDedupeKey("k1", ttl: 60, now: now.addingTimeInterval(30)))
        // Hết TTL thì khoá được đăng ký lại như sự kiện mới.
        XCTAssertTrue(safety.registerSafetyDedupeKey("k1", ttl: 60, now: now.addingTimeInterval(61)))
        XCTAssertFalse(safety.registerSafetyDedupeKey("k1", ttl: 60, now: now.addingTimeInterval(62)))
    }

    func testPrivateReplyClaimOnceAndRelease() {
        let safety = SGInMemorySafetyStateStore()
        XCTAssertTrue(safety.claimSafetyPrivateReply(pageID: "p1", commentID: "c1"))
        XCTAssertFalse(safety.claimSafetyPrivateReply(pageID: "p1", commentID: "c1"))
        XCTAssertTrue(safety.hasSafetyPrivateReplyClaim(pageID: "p1", commentID: "c1"))
        // Bình luận/Page khác không bị ảnh hưởng.
        XCTAssertTrue(safety.claimSafetyPrivateReply(pageID: "p1", commentID: "c2"))
        XCTAssertTrue(safety.claimSafetyPrivateReply(pageID: "p2", commentID: "c1"))
        // Transport chắc chắn chưa gửi thì mở khoá để thử lại.
        safety.releaseSafetyPrivateReply(pageID: "p1", commentID: "c1")
        XCTAssertFalse(safety.hasSafetyPrivateReplyClaim(pageID: "p1", commentID: "c1"))
        XCTAssertTrue(safety.claimSafetyPrivateReply(pageID: "p1", commentID: "c1"))
    }

    func testTakeoverMonotonicAndExpiry() {
        let safety = SGInMemorySafetyStateStore()
        let now = Date()
        safety.recordSafetyTakeover(conversation: conversation, at: now)
        XCTAssertEqual(safety.safetyTakeoverDate(conversation: conversation), now)
        // Mốc cũ hơn không ghi đè lùi.
        safety.recordSafetyTakeover(conversation: conversation, at: now.addingTimeInterval(-3600))
        XCTAssertEqual(safety.safetyTakeoverDate(conversation: conversation), now)
        XCTAssertEqual(safety.safetyTakeoverEntries(now: now).count, 1)
        XCTAssertTrue(safety.safetyTakeoverEntries(now: now.addingTimeInterval(25 * 3600)).isEmpty)

        // Mốc đã quá TTL 24 giờ coi như không còn takeover.
        let stale = SGInMemorySafetyStateStore()
        stale.recordSafetyTakeover(
            conversation: conversation, at: now.addingTimeInterval(-25 * 3600))
        XCTAssertNil(stale.safetyTakeoverDate(conversation: conversation))
    }

    func testFacebookWindowMonotonicAndNeedsLogin() {
        let safety = SGInMemorySafetyStateStore()
        let now = Date()
        safety.recordSafetyFacebookWindow(pageID: "p1", psid: "u1", at: now)
        safety.recordSafetyFacebookWindow(
            pageID: "p1", psid: "u1", at: now.addingTimeInterval(-3600))
        XCTAssertEqual(safety.safetyFacebookWindowDate(pageID: "p1", psid: "u1"), now)
        XCTAssertNil(safety.safetyFacebookWindowDate(pageID: "p1", psid: "u2"))

        XCTAssertNil(safety.safetyFacebookNeedsLogin(pageID: "p1"))
        safety.setSafetyFacebookNeedsLogin(pageID: "p1", true)
        XCTAssertEqual(safety.safetyFacebookNeedsLogin(pageID: "p1"), true)
        safety.setSafetyFacebookNeedsLogin(pageID: "p1", false)
        XCTAssertEqual(safety.safetyFacebookNeedsLogin(pageID: "p1"), false)
    }

    func testRateLimitSlotMinuteAndDayWindows() {
        let safety = SGInMemorySafetyStateStore()
        let now = Date()
        XCTAssertTrue(safety.acquireRateLimitSlot(
            scope: "test", account: account, perMinute: 1, perDay: 100, now: now))
        XCTAssertFalse(safety.acquireRateLimitSlot(
            scope: "test", account: account, perMinute: 1, perDay: 100,
            now: now.addingTimeInterval(30)))
        XCTAssertTrue(safety.acquireRateLimitSlot(
            scope: "test", account: account, perMinute: 1, perDay: 100,
            now: now.addingTimeInterval(61)))
        // Scope khác và nick khác có trần riêng.
        XCTAssertTrue(safety.acquireRateLimitSlot(
            scope: "other", account: account, perMinute: 1, perDay: 100, now: now))

        let daily = SGInMemorySafetyStateStore()
        XCTAssertTrue(daily.acquireRateLimitSlot(
            scope: "test", account: account, perMinute: 100, perDay: 2, now: now))
        XCTAssertTrue(daily.acquireRateLimitSlot(
            scope: "test", account: account, perMinute: 100, perDay: 2,
            now: now.addingTimeInterval(61)))
        XCTAssertFalse(daily.acquireRateLimitSlot(
            scope: "test", account: account, perMinute: 100, perDay: 2,
            now: now.addingTimeInterval(122)))
        // Qua 24 giờ sự kiện cũ hết hạn, gửi lại được.
        XCTAssertTrue(daily.acquireRateLimitSlot(
            scope: "test", account: account, perMinute: 100, perDay: 2,
            now: now.addingTimeInterval(24 * 3600 + 1)))
    }

    func testCompareAndSwap() {
        let safety = SGInMemorySafetyStateStore()
        let now = Date()
        XCTAssertTrue(safety.compareAndSwapSafetyData(
            forKey: "k", expected: nil, newValue: Data("a".utf8),
            expiresAt: nil, now: now))
        XCTAssertFalse(safety.compareAndSwapSafetyData(
            forKey: "k", expected: nil, newValue: Data("b".utf8),
            expiresAt: nil, now: now))
        XCTAssertFalse(safety.compareAndSwapSafetyData(
            forKey: "k", expected: Data("x".utf8), newValue: Data("b".utf8),
            expiresAt: nil, now: now))
        XCTAssertTrue(safety.compareAndSwapSafetyData(
            forKey: "k", expected: Data("a".utf8), newValue: Data("b".utf8),
            expiresAt: nil, now: now))
        XCTAssertEqual(safety.safetyData(forKey: "k"), Data("b".utf8))
        XCTAssertTrue(safety.compareAndSwapSafetyData(
            forKey: "k", expected: Data("b".utf8), newValue: nil,
            expiresAt: nil, now: now))
        XCTAssertNil(safety.safetyData(forKey: "k"))
    }

    func testConcurrentClaimAndRateSlotDoNotDuplicate() {
        let safety = SGInMemorySafetyStateStore()
        let now = Date()
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var value = 0
            func increment() { lock.lock(); value += 1; lock.unlock() }
        }
        let claims = Counter()
        DispatchQueue.concurrentPerform(iterations: 50) { _ in
            if safety.claimSafetyPrivateReply(pageID: "p1", commentID: "c1", now: now) {
                claims.increment()
            }
        }
        XCTAssertEqual(claims.value, 1)

        let slots = Counter()
        let rateAccount = account
        DispatchQueue.concurrentPerform(iterations: 50) { _ in
            if safety.acquireRateLimitSlot(
                scope: "test", account: rateAccount, perMinute: 3, perDay: 100, now: now) {
                slots.increment()
            }
        }
        XCTAssertEqual(slots.value, 3)
    }

    /// Hai coordinator cùng safety store (không phải restart tuần tự mà
    /// sống đồng thời): dedupe, takeover và trần gửi vẫn dùng chung.
    func testTwoCoordinatorsShareSafetyState() {
        let now = Date()
        let safety = SGInMemorySafetyStateStore()
        let store = SGInMemoryBusinessStore()
        store.upsertAccount(SGBusinessAccount(key: account, displayName: "Shop"))
        let flags = SGFeatureFlags(automation: true, aiAutoReply: true, zalo: true)
        let first = SGBusinessCoordinator(flags: flags, store: store, safetyStore: safety)
        let second = SGBusinessCoordinator(flags: flags, store: store, safetyStore: safety)
        first.rateLimiter = SGRateLimiter(perMinute: 1, perDay: 10)
        second.rateLimiter = SGRateLimiter(perMinute: 1, perDay: 10)

        let event = SGInboundEvent(
            message: SGMessageKey(conversation: conversation, remoteMessageID: "m1"),
            senderID: "u1", text: "hi", receivedAt: now)
        let summary = SGConversationSummary(
            key: conversation, title: "U1", lastMessageAt: now, unreadCount: 1)
        XCTAssertEqual(
            first.handleInbound(event: event, summary: summary, customer: nil, now: now),
            .aiReply)
        XCTAssertEqual(
            second.handleInbound(event: event, summary: summary, customer: nil, now: now),
            .ignore(reason: "duplicate"))

        first.recordManualReply(conversation: conversation, at: now)
        XCTAssertEqual(second.lastManualReplyAt(for: conversation), now)

        XCTAssertTrue(first.enqueueReply(
            account: account, conversation: conversation,
            idempotencyKey: "r1", priority: .automation, now: now))
        // Trần 1/phút dùng chung: coordinator thứ hai bị chặn ngay.
        XCTAssertFalse(second.enqueueReply(
            account: account, conversation: conversation,
            idempotencyKey: "r2", priority: .automation, now: now))
    }
}

extension SafetyStateTests {
    /// Suất hẹn tương lai không chặn gửi ngay; nhả suất giải phóng trần.
    func testFutureSlotDoesNotBlockPresentAndReleaseFreesSlot() {
        let safety = SGInMemorySafetyStateStore()
        let now = Date()
        XCTAssertTrue(safety.acquireRateLimitSlot(
            scope: "test", account: account, perMinute: 1, perDay: 100,
            now: now.addingTimeInterval(3600)))
        XCTAssertTrue(safety.acquireRateLimitSlot(
            scope: "test", account: account, perMinute: 1, perDay: 100, now: now))
        XCTAssertFalse(safety.acquireRateLimitSlot(
            scope: "test", account: account, perMinute: 1, perDay: 100, now: now))
        safety.releaseRateLimitSlot(scope: "test", account: account, at: now)
        XCTAssertTrue(safety.acquireRateLimitSlot(
            scope: "test", account: account, perMinute: 1, perDay: 100, now: now))
    }
}

extension SafetyStateTests {
    private struct ThrowingEncodable: Encodable {
        func encode(to encoder: Encoder) throws {
            throw EncodingError.invalidValue(
                self, EncodingError.Context(
                    codingPath: [], debugDescription: "boom"))
        }
    }

    func testSafetyEncodeFailureDoesNotDeleteExistingValue() {
        let safety = SGInMemorySafetyStateStore()
        safety.setSafetyValue(["consent-kept"], forKey: "consent.records.v1")
        safety.setSafetyValue(ThrowingEncodable(), forKey: "consent.records.v1")
        XCTAssertEqual(
            safety.safetyValue([String].self, forKey: "consent.records.v1"),
            ["consent-kept"])
    }

    func testConnectedPlatformFlagsAndRunningPausedTransition() {
        var flags = SGFeatureFlags(killSwitch: true)
        XCTAssertFalse(flags.platformEnabled(.zalo))
        flags.enableConnectedPlatform(.zalo)
        flags.enableConnectedPlatform(.facebookPage)
        flags.enableConnectedPlatform(.facebookPersonal)
        XCTAssertTrue(flags.zalo)
        XCTAssertTrue(flags.facebookPage)
        XCTAssertFalse(flags.facebookPersonalExperiment)
        XCTAssertTrue(flags.killSwitch)
        XCTAssertFalse(flags.platformEnabled(.zalo))
        flags.killSwitch = false
        XCTAssertTrue(flags.platformEnabled(.zalo))
        XCTAssertTrue(SGJobState.running.canTransition(to: .paused))
        XCTAssertFalse(SGJobState.succeeded.canTransition(to: .paused))
    }
}
