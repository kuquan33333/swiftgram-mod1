import Foundation

// MARK: - CRM: đơn hàng, VietQR, chấm điểm, lịch chăm sóc

public enum SGOrderState: String, Codable, Sendable {
    case draft, awaitingPayment, paid, shipped, delivered, cancelled
}

public struct SGOrderItem: Codable, Sendable, Equatable {
    public var productID: String
    public var name: String
    public var unitPriceVND: Int
    public var quantity: Int
    public init(productID: String, name: String, unitPriceVND: Int, quantity: Int) {
        self.productID = productID
        self.name = name
        self.unitPriceVND = max(0, unitPriceVND)
        self.quantity = max(0, quantity)
    }
    public var totalVND: Int { unitPriceVND * quantity }
}

public struct SGOrder: Codable, Sendable, Equatable {
    public let id: UUID
    public let customerID: UUID
    public var items: [SGOrderItem]
    public var shippingVND: Int
    public var discountVND: Int
    public var state: SGOrderState
    public var createdAt: Date

    public init(id: UUID = UUID(), customerID: UUID, items: [SGOrderItem], shippingVND: Int = 0, discountVND: Int = 0, state: SGOrderState = .draft, createdAt: Date) {
        self.id = id
        self.customerID = customerID
        self.items = items
        self.shippingVND = max(0, shippingVND)
        self.discountVND = max(0, discountVND)
        self.state = state
        self.createdAt = createdAt
    }

    public var totalVND: Int {
        max(0, items.reduce(0) { $0 + $1.totalVND } + shippingVND - discountVND)
    }
}

/// Tạo chuỗi VietQR (EMVCo) tại máy, không gọi mạng. CRC16-CCITT theo chuẩn.
public enum SGVietQR {
    public static func payload(bankBIN: String, accountNumber: String, amountVND: Int?, note: String?) -> String {
        func field(_ id: String, _ value: String) -> String {
            id + String(format: "%02d", value.count) + value
        }
        let merchant = field("00", "A000000727")
            + field("01", field("00", bankBIN) + field("01", accountNumber))
            + field("02", "QRIBFTTA")
        var body = field("00", "01")
            + field("01", amountVND == nil ? "11" : "12")
            + field("38", merchant)
            + field("53", "704")
        if let amountVND, amountVND > 0 {
            body += field("54", String(amountVND))
        }
        body += field("58", "VN")
        if let note, !note.isEmpty {
            body += field("62", field("08", String(note.prefix(25))))
        }
        body += "6304"
        return body + String(format: "%04X", crc16(body))
    }

    public static func crc16(_ string: String) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in string.utf8 {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 {
                crc = (crc & 0x8000) != 0 ? (crc << 1) ^ 0x1021 : crc << 1
            }
        }
        return crc
    }
}

public enum SGCustomerScoring {
    public static func score(purchaseCount: Int, totalSpentVND: Int, daysSinceLastContact: Int, hasOpenOrder: Bool) -> Int {
        var value = 10
        value += min(40, purchaseCount * 10)
        value += min(25, totalSpentVND / 200_000)
        if hasOpenOrder { value += 15 }
        value -= min(30, max(0, daysSinceLastContact - 7))
        return min(100, max(0, value))
    }
}

// MARK: - Chiến dịch có kiểm soát

public struct SGCampaign: Codable, Sendable, Equatable {
    public let id: UUID
    public var name: String
    public var template: String
    public var account: SGAccountKey
    public var dailyCap: Int
    public var spacingSeconds: Int
    public var paused: Bool

    public init(id: UUID = UUID(), name: String, template: String, account: SGAccountKey, dailyCap: Int = 50, spacingSeconds: Int = 30, paused: Bool = false) {
        self.id = id
        self.name = name
        self.template = template
        self.account = account
        self.dailyCap = min(200, max(0, dailyCap))
        self.spacingSeconds = max(15, spacingSeconds)
        self.paused = paused
    }

    public func render(customerName: String) -> String {
        template.replacingOccurrences(of: "{ten}", with: customerName)
    }
}

