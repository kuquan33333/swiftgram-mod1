import Foundation
import SGBusinessCore
import SGAIEngine

/// Đường gửi cụ thể của một sự kiện đến. Tầng app xác định từ listener/
/// webhook; executor không tự suy diễn comment thành tin thường hay ngược lại.
public enum SGAutomationRoute: Equatable, Sendable {
    case zalo(isGroup: Bool)
    /// Telegram qua engine gốc: job bền vững kênh `telegramMessage`,
    /// tầng TelegramUI đăng ký sender gọi `enqueueMessages` (xem
    /// `SGTelegramMessageSender`). Chưa đăng ký sender thì job nằm
    /// queued chờ, không gửi nhầm kênh và không báo đã gửi.
    case telegram(isGroup: Bool)
    case facebookMessage
    case facebookPrivateReply(commentID: String)
    /// Kênh chưa có sender automation (Facebook cá nhân): fail-closed,
    /// executor tạo việc handoff thay vì gửi nhầm kênh.
    case unsupported

    public var channel: SGJobChannel {
        switch self {
        case .zalo: return .zaloText
        case .telegram: return .telegramMessage
        case .facebookMessage: return .facebookMessage
        case .facebookPrivateReply: return .facebookPrivateReply
        case .unsupported: return .generic
        }
    }

    /// AI không tự trả lời trong nhóm ở mọi nền tảng (spam/lộ ngữ cảnh);
    /// keyword rule vẫn chạy với cooldown/chống lặp/trần theo hội thoại.
    public var isGroupConversation: Bool {
        switch self {
        case .zalo(let isGroup), .telegram(let isGroup): return isGroup
        case .facebookMessage, .facebookPrivateReply, .unsupported: return false
        }
    }
}

public struct SGAutomationSendRequest: Sendable, Equatable {
    public var account: SGAccountKey
    public var conversation: SGConversationKey
    public var route: SGAutomationRoute
    public var recipientID: String
    public var text: String
    public var idempotencyKey: String
    public var priority: SGJobPriority
    public var metadata: [String: String]
    public var now: Date

    public init(
        account: SGAccountKey,
        conversation: SGConversationKey,
        route: SGAutomationRoute,
        recipientID: String,
        text: String,
        idempotencyKey: String,
        priority: SGJobPriority = .customerWaiting,
        metadata: [String: String] = [:],
        now: Date
    ) {
        self.account = account
        self.conversation = conversation
        self.route = route
        self.recipientID = recipientID
        self.text = text
        self.idempotencyKey = idempotencyKey
        self.priority = priority
        self.metadata = metadata
        self.now = now
    }
}

public enum SGAutomationHandoffState: String, Codable, Sendable, Equatable {
    case open
    case done
}

/// Việc chuyển người thật. Persist trong safety_state/SQLite để restart
/// không mất khách đang chờ; draft chỉ là nháp AI/rule, chưa gửi.
public struct SGAutomationHandoffTask: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var conversation: SGConversationKey
    public var customerID: UUID?
    public var reason: String
    public var inboundMessageID: String
    public var inboundPreview: String
    public var draft: String
    public var createdAt: Date
    public var updatedAt: Date
    public var dueAt: Date
    public var state: SGAutomationHandoffState
    public var notificationCount: Int

    public init(
        id: UUID = UUID(),
        conversation: SGConversationKey,
        customerID: UUID?,
        reason: String,
        inboundMessageID: String,
        inboundPreview: String,
        draft: String = "",
        createdAt: Date,
        dueAt: Date? = nil,
        state: SGAutomationHandoffState = .open,
        notificationCount: Int = 0
    ) {
        self.id = id
        self.conversation = conversation
        self.customerID = customerID
        self.reason = reason
        self.inboundMessageID = inboundMessageID
        self.inboundPreview = String(inboundPreview.prefix(240))
        self.draft = String(draft.prefix(2_000))
        self.createdAt = createdAt
        self.updatedAt = createdAt
        self.dueAt = dueAt ?? createdAt
        self.state = state
        self.notificationCount = notificationCount
    }
}

