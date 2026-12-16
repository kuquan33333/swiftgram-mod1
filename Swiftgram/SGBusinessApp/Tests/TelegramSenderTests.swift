import XCTest
import SGBusinessCore
@testable import SGBusinessApp

final class TelegramSenderTests: XCTestCase {
    private let telegramKey = SGAccountKey(platform: .telegram, localAccountID: "4242")
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private final class MockTelegramSender: SGTelegramMessageSender, @unchecked Sendable {
        var outcomes: [SGTelegramSendOutcome] = []
        private(set) var calls: [(accountID: String, peerID: Int64, text: String)] = []
        func sendTelegramText(
            accountID: String, peerID: Int64, text: String,
            idempotencyKey: String
        ) async -> SGTelegramSendOutcome {
            calls.append((accountID, peerID, text))
            return outcomes.isEmpty ? .enqueued(messageID: "m-1") : outcomes.removeFirst()
        }
    }

    private func job(
        key: String,
        channel: SGJobChannel = .telegramMessage,
        recipient: String = "987654321",
        text: String? = "Xin chào",
        priority: SGJobPriority = .campaign,
        notBefore: Date? = nil,
        metadata: [String: String] = [:]
    ) -> SGJob {
        var job = SGJob(
            idempotencyKey: key, account: telegramKey,
            conversation: SGConversationKey(
                account: telegramKey, remoteConversationID: recipient),
            priority: priority, state: .draft, createdAt: t0,
            notBefore: notBefore,
            payload: SGJobPayload(
                channel: channel, recipientID: recipient, text: text,
                metadata: metadata))
        _ = job.transition(to: .validated)
        _ = job.transition(to: .queued)
        return job
    }

    func testDrainEnqueuesThroughNativeSenderAndMarksSucceeded() async {
        let store = SGInMemoryJobStore()
        XCTAssertTrue(store.enqueueJob(job(
            key: "campaign:1", metadata: ["campaignID": "c1"])))
        let sender = MockTelegramSender()
        let drainer = SGTelegramJobDrainer(jobStore: store)

        let processed = await drainer.drain(
            account: telegramKey, sender: sender, now: t0)
        XCTAssertEqual(processed, 1)
        XCTAssertEqual(sender.calls.count, 1)
        XCTAssertEqual(sender.calls[0].accountID, "4242")
        XCTAssertEqual(sender.calls[0].peerID, 987654321)
        let stored = store.job(idempotencyKey: "campaign:1")
        XCTAssertEqual(stored?.state, .succeeded)
        XCTAssertEqual(stored?.payload?.metadata["nativeEnqueued"], "1")
        XCTAssertEqual(stored?.payload?.metadata["sentMessageID"], "m-1")
    }

    func testClaimNeverTouchesForeignChannelJobOfSameAccount() async {
        let store = SGInMemoryJobStore()
        // Job kênh khác ưu tiên cao hơn đứng đầu: drainer Telegram phải
        // bỏ qua nguyên trạng, không claim rồi đánh unknown như trước.
        XCTAssertTrue(store.enqueueJob(job(
            key: "foreign", channel: .generic, priority: .customerWaiting)))
        XCTAssertTrue(store.enqueueJob(job(key: "telegram:1")))
        let sender = MockTelegramSender()
        let drainer = SGTelegramJobDrainer(jobStore: store)

        let done = await drainer.processNext(
            account: telegramKey, sender: sender, now: t0)
        XCTAssertEqual(done?.idempotencyKey, "telegram:1")
        XCTAssertEqual(store.job(idempotencyKey: "foreign")?.state, .queued)
        XCTAssertEqual(store.job(idempotencyKey: "foreign")?.attempts, 0)
    }