public struct SGCampaignPlan: Sendable, Equatable {
    public var jobs: [SGJob]
    public var skippedNoConsent: Int
    public var skippedOptedOut: Int
    public var skippedOverCap: Int
    public var skippedNoIdentity: Int = 0
    public var skippedDuplicate: Int = 0
}

/// Lập kế hoạch chiến dịch: chỉ khách có đồng ý, không opt-out, không vượt trần ngày,
/// giãn cách đều, mỗi khách một idempotency key để không gửi trùng.
public enum SGCampaignPlanner {
    public static func plan(
        campaign: SGCampaign,
        customers: [SGCustomer],
        consentRecords: [SGConsentRecord],
        alreadySentToday: Int,
        now: Date
    ) -> SGCampaignPlan {
        if campaign.paused {
            return SGCampaignPlan(jobs: [], skippedNoConsent: 0, skippedOptedOut: 0, skippedOverCap: customers.count)
        }
        let policy = SGConsentPolicy()
        var result = SGCampaignPlan(jobs: [], skippedNoConsent: 0, skippedOptedOut: 0, skippedOverCap: 0)
        var seenRecipients = Set<String>()
        for customer in customers {
            if customer.optedOut { result.skippedOptedOut += 1; continue }
            if !policy.canContact(customer: customer, purpose: .campaign, records: consentRecords, account: campaign.account) {
                result.skippedNoConsent += 1
                continue
            }
            // Chỉ gửi tới identity khớp đúng nền tảng + nick gửi. Thiếu
            // identity thì bỏ qua, tuyệt đối không dùng customer UUID làm
            // địa chỉ người nhận (gửi nhầm/không tới nơi).
            guard let recipient = customer.identities.first(where: {
                $0.platform == campaign.account.platform
                    && $0.account == campaign.account
                    && !$0.remoteUserID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            })?.remoteUserID else {
                result.skippedNoIdentity += 1
                continue
            }
            // Dedupe theo nick gửi + người nhận thật: hai hồ sơ CRM cùng
            // một người trên cùng nick chỉ nhận một tin.
            let recipientKey = "\(campaign.account)\u{1F}\(recipient)"
            if !seenRecipients.insert(recipientKey).inserted {
                result.skippedDuplicate += 1
                continue
            }
            if alreadySentToday + result.jobs.count >= campaign.dailyCap {
                result.skippedOverCap += 1
                continue
            }
            let offset = TimeInterval(result.jobs.count * campaign.spacingSeconds)
            var job = SGJob(
                idempotencyKey: "campaign:\(campaign.id.uuidString):\(campaign.account):\(recipient)",
                account: campaign.account,
                priority: .campaign,
                createdAt: now,
                notBefore: now.addingTimeInterval(offset),
                payload: SGJobPayload(
                    channel: campaign.account.platform == .zalo ? .zaloText
                        : campaign.account.platform == .facebookPage ? .facebookMessage
                        : campaign.account.platform == .telegram ? .telegramMessage : .generic,
                    recipientID: recipient,
                    text: campaign.render(customerName: customer.displayName),
                    metadata: ["campaignID": campaign.id.uuidString,
                               "customerID": customer.id.uuidString])
            )
            job.state = .queued
            result.jobs.append(job)
        }
        return result
    }
}

// MARK: - Điều phối trung tâm

