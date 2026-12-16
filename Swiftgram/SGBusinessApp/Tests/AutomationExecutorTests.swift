import XCTest
import SGBusinessCore
import SGAIEngine
@testable import SGBusinessApp

final class AutomationExecutorTests: XCTestCase {
    private let zaloKey = SGAccountKey(platform: .zalo, localAccountID: "zalo-1")
    private let pageKey = SGAccountKey(platform: .facebookPage, localAccountID: "page-1")
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private final class MockSender: @unchecked Sendable {
        var requests: [SGAutomationSendRequest] = []
        var failAfter: Int?
        func send(_ request: SGAutomationSendRequest) -> SGJob? {
            requests.append(request)
            if let failAfter, requests.count > failAfter { return nil }
            return SGJob(
                idempotencyKey: request.idempotencyKey,
                account: request.account,
                conversation: request.conversation,
                priority: request.priority,
                state: .queued,
                createdAt: request.now,
                payload: SGJobPayload(
                    channel: request.route.channel,
                    recipientID: request.recipientID,
                    text: request.text,
                    metadata: request.metadata))
        }
    }

    private final class Box<T>: @unchecked Sendable {
        var value: T
        init(_ value: T) { self.value = value }
    }

    private struct Fixture {
        var executor: SGAutomationExecutor
        var coordinator: SGBusinessCoordinator
        var safety: SGInMemorySafetyStateStore
        var sender: MockSender
        var notifications: Box<[SGAutomationHandoffTask]>
        var customer: SGCustomer
    }

    private func makeFixture(
        rules: [SGKeywordRule] = [],
        ai: @escaping SGAutomationExecutor.AIReplyProvider = { _, _ in
            .needsHuman(reason: "ai-not-configured", draft: "")
        },
        config: SGAutomationExecutorConfig = SGAutomationExecutorConfig(
            conversationCooldown: 0),
        workingHours: SGWorkingHours = SGWorkingHours(enabled: false),
        safety: SGInMemorySafetyStateStore = SGInMemorySafetyStateStore(),
        store: SGInMemoryBusinessStore = SGInMemoryBusinessStore()
    ) -> Fixture {
        let coordinator = SGBusinessCoordinator(
            flags: SGFeatureFlags(
                automation: true, aiAutoReply: true, zalo: true, facebookPage: true),
            store: store, safetyStore: safety)
        coordinator.store.upsertAccount(SGBusinessAccount(key: zaloKey, displayName: "Nick Zalo"))
        coordinator.store.upsertAccount(SGBusinessAccount(key: pageKey, displayName: "Fanpage"))
        let customer = SGCustomer(displayName: "Chị Lan")
        coordinator.store.upsertCustomer(customer)
        let sender = MockSender()
        let notifications = Box<[SGAutomationHandoffTask]>([])
        let executor = SGAutomationExecutor(
            coordinator: coordinator,
            safetyStore: safety,
            config: config,
            rulesProvider: { rules },
            workingHoursProvider: { workingHours },
            aiReplyProvider: ai,
            sender: { request in sender.send(request) },
            handoffNotifier: { task in notifications.value.append(task) })
        return Fixture(
            executor: executor, coordinator: coordinator, safety: safety,
            sender: sender, notifications: notifications, customer: customer)
    }

    private func event(
        account: SGAccountKey, conversation: String, id: String,
        text: String, at: Date, fromSelf: Bool = false
    ) -> SGInboundEvent {
        SGInboundEvent(
            message: SGMessageKey(
                conversation: SGConversationKey(
                    account: account, remoteConversationID: conversation),
                remoteMessageID: id),
            senderID: fromSelf ? "me" : conversation,
            text: text, receivedAt: at, isFromSelf: fromSelf)
    }

    private func summary(
        account: SGAccountKey, conversation: String, at: Date,
        kind: SGConversationKind = .direct, customerID: UUID? = nil
    ) -> SGConversationSummary {
        SGConversationSummary(
            key: SGConversationKey(account: account, remoteConversationID: conversation),
            kind: kind, title: "Khách", lastMessageAt: at, customerID: customerID)
    }