/// Nhật ký automation bền vững, có trần. Không ghi API key/token; nội dung
/// chỉ giữ preview ngắn để vận hành kiểm tra vì sao bot gửi/không gửi.
public struct SGAutomationLogEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var at: Date
    public var conversation: SGConversationKey
    public var inboundMessageID: String
    public var decision: String
    public var action: String
    public var reason: String
    public var jobIDs: [UUID]
    public var handoffTaskID: UUID?
    public var preview: String

    public init(
        id: UUID = UUID(), at: Date, conversation: SGConversationKey,
        inboundMessageID: String, decision: String, action: String,
        reason: String = "", jobIDs: [UUID] = [], handoffTaskID: UUID? = nil,
        preview: String = ""
    ) {
        self.id = id
        self.at = at
        self.conversation = conversation
        self.inboundMessageID = inboundMessageID
        self.decision = decision
        self.action = action
        self.reason = reason
        self.jobIDs = jobIDs
        self.handoffTaskID = handoffTaskID
        self.preview = String(preview.prefix(160))
    }
}

public enum SGAutomationExecutionAction: String, Sendable, Equatable {
    case ignored
    case enqueued
    case handoff
    case suppressed
}

public struct SGAutomationExecutionResult: Sendable, Equatable {
    public var decision: SGAutomationDecision
    public var action: SGAutomationExecutionAction
    public var reason: String
    public var jobIDs: [UUID]
    public var handoffTaskID: UUID?

    public init(
        decision: SGAutomationDecision,
        action: SGAutomationExecutionAction,
        reason: String = "",
        jobIDs: [UUID] = [],
        handoffTaskID: UUID? = nil
    ) {
        self.decision = decision
        self.action = action
        self.reason = reason
        self.jobIDs = jobIDs
        self.handoffTaskID = handoffTaskID
    }
}

public struct SGAutomationExecutorConfig: Sendable, Equatable {
    /// Khoảng lặng tối thiểu giữa hai lần automation thử trả lời cùng hội thoại.
    public var conversationCooldown: TimeInterval
    /// Cửa sổ chống lặp nội dung đến/đi và đếm số lần trả lời.
    public var repeatWindow: TimeInterval
    public var maxRepliesPerConversation: Int
    /// Việc handoff cùng hội thoại+lý do trong cửa sổ này được gộp.
    public var handoffDedupeWindow: TimeInterval
    public var logLimit: Int
    public var taskLimit: Int

    public init(
        conversationCooldown: TimeInterval = 12,
        repeatWindow: TimeInterval = 10 * 60,
        maxRepliesPerConversation: Int = 4,
        handoffDedupeWindow: TimeInterval = 30 * 60,
        logLimit: Int = 500,
        taskLimit: Int = 300
    ) {
        self.conversationCooldown = max(0, conversationCooldown)
        self.repeatWindow = max(0, repeatWindow)
        self.maxRepliesPerConversation = max(1, maxRepliesPerConversation)
        self.handoffDedupeWindow = max(0, handoffDedupeWindow)
        self.logLimit = max(10, logLimit)
        self.taskLimit = max(10, taskLimit)
    }
}

/// Thực thi quyết định automation thành hành động thật:
/// keyword/AI -> bong bóng -> job queue Zalo/Facebook; handoff -> việc +
/// thông báo; mọi kết quả -> nhật ký bền vững.
///
/// An toàn nhiều lớp:
/// - coordinator quyết định lần đầu (kill switch/consent/takeover/giờ làm việc);
/// - executor chống lặp/cooldown/trần theo hội thoại trước khi gọi AI;
/// - kiểm tra lại flags/tài khoản/consent/opt-out/takeover SAU khi AI trả lời,
///   vì trạng thái có thể đổi trong lúc chờ mạng;
/// - idempotency theo tin đến + nguồn + chỉ số bong bóng, job queue bền vững
///   của từng kênh chịu trách nhiệm claim/retry/unknown;
/// - tin echo của chính automation không kích hoạt manual takeover, còn tin
///   người thật gửi tay thì ghi takeover ngay.
public final class SGAutomationExecutor: @unchecked Sendable {
    public typealias RulesProvider = @Sendable () -> [SGKeywordRule]
    public typealias WorkingHoursProvider = @Sendable () -> SGWorkingHours
    public typealias AIReplyProvider = @Sendable (
        _ event: SGInboundEvent, _ customer: SGCustomer?
    ) async -> SGAIReplyOutcome
    public typealias Sender = @Sendable (SGAutomationSendRequest) async -> SGJob?
    public typealias HandoffNotifier = @Sendable (SGAutomationHandoffTask) async -> Void

