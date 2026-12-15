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
        var seen = Set<UUID>()
        for customer in customers {
            if !seen.insert(customer.id).inserted { continue }
            if customer.optedOut { result.skippedOptedOut += 1; continue }
            if !policy.canContact(customer: customer, purpose: .campaign, records: consentRecords) {
                result.skippedNoConsent += 1
                continue
            }
            if alreadySentToday + result.jobs.count >= campaign.dailyCap {
                result.skippedOverCap += 1
                continue
            }
            let offset = TimeInterval(result.jobs.count * campaign.spacingSeconds)
            var job = SGJob(
                idempotencyKey: "campaign:\(campaign.id.uuidString):\(customer.id.uuidString)",
                account: campaign.account,
                priority: .campaign,
                createdAt: now,
                notBefore: now.addingTimeInterval(offset)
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
public final class SGBusinessCoordinator {
    public var flags: SGFeatureFlags
    public let store: SGInMemoryBusinessStore
    public var automation: SGAutomationEngine
    public var queue = SGJobQueue()
    public var rateLimiter = SGRateLimiter()
    public var dedupe = SGDedupeRegistry()
    public private(set) var auditTrail: [String] = []

    public init(flags: SGFeatureFlags = SGFeatureFlags(), store: SGInMemoryBusinessStore = SGInMemoryBusinessStore(), automation: SGAutomationEngine = SGAutomationEngine()) {
        self.flags = flags
        self.store = store
        self.automation = automation
    }

    public func handleInbound(
        event: SGInboundEvent,
        summary: SGConversationSummary,
        customer: SGCustomer?,
        consentRecords: [SGConsentRecord] = [],
        lastManualReplyAt: Date? = nil,
        now: Date
    ) -> SGAutomationDecision {
        let dedupeKey = "\(event.message.conversation)/\(event.message.remoteMessageID)"
        if !dedupe.register(dedupeKey) {
            return .ignore(reason: "duplicate")
        }
        store.upsertConversation(summary)
        guard let account = store.account(for: event.message.conversation.account) else {
            return .ignore(reason: "unknown-account")
        }
        let context = SGAutomationContext(
            flags: flags,
            account: account,
            customer: customer,
            consentRecords: consentRecords,
            lastManualReplyAt: lastManualReplyAt,
            now: now
        )
        let decision = automation.decide(event: event, context: context)
        auditTrail.append("\(dedupeKey) -> \(decision)")
        if auditTrail.count > 500 { auditTrail.removeFirst(auditTrail.count - 500) }
        return decision
    }

    public func enqueueReply(account: SGAccountKey, conversation: SGConversationKey, idempotencyKey: String, priority: SGJobPriority, now: Date) -> Bool {
        if flags.killSwitch { return false }
        guard let record = store.account(for: account), record.canSend else { return false }
        if !rateLimiter.canSend(account: account, now: now) { return false }
        var job = SGJob(idempotencyKey: idempotencyKey, account: account, conversation: conversation, priority: priority, createdAt: now)
        job.state = .queued
        guard queue.enqueue(job) else { return false }
        rateLimiter.record(account: account, now: now)
        return true
    }
}