    func testKeywordReplyEnqueuesZaloJobWithRenderedNameAndLog() async {
        let fixture = makeFixture(rules: [
            SGKeywordRule(
                id: "gia", keywords: ["giá"],
                replyTemplate: "Dạ {ten} ơi, shop gửi bảng giá ngay ạ."),
        ])
        let result = await fixture.executor.execute(
            event: event(account: zaloKey, conversation: "u1", id: "m1",
                         text: "Shop ơi giá bao nhiêu?", at: t0),
            summary: summary(account: zaloKey, conversation: "u1", at: t0,
                             customerID: fixture.customer.id),
            customer: fixture.customer,
            route: .zalo(isGroup: false), now: t0)
        XCTAssertEqual(result.action, .enqueued)
        XCTAssertEqual(result.jobIDs.count, 1)
        XCTAssertEqual(fixture.sender.requests.count, 1)
        XCTAssertEqual(fixture.sender.requests[0].route, .zalo(isGroup: false))
        XCTAssertTrue(fixture.sender.requests[0].text.contains("Chị Lan"))
        XCTAssertTrue(fixture.sender.requests[0].idempotencyKey.contains("rule-gia"))
        XCTAssertEqual(fixture.sender.requests[0].metadata["inboundMessageID"], "m1")
        XCTAssertEqual(fixture.executor.automationLog().first?.action, "enqueued")
        XCTAssertTrue(fixture.executor.openHandoffTasks().isEmpty)
    }

    func testKeywordMatchingIsDiacriticAndWordBoundaryAware() {
        let rule = SGKeywordRule(id: "gia", keywords: ["gia"], replyTemplate: "x")
        XCTAssertTrue(rule.matches("Giá bao nhiêu shop?"))
        // Không khớp giữa một từ khác (substring thuần sẽ khớp sai):
        XCTAssertFalse(rule.matches("magiac"))
    }

    func testAIReplySplitsBubblesIntoFacebookJobs() async {
        let fixture = makeFixture(ai: { _, _ in
            .ok("Dạ em chào chị, mẫu chị hỏi shop vẫn còn đủ màu và đủ size ạ.\n\nChị muốn em giữ màu nào để em kiểm tra kho giúp chị ạ?")
        })
        let result = await fixture.executor.execute(
            event: event(account: pageKey, conversation: "psid1", id: "f1",
                         text: "Mẫu này còn không shop?", at: t0),
            summary: summary(account: pageKey, conversation: "psid1", at: t0,
                             kind: .pageInbox, customerID: fixture.customer.id),
            customer: fixture.customer,
            route: .facebookMessage, now: t0)
        XCTAssertEqual(result.action, .enqueued)
        XCTAssertEqual(fixture.sender.requests.count, 2)
        XCTAssertTrue(fixture.sender.requests.allSatisfy { $0.route == .facebookMessage })
        XCTAssertTrue(fixture.sender.requests.first?.idempotencyKey.hasSuffix(":0") == true)
        XCTAssertTrue(fixture.sender.requests.last?.idempotencyKey.hasSuffix(":1") == true)
    }

    func testFacebookCommentUsesPrivateReplyRoute() async {
        let fixture = makeFixture(rules: [
            SGKeywordRule(id: "inbox", keywords: ["inbox"], replyTemplate: "Shop đã nhắn riêng cho {ten} ạ."),
        ])
        let result = await fixture.executor.execute(
            event: event(account: pageKey, conversation: "psid2", id: "c1",
                         text: "inbox mình với", at: t0),
            summary: summary(account: pageKey, conversation: "psid2", at: t0,
                             kind: .pageInbox, customerID: fixture.customer.id),
            customer: fixture.customer,
            route: .facebookPrivateReply(commentID: "comment-9"), now: t0)
        XCTAssertEqual(result.action, .enqueued)
        XCTAssertEqual(fixture.sender.requests.first?.recipientID, "comment-9")
        XCTAssertEqual(
            fixture.sender.requests.first?.route,
            .facebookPrivateReply(commentID: "comment-9"))
    }

    func testAINeedsHumanCreatesHandoffTaskNotificationAndDedupes() async {
        let fixture = makeFixture(ai: { _, _ in
            .needsHuman(reason: "complaint", draft: "Em xin lỗi chị ạ.")
        })
        for index in 0..<2 {
            let at = t0.addingTimeInterval(Double(index * 60))
            let result = await fixture.executor.execute(
                event: event(account: zaloKey, conversation: "u2", id: "m\(index)",
                             text: "Shop làm ăn kiểu gì vậy \(index)?", at: at),
                summary: summary(account: zaloKey, conversation: "u2", at: at,
                                 customerID: fixture.customer.id),
                customer: fixture.customer,
                route: .zalo(isGroup: false), now: at)
            XCTAssertEqual(result.action, .handoff)
            XCTAssertNotNil(result.handoffTaskID)
        }
        XCTAssertTrue(fixture.sender.requests.isEmpty)
        XCTAssertEqual(fixture.executor.openHandoffTasks().count, 1)
        XCTAssertEqual(fixture.executor.openHandoffTasks().first?.draft, "Em xin lỗi chị ạ.")
        XCTAssertEqual(fixture.notifications.value.count, 1)
        XCTAssertNotNil(
            fixture.coordinator.store.customer(id: fixture.customer.id)?.nextFollowUpAt)
        XCTAssertEqual(fixture.executor.automationLog().count, 2)
    }