/// Điểm nối duy nhất giữa hộp thư, CRM, automation và hàng đợi.
/// Tầng app gọi coordinator, không gọi thẳng từng module rời rạc.
public final class SGBusinessCoordinator: @unchecked Sendable {
    /// Khoá đệ quy tối thiểu: UI, listener nền và worker gửi có thể gọi
    /// coordinator đồng thời mà không data race trên flags/queue/limiter/
    /// dedupe/takeover/audit. Đệ quy vì handleInbound gọi recordManualReply.
    private let lock = NSRecursiveLock()
    private var _flags: SGFeatureFlags
    public var flags: SGFeatureFlags {
        get { lock.lock(); defer { lock.unlock() }; return _flags }
        set { lock.lock(); defer { lock.unlock() }; _flags = newValue }
    }
    public let store: any SGBusinessStore
    private var _automation: SGAutomationEngine
    public var automation: SGAutomationEngine {
        get { lock.lock(); defer { lock.unlock() }; return _automation }
        set { lock.lock(); defer { lock.unlock() }; _automation = newValue }
    }
    public var queue = SGJobQueue()
    public var rateLimiter = SGRateLimiter()
    public var dedupe = SGDedupeRegistry()
    private var _auditTrail: [String] = []
    public var auditTrail: [String] {
        lock.lock(); defer { lock.unlock() }; return _auditTrail
    }
    /// Nơi persist rate-limit/dedupe/takeover. Mặc định tự lấy từ `store`
    /// nếu store hỗ trợ (bản SQLite), nên tầng app không cần nối thêm.
    public let safetyStore: (any SGSafetyStateStore)?
    /// Hàng đợi job bền vững. Mặc định tự lấy từ `store` nếu là SQLite;
    /// không có thì bản bộ nhớ (test/xem trước).
    public let jobStore: any SGJobStore
    private var takeoverByConversation: [SGConversationKey: Date] = [:]

    private enum SafetyKey {
        static let rateLimiter = "coordinator.rateLimiter.v1"
        static let dedupe = "coordinator.dedupe.v1"
        static let takeover = "coordinator.takeover.v1"
    }

    public init(
        flags: SGFeatureFlags = SGFeatureFlags(),
        store: any SGBusinessStore = SGInMemoryBusinessStore(),
        automation: SGAutomationEngine = SGAutomationEngine(),
        safetyStore: (any SGSafetyStateStore)? = nil,
        jobStore: (any SGJobStore)? = nil
    ) {
        self._flags = flags
        self.store = store
        self._automation = automation
        self.safetyStore = safetyStore ?? (store as? any SGSafetyStateStore)
        self.jobStore = jobStore ?? (store as? any SGJobStore) ?? SGInMemoryJobStore()
        // Recovery lúc khởi động: job running của phiên trước (app bị giết
        // giữa chừng) sang unknown, không tự gửi lại.
        self.jobStore.recoverExpiredJobLeases(now: Date())
        restoreSafetyState()
    }

    /// Nạp trạng thái an toàn đã lưu; restart app không reset trần gửi,
    /// không quên tin đã xử lý, không quên người thật đang takeover.
    private func restoreSafetyState(now: Date = Date()) {
        guard let safetyStore else { return }
        if let snapshot = safetyStore.safetyValue(SGRateLimiterSnapshot.self, forKey: SafetyKey.rateLimiter) {
            rateLimiter.restore(snapshot, now: now)
        }
        if let snapshot = safetyStore.safetyValue(SGDedupeSnapshot.self, forKey: SafetyKey.dedupe) {
            dedupe.restore(snapshot)
        }
        if let snapshot = safetyStore.safetyValue(SGTakeoverSnapshot.self, forKey: SafetyKey.takeover) {
            // Chỉ giữ mốc còn ý nghĩa: quá 24 giờ thì cooldown nào cũng hết.
            takeoverByConversation = Dictionary(
                snapshot.entries
                    .filter { now.timeIntervalSince($0.lastManualReplyAt) < 24 * 60 * 60 }
                    .map { ($0.conversation, $0.lastManualReplyAt) },
                uniquingKeysWith: max
            )
        }
        // Mốc takeover theo từng hội thoại (khoá riêng, có TTL) thắng ảnh
        // chụp snapshot khi mới hơn: instance khác ghi vào cũng thấy.
        for entry in safetyStore.safetyTakeoverEntries(now: now) {
            if let existing = takeoverByConversation[entry.conversation],
               existing >= entry.lastManualReplyAt { continue }
            takeoverByConversation[entry.conversation] = entry.lastManualReplyAt
        }
    }