    private let coordinator: SGBusinessCoordinator
    private let safetyStore: any SGSafetyStateStore
    private let config: SGAutomationExecutorConfig
    private let rulesProvider: RulesProvider
    private let workingHoursProvider: WorkingHoursProvider
    private let aiReplyProvider: AIReplyProvider
    private let sender: Sender
    private let handoffNotifier: HandoffNotifier

    private let lock = NSLock()
    private var chains: [SGConversationKey: (token: UUID, task: Task<SGAutomationExecutionResult, Never>)] = [:]

    private enum SafetyKey {
        static let state = "automation.executor.state.v1"
        static let tasks = "automation.handoff.tasks.v1"
        static let log = "automation.log.v1"
    }

    private struct Fingerprint: Codable, Equatable {
        var hash: String
        var at: Date
    }

    private struct ConversationState: Codable, Equatable {
        var lastAttemptAt: Date?
        var replyTimes: [Date] = []
        var inbound: [Fingerprint] = []
        var outbound: [Fingerprint] = []
        var automationEchoes: [Fingerprint] = []
    }

    private struct PersistedState: Codable, Equatable {
        var conversations: [String: ConversationState] = [:]
    }

    public init(
        coordinator: SGBusinessCoordinator,
        safetyStore: any SGSafetyStateStore,
        config: SGAutomationExecutorConfig = SGAutomationExecutorConfig(),
        rulesProvider: @escaping RulesProvider,
        workingHoursProvider: @escaping WorkingHoursProvider = { SGWorkingHours(enabled: false) },
        aiReplyProvider: @escaping AIReplyProvider,
        sender: @escaping Sender,
        handoffNotifier: @escaping HandoffNotifier = { _ in }
    ) {
        self.coordinator = coordinator
        self.safetyStore = safetyStore
        self.config = config
        self.rulesProvider = rulesProvider
        self.workingHoursProvider = workingHoursProvider
        self.aiReplyProvider = aiReplyProvider
        self.sender = sender
        self.handoffNotifier = handoffNotifier
    }

    // MARK: - API công khai

    /// Xử lý một tin đến. Cùng hội thoại được xếp thứ tự để AI/job không
    /// đảo thứ tự khi listener bắn nhiều tin liên tiếp.
    public func execute(
        event: SGInboundEvent,
        summary: SGConversationSummary,
        customer: SGCustomer?,
        consentRecords: [SGConsentRecord] = [],
        route: SGAutomationRoute? = nil,
        now: Date = Date()
    ) async -> SGAutomationExecutionResult {
        let conversation = event.message.conversation
        let token = UUID()
        let task: Task<SGAutomationExecutionResult, Never> = withLock {
            let previous = chains[conversation]?.task
            let created = Task { [weak self] in
                if let previous { _ = await previous.value }
                guard let self else {
                    return SGAutomationExecutionResult(
                        decision: .ignore(reason: "executor-released"), action: .ignored,
                        reason: "executor-released")
                }
                let result = await self.executeInternal(
                    event: event, summary: summary, customer: customer,
                    consentRecords: consentRecords, route: route, now: now)
                self.withLock {
                    if self.chains[conversation]?.token == token {
                        self.chains[conversation] = nil
                    }
                }
                return result
            }
            chains[conversation] = (token, created)
            return created
        }
        return await task.value
    }

    public func openHandoffTasks() -> [SGAutomationHandoffTask] {
        loadTasks().filter { $0.state == .open }
            .sorted { $0.dueAt < $1.dueAt }
    }

    public func allHandoffTasks() -> [SGAutomationHandoffTask] {
        loadTasks().sorted { $0.updatedAt > $1.updatedAt }
    }

    @discardableResult
    public func completeHandoffTask(id: UUID, now: Date = Date()) -> Bool {
        withLock {
            var tasks = loadTasksLocked()
            guard let index = tasks.firstIndex(where: { $0.id == id && $0.state == .open }) else { return false }
            tasks[index].state = .done
            tasks[index].updatedAt = now
            saveTasksLocked(tasks)
            return true
        }
    }