    func testManualSelfMessageRecordsTakeoverButAutomationEchoDoesNot() async {
        let fixture = makeFixture(rules: [
            SGKeywordRule(id: "gia", keywords: ["giá"], replyTemplate: "Dạ giá shop gửi {ten} ngay ạ."),
            SGKeywordRule(id: "chao", keywords: ["chào"], replyTemplate: "Dạ shop chào {ten} ạ."),
        ])
        // Automation trả lời trước.
        _ = await fixture.executor.execute(
            event: event(account: zaloKey, conversation: "u3", id: "m1",
                         text: "Chào shop", at: t0),
            summary: summary(account: zaloKey, conversation: "u3", at: t0,
                             customerID: fixture.customer.id),
            customer: fixture.customer, route: .zalo(isGroup: false), now: t0)
        XCTAssertEqual(fixture.sender.requests.count, 1)
        // Echo của chính automation quay về: không takeover.
        let echoAt = t0.addingTimeInterval(30)
        let echo = await fixture.executor.execute(
            event: event(account: zaloKey, conversation: "u3", id: "echo1",
                         text: fixture.sender.requests[0].text, at: echoAt, fromSelf: true),
            summary: summary(account: zaloKey, conversation: "u3", at: echoAt),
            customer: nil, route: .zalo(isGroup: false), now: echoAt)
        XCTAssertEqual(echo.reason, "automation-echo")
        // Khách nhắn tiếp vẫn được automation trả lời.
        let nextAt = t0.addingTimeInterval(120)
        let next = await fixture.executor.execute(
            event: event(account: zaloKey, conversation: "u3", id: "m2",
                         text: "Chào shop, giá mẫu này sao ạ?", at: nextAt),
            summary: summary(account: zaloKey, conversation: "u3", at: nextAt,
                             customerID: fixture.customer.id),
            customer: fixture.customer, route: .zalo(isGroup: false), now: nextAt)
        XCTAssertEqual(next.action, .enqueued)
        // Người thật gửi tay: takeover, khách nhắn sau bị bỏ qua.
        let manualAt = t0.addingTimeInterval(180)
        let manual = await fixture.executor.execute(
            event: event(account: zaloKey, conversation: "u3", id: "manual1",
                         text: "Để anh xử lý cho em", at: manualAt, fromSelf: true),
            summary: summary(account: zaloKey, conversation: "u3", at: manualAt),
            customer: nil, route: .zalo(isGroup: false), now: manualAt)
        XCTAssertEqual(manual.reason, "manual-takeover-recorded")
        let afterAt = t0.addingTimeInterval(240)
        let after = await fixture.executor.execute(
            event: event(account: zaloKey, conversation: "u3", id: "m3",
                         text: "Chào shop", at: afterAt),
            summary: summary(account: zaloKey, conversation: "u3", at: afterAt,
                             customerID: fixture.customer.id),
            customer: fixture.customer, route: .zalo(isGroup: false), now: afterAt)
        XCTAssertEqual(after.action, .ignored)
        XCTAssertEqual(after.reason, "manual-takeover")
    }