    func testFutureSpacedJobIsNotClaimedEarlyAndGateBlocksClaim() async {
        let store = SGInMemoryJobStore()
        XCTAssertTrue(store.enqueueJob(job(
            key: "spaced", notBefore: t0.addingTimeInterval(600))))
        let sender = MockTelegramSender()
        let drainer = SGTelegramJobDrainer(jobStore: store)
        let early = await drainer.processNext(
            account: telegramKey, sender: sender, now: t0)
        XCTAssertNil(early)
        XCTAssertTrue(sender.calls.isEmpty)

        let closedGate = SGTelegramJobDrainer(jobStore: store, gate: { _ in false })
        let blocked = await closedGate.processNext(
            account: telegramKey, sender: sender,
            now: t0.addingTimeInterval(601))
        XCTAssertNil(blocked)
        XCTAssertEqual(store.job(idempotencyKey: "spaced")?.state, .queued)
        XCTAssertEqual(store.job(idempotencyKey: "spaced")?.attempts, 0)
    }

    func testOutcomeMappingTransientPermanentAmbiguousInvalid() async {
        let store = SGInMemoryJobStore()
        XCTAssertTrue(store.enqueueJob(job(key: "t1")))
        XCTAssertTrue(store.enqueueJob(job(key: "t2")))
        XCTAssertTrue(store.enqueueJob(job(key: "t3")))
        XCTAssertTrue(store.enqueueJob(job(key: "bad", recipient: "0")))
        let sender = MockTelegramSender()
        sender.outcomes = [
            .transientFailure(reason: "account-not-ready"),
            .permanentFailure(reason: "peer-invalid"),
            .ambiguous(reason: "signal-timeout"),
        ]
        let drainer = SGTelegramJobDrainer(jobStore: store)

        // Cùng ưu tiên, cũ trước: thứ tự t1, t2, t3, bad.
        _ = await drainer.processNext(account: telegramKey, sender: sender, now: t0)
        XCTAssertEqual(store.job(idempotencyKey: "t1")?.state, .queued)
        XCTAssertGreaterThan(
            store.job(idempotencyKey: "t1")?.notBefore ?? t0, t0)
        _ = await drainer.processNext(account: telegramKey, sender: sender, now: t0)
        XCTAssertEqual(store.job(idempotencyKey: "t2")?.state, .failed)
        _ = await drainer.processNext(account: telegramKey, sender: sender, now: t0)
        XCTAssertEqual(store.job(idempotencyKey: "t3")?.state, .unknown)
        let invalid = await drainer.processNext(
            account: telegramKey, sender: sender, now: t0)
        XCTAssertEqual(invalid?.state, .failed)
        XCTAssertEqual(invalid?.lastError, "missing-or-invalid-telegram-payload")
        // Job invalid không được gọi sender.
        XCTAssertEqual(sender.calls.count, 3)
    }

    func testDefaultRouteTelegramGroupAndDirect() {
        let direct = SGConversationSummary(
            key: SGConversationKey(account: telegramKey, remoteConversationID: "1"),
            kind: .direct, title: "Khách", lastMessageAt: t0)
        let group = SGConversationSummary(
            key: SGConversationKey(account: telegramKey, remoteConversationID: "2"),
            kind: .group, title: "Nhóm", lastMessageAt: t0)
        XCTAssertEqual(
            SGAutomationExecutor.defaultRoute(summary: direct),
            .telegram(isGroup: false))
        XCTAssertEqual(
            SGAutomationExecutor.defaultRoute(summary: group),
            .telegram(isGroup: true))
        XCTAssertEqual(
            SGAutomationRoute.telegram(isGroup: false).channel, .telegramMessage)
        XCTAssertTrue(SGAutomationRoute.telegram(isGroup: true).isGroupConversation)
    }
}

extension TelegramSenderTests {
    func testJobGatePausesBeforeNativeSender() async {
        let store = SGInMemoryJobStore()
        XCTAssertTrue(store.enqueueJob(job(
            key: "campaign:opted-out",
            metadata: ["campaignID": "c1", "customerID": UUID().uuidString])))
        let sender = MockTelegramSender()
        let drainer = SGTelegramJobDrainer(
            jobStore: store, jobGate: { _ in false })
        let processed = await drainer.processNext(
            account: telegramKey, sender: sender, now: t0)
        XCTAssertEqual(processed?.state, .paused)
        XCTAssertEqual(processed?.lastError, "send-gate-closed")
        XCTAssertTrue(sender.calls.isEmpty)
        XCTAssertEqual(store.job(idempotencyKey: "campaign:opted-out")?.state, .paused)
    }
}