    public func automationLog(limit: Int = 100) -> [SGAutomationLogEntry] {
        Array(loadLog().suffix(max(0, limit)).reversed())
    }

    // MARK: - Luồng chính

    private func executeInternal(
        event: SGInboundEvent,
        summary: SGConversationSummary,
        customer: SGCustomer?,
        consentRecords: [SGConsentRecord],
        route explicitRoute: SGAutomationRoute?,
        now: Date
    ) async -> SGAutomationExecutionResult {
        syncRules()
        let route = explicitRoute ?? Self.defaultRoute(summary: summary)
        let decision = coordinator.handleInbound(
            event: event, summary: summary, customer: customer,
            consentRecords: consentRecords,
            workingHours: workingHoursProvider(),
            minuteOfDay: Self.minuteOfDay(now),
            now: now)

        if event.isFromSelf {
            return handleSelfEvent(event: event, decision: decision, now: now)
        }

        switch decision {
        case .ignore(let reason):
            appendLog(event: event, decision: decision, action: .ignored, reason: reason, now: now)
            return .init(decision: decision, action: .ignored, reason: reason)
        case .humanHandoff(let reason):
            return await createHandoff(
                event: event, summary: summary, customer: customer,
                decision: decision, reason: reason, draft: "", now: now)
        case .fixedRule, .aiReply:
            break
        }

        // AI không tự trả lời trong nhóm (dễ spam/lộ ngữ cảnh khách khác);
        // keyword rule vẫn chạy với cooldown/chống lặp/trần theo hội thoại.
        if case .aiReply = decision, route.isGroupConversation {
            return await createHandoff(
                event: event, summary: summary, customer: customer,
                decision: decision, reason: "group-ai-disabled", draft: "", now: now)
        }
        if route == .unsupported {
            return await createHandoff(
                event: event, summary: summary, customer: customer,
                decision: decision, reason: "unsupported-channel", draft: "", now: now)
        }

        if let suppression = reserveAttempt(event: event, now: now) {
            if suppression.needsHandoff {
                return await createHandoff(
                    event: event, summary: summary, customer: customer,
                    decision: decision, reason: suppression.reason, draft: "", now: now,
                    action: .suppressed)
            }
            appendLog(
                event: event, decision: decision, action: .suppressed,
                reason: suppression.reason, now: now)
            return .init(decision: decision, action: .suppressed, reason: suppression.reason)
        }

        let source: String
        let bubbles: [SGAIReplyBubble]
        switch decision {
        case .fixedRule(let ruleID):
            source = "rule-\(ruleID)"
            guard let rule = rulesProvider().first(where: { $0.id == ruleID && $0.enabled }) else {
                return await createHandoff(
                    event: event, summary: summary, customer: customer,
                    decision: decision, reason: "rule-missing", draft: "", now: now)
            }
            let rendered = Self.renderTemplate(rule.replyTemplate, customer: customer)
            guard !rendered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return await createHandoff(
                    event: event, summary: summary, customer: customer,
                    decision: decision, reason: "rule-empty-reply", draft: "", now: now)
            }
            bubbles = SGAIReplyBubbleSplitter.split(rendered)
        case .aiReply:
            source = "ai"
            switch await aiReplyProvider(event, customer) {
            case .ok(let reply):
                bubbles = SGAIReplyBubbleSplitter.split(reply)
                if bubbles.isEmpty {
                    return await createHandoff(
                        event: event, summary: summary, customer: customer,
                        decision: decision, reason: "empty-reply", draft: reply, now: now)
                }
            case .needsHuman(let reason, let draft):
                return await createHandoff(
                    event: event, summary: summary, customer: customer,
                    decision: decision, reason: reason, draft: draft, now: now)
            }
        case .ignore, .humanHandoff:
            return .init(decision: decision, action: .ignored, reason: "unreachable")
        }