    func testCooldownAndRepeatedInboundSuppress() async {
        let fixture = makeFixture(
            rules: [SGKeywordRule(id: "gia", keywords: ["giá"], replyTemplate: "Giá shop gửi {ten} ạ.")],
            config: SGAutomationExecutorConfig(conversationCooldown: 60))
        _ = await fixture.executor.execute(
            event: event(account: zaloKey, conversation: "u4", id: "m1",
                         text: "Giá sao shop?", at: t0),
            summary: summary(account: zaloKey, conversation: "u4", at: t0,
                             customerID: fixture.customer.id),
            customer: fixture.customer, route: .zalo(isGroup: false), now: t0)
        let soon = t0.addingTimeInterval(10)
        let cooled = await fixture.executor.execute(
            event: event(account: zaloKey, conversation: "u4", id: "m2",
                         text: "Giá mẫu kia nữa?", at: soon),
            summary: summary(account: zaloKey, conversation: "u4", at: soon,
                             customerID: fixture.customer.id),
            customer: fixture.customer, route: .zalo(isGroup: false), now: soon)
        XCTAssertEqual(cooled.action, .suppressed)
        XCTAssertEqual(cooled.reason, "conversation-cooldown")
        let later = t0.addingTimeInterval(120)
        let repeated = await fixture.executor.execute(
            event: event(account: zaloKey, conversation: "u4", id: "m3",
                         text: "Giá sao shop?", at: later),
            summary: summary(account: zaloKey, conversation: "u4", at: later,
                             customerID: fixture.customer.id),
            customer: fixture.customer, route: .zalo(isGroup: false), now: later)
        XCTAssertEqual(repeated.action, .suppressed)
        XCTAssertEqual(repeated.reason, "repeated-inbound")
        XCTAssertEqual(fixture.sender.requests.count, 1)
        // Cooldown và repeated-inbound đều tạo việc cho người thật,
        // không nuốt tin của khách im lặng.
        XCTAssertEqual(fixture.executor.openHandoffTasks().count, 2)
    }

    func testEnqueueFailureAndPartialCreateHandoff() async {
        let failing = makeFixture(rules: [
            SGKeywordRule(id: "gia", keywords: ["giá"], replyTemplate: "Giá ạ."),
        ])
        failing.sender.failAfter = 0
        let failed = await failing.executor.execute(
            event: event(account: zaloKey, conversation: "u5", id: "m1",
                         text: "Giá?", at: t0),
            summary: summary(account: zaloKey, conversation: "u5", at: t0,
                             customerID: failing.customer.id),
            customer: failing.customer, route: .zalo(isGroup: false), now: t0)
        XCTAssertEqual(failed.reason, "enqueue-failed")
        XCTAssertEqual(failing.executor.openHandoffTasks().count, 1)

        let partial = makeFixture(ai: { _, _ in .ok("Dạ phần đầu shop đã kiểm tra giúp chị và mẫu này vẫn còn hàng ạ.\n\nCâu hai ạ.") })
        partial.sender.failAfter = 1
        let result = await partial.executor.execute(
            event: event(account: pageKey, conversation: "psid3", id: "f1",
                         text: "Shop tư vấn giúp", at: t0),
            summary: summary(account: pageKey, conversation: "psid3", at: t0,
                             kind: .pageInbox, customerID: partial.customer.id),
            customer: partial.customer, route: .facebookMessage, now: t0)
        XCTAssertEqual(result.reason, "enqueue-partial")
        XCTAssertEqual(result.jobIDs.count, 1)
        XCTAssertEqual(partial.executor.openHandoffTasks().first?.draft, "Câu hai ạ.")
    }

    func testKillSwitchDuringAIBlocksEnqueue() async {
        let coordinatorBox = Box<SGBusinessCoordinator?>(nil)
        let fixture = makeFixture(ai: { _, _ in
            var flags = coordinatorBox.value?.flags ?? SGFeatureFlags()
            flags.killSwitch = true
            coordinatorBox.value?.flags = flags
            return .ok("Dạ shop đây ạ.")
        })
        coordinatorBox.value = fixture.coordinator
        let result = await fixture.executor.execute(
            event: event(account: zaloKey, conversation: "u6", id: "m1",
                         text: "Shop ơi", at: t0),
            summary: summary(account: zaloKey, conversation: "u6", at: t0,
                             customerID: fixture.customer.id),
            customer: fixture.customer, route: .zalo(isGroup: false), now: t0)
        XCTAssertEqual(result.action, .suppressed)
        XCTAssertEqual(result.reason, "kill-switch")
        XCTAssertTrue(fixture.sender.requests.isEmpty)
        XCTAssertEqual(fixture.executor.openHandoffTasks().count, 1)
    }

    func testOutsideWorkingHoursHandsOff() async {
        let fixture = makeFixture(
            rules: [SGKeywordRule(id: "gia", keywords: ["giá"], replyTemplate: "Giá ạ.")],
            workingHours: SGWorkingHours(startMinute: 8 * 60, endMinute: 22 * 60, enabled: true))
        // t0 = 2027-01-15 08:00 UTC; giờ địa phương máy test có thể khác,
        // nên dựng mốc 03:00 giờ địa phương cùng ngày.
        let calendar = Calendar.current
        let night = calendar.date(bySettingHour: 3, minute: 0, second: 0, of: t0) ?? t0
        let result = await fixture.executor.execute(
            event: event(account: zaloKey, conversation: "u7", id: "m1",
                         text: "Giá?", at: night),
            summary: summary(account: zaloKey, conversation: "u7", at: night,
                             customerID: fixture.customer.id),
            customer: fixture.customer, route: .zalo(isGroup: false), now: night)
        XCTAssertEqual(result.action, .handoff)
        XCTAssertEqual(result.reason, "outside-working-hours")
        XCTAssertTrue(fixture.sender.requests.isEmpty)
    }