    /// Ghi toàn bộ trạng thái an toàn xuống nơi lưu bền vững.
    /// Coordinator tự gọi sau mỗi thay đổi; tầng app chỉ cần gọi thêm nếu
    /// tự sửa trực tiếp `rateLimiter`/`dedupe` từ bên ngoài.
    public func persistSafetyState(now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        guard let safetyStore else { return }
        safetyStore.setSafetyValue(rateLimiter.snapshot(now: now), forKey: SafetyKey.rateLimiter)
        safetyStore.setSafetyValue(dedupe.snapshot(), forKey: SafetyKey.dedupe)
        safetyStore.setSafetyValue(
            SGTakeoverSnapshot(entries: takeoverByConversation.map {
                .init(conversation: $0.key, lastManualReplyAt: $0.value)
            }),
            forKey: SafetyKey.takeover
        )
    }

    /// Người thật vừa trả lời tay trong hội thoại: AI dừng đủ cooldown,
    /// kể cả khi app bị giết và mở lại giữa chừng.
    public func recordManualReply(conversation: SGConversationKey, at date: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        // Ghi khoá riêng theo hội thoại (đơn điệu, TTL 24 giờ) trước:
        // instance khác cùng DB đọc thấy ngay, không chờ snapshot.
        safetyStore?.recordSafetyTakeover(conversation: conversation, at: date)
        if let existing = takeoverByConversation[conversation], existing >= date { return }
        takeoverByConversation[conversation] = date
        persistSafetyState(now: date)
    }

    public func lastManualReplyAt(for conversation: SGConversationKey) -> Date? {
        lock.lock(); defer { lock.unlock() }
        let stored = safetyStore?.safetyTakeoverDate(conversation: conversation)
        switch (takeoverByConversation[conversation], stored) {
        case let (local?, stored?): return max(local, stored)
        case let (local?, nil): return local
        case let (nil, stored?): return stored
        case (nil, nil): return nil
        }
    }

    public func handleInbound(
        event: SGInboundEvent,
        summary: SGConversationSummary,
        customer: SGCustomer?,
        consentRecords: [SGConsentRecord] = [],
        lastManualReplyAt: Date? = nil,
        workingHours: SGWorkingHours = SGWorkingHours(enabled: false),
        minuteOfDay: Int? = nil,
        now: Date
    ) -> SGAutomationDecision {
        lock.lock(); defer { lock.unlock() }
        let dedupeKey = "\(event.message.conversation)/\(event.message.remoteMessageID)"
        if let safetyStore {
            // Claim nguyên tử theo khoá riêng có TTL: hai coordinator cùng
            // DB nhận cùng sự kiện cũng chỉ một bên xử lý.
            guard safetyStore.registerSafetyDedupeKey(
                "coordinator." + dedupeKey, now: now
            ) else {
                return .ignore(reason: "duplicate")
            }
            _ = dedupe.register(dedupeKey)
        } else if !dedupe.register(dedupeKey) {
            return .ignore(reason: "duplicate")
        }
        // Ghi dedupe ngay: app chết sau đây thì tin này vẫn bị coi là đã xử lý.
        persistSafetyState(now: now)
        store.upsertConversation(summary)
        guard let account = store.account(for: event.message.conversation.account) else {
            return .ignore(reason: "unknown-account")
        }
        // Mốc takeover truyền vào được ghi nhớ bền vững; không truyền thì
        // dùng mốc đã lưu từ trước (kể cả trước khi restart).
        if let lastManualReplyAt {
            recordManualReply(conversation: event.message.conversation, at: lastManualReplyAt)
        }
        let context = SGAutomationContext(
            flags: _flags,
            account: account,
            customer: customer,
            consentRecords: consentRecords,
            lastManualReplyAt: lastManualReplyAt
                ?? self.lastManualReplyAt(for: event.message.conversation),
            workingHours: workingHours,
            minuteOfDay: minuteOfDay ?? Calendar.current.component(.hour, from: now) * 60
                + Calendar.current.component(.minute, from: now),
            now: now
        )
        let decision = _automation.decide(event: event, context: context)
        _auditTrail.append("\(dedupeKey) -> \(decision)")
        if _auditTrail.count > 500 { _auditTrail.removeFirst(_auditTrail.count - 500) }
        return decision
    }