        // Trạng thái có thể đổi trong lúc gọi AI: kiểm tra lại trước khi
        // xếp job, theo giờ thật lúc xếp (AI/chain chờ lâu làm `now` của
        // sự kiện cũ, suất rate-limit bị ghi lùi thời gian).
        let enqueueNow = max(now, Date())
        if let blocked = recheckBeforeEnqueue(
            event: event, customer: customer, consentRecords: consentRecords, now: enqueueNow) {
            return await createHandoff(
                event: event, summary: summary, customer: customer,
                decision: decision, reason: blocked, draft: bubbles.map(\.text).joined(separator: "\n"),
                now: now, action: .suppressed)
        }
        if isRepeatedOutbound(event: event, bubbles: bubbles, now: now) {
            return await createHandoff(
                event: event, summary: summary, customer: customer,
                decision: decision, reason: "repeated-reply",
                draft: bubbles.map(\.text).joined(separator: "\n"), now: now,
                action: .suppressed)
        }

        var jobs: [SGJob] = []
        for (index, bubble) in bubbles.enumerated() {
            let recipientID: String
            switch route {
            case .facebookPrivateReply(let commentID):
                recipientID = commentID
            case .zalo, .telegram, .facebookMessage, .unsupported:
                recipientID = event.message.conversation.remoteConversationID
            }
            let request = SGAutomationSendRequest(
                account: event.message.conversation.account,
                conversation: event.message.conversation,
                route: route,
                recipientID: recipientID,
                text: bubble.text,
                idempotencyKey: Self.idempotencyKey(
                    event: event, source: source, bubbleIndex: index),
                priority: .customerWaiting,
                metadata: [
                    "automationSource": source,
                    "inboundMessageID": event.message.remoteMessageID,
                    "bubbleIndex": String(index),
                    "bubbleCount": String(bubbles.count),
                    "customerID": customer?.id.uuidString ?? "",
                ],
                now: enqueueNow)
            if let job = await sender(request) {
                jobs.append(job)
            } else {
                break
            }
        }

        guard !jobs.isEmpty else {
            return await createHandoff(
                event: event, summary: summary, customer: customer,
                decision: decision, reason: "enqueue-failed",
                draft: bubbles.map(\.text).joined(separator: "\n"), now: now,
                action: .suppressed)
        }

        recordReplies(event: event, bubbles: Array(bubbles.prefix(jobs.count)), now: enqueueNow)
        if jobs.count < bubbles.count {
            let result = await createHandoff(
                event: event, summary: summary, customer: customer,
                decision: decision, reason: "enqueue-partial",
                draft: bubbles.dropFirst(jobs.count).map(\.text).joined(separator: "\n"),
                now: now, action: .suppressed, jobIDs: jobs.map(\.id))
            return result
        }