    func testGroupAIDoesNotAutoReply() async {
        let fixture = makeFixture(ai: { _, _ in .ok("Dạ shop đây ạ.") })
        let result = await fixture.executor.execute(
            event: event(account: zaloKey, conversation: "g1", id: "m1",
                         text: "Shop ơi tư vấn giúp", at: t0),
            summary: summary(account: zaloKey, conversation: "g1", at: t0, kind: .group),
            customer: nil, route: .zalo(isGroup: true), now: t0)
        XCTAssertEqual(result.action, .handoff)
        XCTAssertEqual(result.reason, "group-ai-disabled")
        XCTAssertTrue(fixture.sender.requests.isEmpty)
    }

    func testStateTasksAndLogSurviveExecutorRestart() async {
        let safety = SGInMemorySafetyStateStore()
        let store = SGInMemoryBusinessStore()
        let rules = [SGKeywordRule(id: "gia", keywords: ["giá"], replyTemplate: "Giá ạ.")]
        let first = makeFixture(rules: rules, safety: safety, store: store)
        _ = await first.executor.execute(
            event: event(account: zaloKey, conversation: "u8", id: "m1",
                         text: "Giá?", at: t0),
            summary: summary(account: zaloKey, conversation: "u8", at: t0,
                             customerID: first.customer.id),
            customer: first.customer, route: .zalo(isGroup: false), now: t0)
        // Executor + coordinator mới trên cùng safety store (mô phỏng restart).
        let second = makeFixture(rules: rules, safety: safety, store: store)
        XCTAssertEqual(second.executor.automationLog().count, 1)
        let later = t0.addingTimeInterval(120)
        let repeated = await second.executor.execute(
            event: event(account: zaloKey, conversation: "u8", id: "m2",
                         text: "Giá?", at: later),
            summary: summary(account: zaloKey, conversation: "u8", at: later,
                             customerID: second.customer.id),
            customer: second.customer, route: .zalo(isGroup: false), now: later)
        XCTAssertEqual(repeated.reason, "repeated-inbound")
        XCTAssertTrue(second.sender.requests.isEmpty)
        XCTAssertEqual(second.executor.openHandoffTasks().count, 1)
        if let task = second.executor.openHandoffTasks().first {
            XCTAssertTrue(second.executor.completeHandoffTask(id: task.id, now: later))
            XCTAssertTrue(second.executor.openHandoffTasks().isEmpty)
        } else {
            XCTFail("Thiếu handoff task sau restart")
        }
    }
}

extension AutomationExecutorTests {
    /// Khách hỏi lại cùng câu sau cửa sổ chống lặp phải được trả lời lại,
    /// không bị suppress suốt 24 giờ.
    func testRepeatedInboundAfterWindowRepliesAgain() async {
        let fixture = makeFixture(
            rules: [SGKeywordRule(id: "gia", keywords: ["giá"], replyTemplate: "Giá shop gửi {ten} ạ.")],
            config: SGAutomationExecutorConfig(conversationCooldown: 0, repeatWindow: 60))
        _ = await fixture.executor.execute(
            event: event(account: zaloKey, conversation: "u-repeat", id: "m1",
                         text: "Giá sao shop?", at: t0),
            summary: summary(account: zaloKey, conversation: "u-repeat", at: t0,
                             customerID: fixture.customer.id),
            customer: fixture.customer, route: .zalo(isGroup: false), now: t0)
        let later = t0.addingTimeInterval(180)
        let second = await fixture.executor.execute(
            event: event(account: zaloKey, conversation: "u-repeat", id: "m2",
                         text: "Giá sao shop?", at: later),
            summary: summary(account: zaloKey, conversation: "u-repeat", at: later,
                             customerID: fixture.customer.id),
            customer: fixture.customer, route: .zalo(isGroup: false), now: later)
        XCTAssertEqual(second.action, .enqueued)
        XCTAssertEqual(fixture.sender.requests.count, 2)
    }
}