    @discardableResult
    public func enqueueReply(
        account: SGAccountKey, conversation: SGConversationKey,
        idempotencyKey: String, priority: SGJobPriority, now: Date,
        text: String? = nil, channel: SGJobChannel = .generic
    ) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if _flags.killSwitch { return false }
        // Idempotency vĩnh viễn kiểm tra trước trần gửi: xếp lại khoá cũ
        // không tốn trần và không tạo job trùng kể cả sau restart.
        if jobStore.job(idempotencyKey: idempotencyKey) != nil { return false }
        guard let record = store.account(for: account), record.canSend else { return false }
        if let safetyStore {
            // Chiếm suất nguyên tử trong DB: trần phút/ngày đúng cả khi
            // nhiều coordinator/instance cùng xếp hàng cho một nick.
            guard safetyStore.acquireRateLimitSlot(
                scope: "coordinator", account: account,
                perMinute: rateLimiter.perMinute, perDay: rateLimiter.perDay,
                now: now
            ) else { return false }
        } else if !rateLimiter.canSend(account: account, now: now) {
            return false
        }
        var job = SGJob(
            idempotencyKey: idempotencyKey, account: account,
            conversation: conversation, priority: priority, createdAt: now,
            payload: SGJobPayload(
                channel: channel,
                recipientID: conversation.remoteConversationID,
                text: text))
        job.state = .queued
        guard jobStore.enqueueJob(job) else { return false }
        _ = queue.enqueue(job)
        rateLimiter.record(account: account, now: now)
        persistSafetyState(now: now)
        return true
    }

    /// Xếp job campaign vào hàng đợi bền vững, kiểm tra LẠI mọi điều kiện
    /// tại thời điểm xếp (kế hoạch có thể đã cũ): kill switch, cờ campaign/
    /// nền tảng, tài khoản còn gửi được, proxy fail-closed qua `proxyGate`,
    /// khách còn tồn tại + chưa opt-out + còn consent, identity còn khớp,
    /// và chiếm suất rate-limit nguyên tử. Job không đạt bị bỏ qua.
    /// Trả về số job mới thật sự được xếp.
    @discardableResult
    public func enqueueCampaignPlan(
        _ plan: SGCampaignPlan,
        consentRecords: [SGConsentRecord] = [],
        proxyGate: (SGAccountKey) -> Bool = { _ in true },
        now: Date = Date()
    ) -> Int {
        lock.lock(); defer { lock.unlock() }
        guard !_flags.killSwitch, _flags.campaigns else { return 0 }
        let policy = SGConsentPolicy()
        var enqueued = 0
        for job in plan.jobs {
            guard _flags.platformEnabled(job.account.platform),
                  let record = store.account(for: job.account), record.canSend,
                  proxyGate(job.account),
                  let payload = job.payload,
                  let customerIDText = payload.metadata["customerID"],
                  let customerID = UUID(uuidString: customerIDText),
                  let customer = store.allCustomers().first(where: { $0.id == customerID }),
                  !customer.optedOut,
                  policy.canContact(customer: customer, purpose: .campaign, records: consentRecords, account: job.account),
                  customer.identities.contains(where: {
                      $0.platform == job.account.platform
                          && $0.account == job.account
                          && $0.remoteUserID == payload.recipientID
                  }),
                  jobStore.job(idempotencyKey: job.idempotencyKey) == nil
            else { continue }
            if let safetyStore {
                guard safetyStore.acquireRateLimitSlot(
                    scope: "coordinator", account: job.account,
                    perMinute: rateLimiter.perMinute, perDay: rateLimiter.perDay,
                    now: now
                ) else { continue }
            } else if !rateLimiter.canSend(account: job.account, now: now) {
                continue
            }
            guard jobStore.enqueueJob(job) else { continue }
            _ = queue.enqueue(job)
            rateLimiter.record(account: job.account, now: now)
            enqueued += 1
        }
        if enqueued > 0 { persistSafetyState(now: now) }
        return enqueued
    }
}