        appendLog(
            event: event, decision: decision, action: .enqueued,
            reason: source, jobIDs: jobs.map(\.id), now: now)
        return .init(
            decision: decision, action: .enqueued, reason: source,
            jobIDs: jobs.map(\.id))
    }

    private func handleSelfEvent(
        event: SGInboundEvent, decision: SGAutomationDecision, now: Date
    ) -> SGAutomationExecutionResult {
        let hash = Self.fingerprint(event.text)
        let isAutomationEcho: Bool = withLock {
            var state = loadStateLocked()
            let key = event.message.conversation.description
            var conversation = state.conversations[key] ?? ConversationState()
            conversation.automationEchoes = prune(conversation.automationEchoes, now: now)
            let matched = conversation.automationEchoes.contains { $0.hash == hash }
            if matched {
                conversation.automationEchoes.removeAll { $0.hash == hash }
                state.conversations[key] = conversation
                saveStateLocked(state)
            }
            return matched
        }
        if isAutomationEcho {
            appendLog(
                event: event, decision: decision, action: .ignored,
                reason: "automation-echo", now: now)
            return .init(decision: decision, action: .ignored, reason: "automation-echo")
        }
        coordinator.recordManualReply(conversation: event.message.conversation, at: now)
        appendLog(
            event: event, decision: decision, action: .ignored,
            reason: "manual-takeover-recorded", now: now)
        return .init(
            decision: decision, action: .ignored, reason: "manual-takeover-recorded")
    }

    // MARK: - Chống lặp / cooldown

    private struct Suppression {
        var reason: String
        var needsHandoff: Bool
    }

    private func reserveAttempt(event: SGInboundEvent, now: Date) -> Suppression? {
        withLock {
            var state = loadStateLocked()
            let key = event.message.conversation.description
            var conversation = state.conversations[key] ?? ConversationState()
            conversation.replyTimes = conversation.replyTimes.filter {
                now.timeIntervalSince($0) < config.repeatWindow
            }
            conversation.inbound = prune(conversation.inbound, now: now)
            conversation.outbound = prune(conversation.outbound, now: now)
            conversation.automationEchoes = prune(conversation.automationEchoes, now: now)

            let inboundHash = Self.fingerprint(event.text)
            let suppression: Suppression?
            if conversation.inbound.contains(where: {
                $0.hash == inboundHash && now.timeIntervalSince($0.at) < config.repeatWindow
            }) {
                suppression = .init(reason: "repeated-inbound", needsHandoff: true)
            } else if let last = conversation.lastAttemptAt,
                      now.timeIntervalSince(last) < config.conversationCooldown {
                // Tin trong cooldown vẫn phải có việc cho người thật,
                // nếu không câu hỏi của khách mất im lặng.
                suppression = .init(reason: "conversation-cooldown", needsHandoff: true)
            } else if conversation.replyTimes.count >= config.maxRepliesPerConversation {
                suppression = .init(reason: "conversation-reply-limit", needsHandoff: true)
            } else {
                suppression = nil
                conversation.lastAttemptAt = now
                conversation.inbound.append(.init(hash: inboundHash, at: now))
            }
            state.conversations[key] = conversation
            pruneState(&state, now: now)
            saveStateLocked(state)
            return suppression
        }
    }

    private func isRepeatedOutbound(
        event: SGInboundEvent, bubbles: [SGAIReplyBubble], now: Date
    ) -> Bool {
        let hash = Self.fingerprint(bubbles.map(\.text).joined(separator: "\n"))
        return withLock {
            let state = loadStateLocked()
            let conversation = state.conversations[event.message.conversation.description]
            return conversation?.outbound.contains {
                $0.hash == hash && now.timeIntervalSince($0.at) < config.repeatWindow
            } ?? false
        }
    }

    private func recordReplies(
        event: SGInboundEvent, bubbles: [SGAIReplyBubble], now: Date
    ) {
        withLock {
            var state = loadStateLocked()
            let key = event.message.conversation.description
            var conversation = state.conversations[key] ?? ConversationState()
            conversation.replyTimes = conversation.replyTimes.filter {
                now.timeIntervalSince($0) < config.repeatWindow
            }
            conversation.replyTimes.append(now)
            conversation.outbound = prune(conversation.outbound, now: now)
            conversation.outbound.append(.init(
                hash: Self.fingerprint(bubbles.map(\.text).joined(separator: "\n")), at: now))
            conversation.automationEchoes = prune(conversation.automationEchoes, now: now)
            for bubble in bubbles {
                conversation.automationEchoes.append(.init(
                    hash: Self.fingerprint(bubble.text), at: now))
            }
            state.conversations[key] = conversation
            pruneState(&state, now: now)
            saveStateLocked(state)
        }
    }

    private func prune(_ values: [Fingerprint], now: Date) -> [Fingerprint] {
        // Giữ vân tay đúng cửa sổ chống lặp: giữ 24 giờ làm khách hỏi lại
        // cùng câu hôm sau bị suppress, và tin người thật gõ trùng bong
        // bóng automation cũ bị coi là echo nên không ghi takeover.
        values.filter { now.timeIntervalSince($0.at) < config.repeatWindow }
    }

    /// Bỏ trạng thái hội thoại đã cũ khỏi blob persist: nếu không blob
    /// phình vô hạn theo số hội thoại từng gặp và mỗi lần ghi lại toàn bộ.
    private func pruneState(_ state: inout PersistedState, now: Date) {
        let retention = max(config.repeatWindow, config.conversationCooldown)
        state.conversations = state.conversations.filter { _, conversation in
            if let last = conversation.lastAttemptAt,
               now.timeIntervalSince(last) < retention { return true }
            let newest = (conversation.inbound + conversation.outbound
                + conversation.automationEchoes).map(\.at).max()
            if let newest, now.timeIntervalSince(newest) < retention { return true }
            return conversation.replyTimes.contains {
                now.timeIntervalSince($0) < config.repeatWindow
            }
        }
    }

    // MARK: - Kiểm tra lại trước khi gửi

    private func recheckBeforeEnqueue(
        event: SGInboundEvent,
        customer: SGCustomer?,
        consentRecords: [SGConsentRecord],
        now: Date
    ) -> String? {
        let flags = coordinator.flags
        if flags.killSwitch { return "kill-switch" }
        if !flags.automation { return "automation-off" }
        let accountKey = event.message.conversation.account
        if !flags.platformEnabled(accountKey.platform) { return "platform-off" }
        guard let account = coordinator.store.account(for: accountKey), account.canSend else {
            return "account-not-active"
        }
        if coordinator.automation.takeover.isTakenOver(
            lastManualReplyAt: coordinator.lastManualReplyAt(for: event.message.conversation),
            now: now) {
            return "manual-takeover"
        }
        let freshCustomer = customer.flatMap { coordinator.store.customer(id: $0.id) } ?? customer
        if let freshCustomer {
            if freshCustomer.optedOut { return "opted-out" }
            if !coordinator.automation.consent.canContact(
                customer: freshCustomer, purpose: .reply,
                records: consentRecords, account: accountKey) {
                return "no-consent"
            }
        }
        return nil
    }

    // MARK: - Handoff + nhật ký

    private func createHandoff(
        event: SGInboundEvent,
        summary: SGConversationSummary,
        customer: SGCustomer?,
        decision: SGAutomationDecision,
        reason: String,
        draft: String,
        now: Date,
        action: SGAutomationExecutionAction = .handoff,
        jobIDs: [UUID] = []
    ) async -> SGAutomationExecutionResult {
        let (task, shouldNotify): (SGAutomationHandoffTask, Bool) = withLock {
            var tasks = loadTasksLocked()
            if let index = tasks.firstIndex(where: {
                $0.state == .open
                    && $0.conversation == event.message.conversation
                    && $0.reason == reason
            }) {
                let age = now.timeIntervalSince(tasks[index].updatedAt)
                tasks[index].customerID = customer?.id ?? tasks[index].customerID
                tasks[index].inboundMessageID = event.message.remoteMessageID
                tasks[index].inboundPreview = String(event.text.prefix(240))
                if !draft.isEmpty { tasks[index].draft = String(draft.prefix(2_000)) }
                tasks[index].updatedAt = now
                tasks[index].dueAt = min(tasks[index].dueAt, now)
                let notify = age >= config.handoffDedupeWindow
                if notify { tasks[index].notificationCount += 1 }
                let task = tasks[index]
                saveTasksLocked(tasks)
                return (task, notify)
            }
            var task = SGAutomationHandoffTask(
                conversation: event.message.conversation,
                customerID: customer?.id,
                reason: reason,
                inboundMessageID: event.message.remoteMessageID,
                inboundPreview: event.text,
                draft: draft,
                createdAt: now,
                notificationCount: 1)
            task.updatedAt = now
            tasks.append(task)
            saveTasksLocked(tasks)
            return (task, true)
        }

        if var freshCustomer = customer.flatMap({ coordinator.store.customer(id: $0.id) }) ?? customer {
            if freshCustomer.nextFollowUpAt == nil || (freshCustomer.nextFollowUpAt ?? now) > now {
                freshCustomer.nextFollowUpAt = now
                coordinator.store.upsertCustomer(freshCustomer)
            }
        }
        // Dùng bản tóm tắt mới nhất trong store: bản truyền vào có thể đã
        // cũ (unread/tiêu đề/link khách) và ghi đè làm mất dữ liệu mới.
        var updatedSummary = coordinator.store
            .conversations(platform: summary.key.account.platform)
            .first(where: { $0.key == summary.key }) ?? summary
        updatedSummary.needsReply = true
        if updatedSummary.customerID == nil { updatedSummary.customerID = customer?.id }
        coordinator.store.upsertConversation(updatedSummary)

        appendLog(
            event: event, decision: decision, action: action, reason: reason,
            jobIDs: jobIDs, handoffTaskID: task.id, now: now)
        if shouldNotify {
            await handoffNotifier(task)
        }
        return .init(
            decision: decision, action: action, reason: reason,
            jobIDs: jobIDs, handoffTaskID: task.id)
    }

    private func appendLog(
        event: SGInboundEvent,
        decision: SGAutomationDecision,
        action: SGAutomationExecutionAction,
        reason: String,
        jobIDs: [UUID] = [],
        handoffTaskID: UUID? = nil,
        now: Date
    ) {
        withLock {
            var entries = loadLogLocked()
            entries.append(SGAutomationLogEntry(
                at: now,
                conversation: event.message.conversation,
                inboundMessageID: event.message.remoteMessageID,
                decision: Self.decisionName(decision),
                action: action.rawValue,
                reason: reason,
                jobIDs: jobIDs,
                handoffTaskID: handoffTaskID,
                preview: event.text))
            if entries.count > config.logLimit {
                entries.removeFirst(entries.count - config.logLimit)
            }
            safetyStore.setSafetyValue(entries, forKey: SafetyKey.log)
        }
    }

    // MARK: - Persist helpers (gọi trong lock trừ load công khai)

    private func loadStateLocked() -> PersistedState {
        safetyStore.safetyValue(PersistedState.self, forKey: SafetyKey.state) ?? PersistedState()
    }

    private func saveStateLocked(_ state: PersistedState) {
        safetyStore.setSafetyValue(state, forKey: SafetyKey.state)
    }

    private func loadTasks() -> [SGAutomationHandoffTask] {
        withLock { loadTasksLocked() }
    }

    private func loadTasksLocked() -> [SGAutomationHandoffTask] {
        safetyStore.safetyValue([SGAutomationHandoffTask].self, forKey: SafetyKey.tasks) ?? []
    }

    private func saveTasksLocked(_ tasks: [SGAutomationHandoffTask]) {
        var kept = tasks.sorted { $0.updatedAt > $1.updatedAt }
        // Việc đang mở không bị cắt bởi trần; chỉ cắt việc đã xong cũ nhất.
        if kept.count > config.taskLimit {
            let open = kept.filter { $0.state == .open }
            let done = kept.filter { $0.state == .done }
            kept = open + Array(done.prefix(max(0, config.taskLimit - open.count)))
        }
        safetyStore.setSafetyValue(kept, forKey: SafetyKey.tasks)
    }

    private func loadLog() -> [SGAutomationLogEntry] {
        withLock { loadLogLocked() }
    }

    private func loadLogLocked() -> [SGAutomationLogEntry] {
        safetyStore.safetyValue([SGAutomationLogEntry].self, forKey: SafetyKey.log) ?? []
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    private func syncRules() {
        var engine = coordinator.automation
        engine.rules = rulesProvider()
        coordinator.automation = engine
    }

    // MARK: - Thuần logic

    public static func defaultRoute(summary: SGConversationSummary) -> SGAutomationRoute {
        switch summary.key.account.platform {
        case .zalo:
            return .zalo(isGroup: summary.kind == .group)
        case .facebookPage:
            return .facebookMessage
        case .telegram:
            return .telegram(isGroup: summary.kind == .group)
        case .facebookPersonal:
            return .unsupported
        }
    }

    public static func renderTemplate(_ template: String, customer: SGCustomer?) -> String {
        let name = customer?.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = (name?.isEmpty == false) ? name! : "bạn"
        return template
            .replacingOccurrences(of: "{ten}", with: displayName)
            .replacingOccurrences(of: "{tên}", with: displayName)
            .replacingOccurrences(of: "{name}", with: displayName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func idempotencyKey(
        event: SGInboundEvent, source: String, bubbleIndex: Int
    ) -> String {
        let conversation = event.message.conversation
        return [
            "automation", conversation.account.platform.rawValue,
            conversation.account.localAccountID, conversation.remoteConversationID,
            event.message.remoteMessageID, source, String(bubbleIndex),
        ].joined(separator: ":")
    }

    /// Vân tay nội dung không lưu nguyên văn: FNV-1a 64-bit trên bản chuẩn hoá.
    public static func fingerprint(_ text: String) -> String {
        let normalized = SGKeywordRule.normalize(text)
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in normalized.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return String(hash, radix: 16)
    }

    private static func minuteOfDay(_ date: Date) -> Int {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 12) * 60 + (parts.minute ?? 0)
    }

    private static func decisionName(_ decision: SGAutomationDecision) -> String {
        switch decision {
        case .ignore(let reason): return "ignore:\(reason)"
        case .fixedRule(let ruleID): return "fixedRule:\(ruleID)"
        case .aiReply: return "aiReply"
        case .humanHandoff(let reason): return "humanHandoff:\(reason)"
        }
    }
}
