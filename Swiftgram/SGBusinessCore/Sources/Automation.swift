import Foundation

public struct SGInboundEvent: Sendable, Equatable {
    public let message: SGMessageKey
    public let senderID: String
    public let text: String
    public let receivedAt: Date
    public let isFromSelf: Bool
    public let isBot: Bool
    public let isSystem: Bool

    public init(
        message: SGMessageKey,
        senderID: String,
        text: String,
        receivedAt: Date,
        isFromSelf: Bool = false,
        isBot: Bool = false,
        isSystem: Bool = false
    ) {
        self.message = message
        self.senderID = senderID
        self.text = text
        self.receivedAt = receivedAt
        self.isFromSelf = isFromSelf
        self.isBot = isBot
        self.isSystem = isSystem
    }
}

public enum SGAutomationDecision: Equatable, Sendable {
    case ignore(reason: String)
    case fixedRule(ruleID: String)
    case aiReply
    case humanHandoff(reason: String)
}

public struct SGKeywordRule: Codable, Sendable, Equatable {
    public let id: String
    public var keywords: [String]
    public var replyTemplate: String
    public var enabled: Bool

    public init(id: String, keywords: [String], replyTemplate: String, enabled: Bool = true) {
        self.id = id
        self.keywords = keywords
        self.replyTemplate = replyTemplate
        self.enabled = enabled
    }

    public func matches(_ text: String) -> Bool {
        guard enabled else { return false }
        let normalized = " " + Self.normalize(text) + " "
        return keywords.contains { keyword in
            let needle = Self.normalize(keyword)
            return !needle.isEmpty && normalized.contains(" " + needle + " ")
        }
    }

    /// Chuẩn hoá bỏ dấu + ranh giới từ: "gia" khớp "giá" nhưng không
    /// khớp giữa một từ khác; cụm nhiều từ vẫn khớp theo thứ tự.
    public static func normalize(_ text: String) -> String {
        let folded = text.lowercased()
            .replacingOccurrences(of: "đ", with: "d")
            .applyingTransform(.stripDiacritics, reverse: false) ?? text.lowercased()
        return folded
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

public struct SGAutomationContext: Sendable {
    public var flags: SGFeatureFlags
    public var account: SGBusinessAccount
    public var customer: SGCustomer?
    public var consentRecords: [SGConsentRecord]
    public var lastManualReplyAt: Date?
    public var workingHours: SGWorkingHours
    public var minuteOfDay: Int
    public var now: Date
    public var maxEventAge: TimeInterval

    public init(
        flags: SGFeatureFlags,
        account: SGBusinessAccount,
        customer: SGCustomer? = nil,
        consentRecords: [SGConsentRecord] = [],
        lastManualReplyAt: Date? = nil,
        workingHours: SGWorkingHours = SGWorkingHours(enabled: false),
        minuteOfDay: Int = 12 * 60,
        now: Date,
        maxEventAge: TimeInterval = 10 * 60
    ) {
        self.flags = flags
        self.account = account
        self.customer = customer
        self.consentRecords = consentRecords
        self.lastManualReplyAt = lastManualReplyAt
        self.workingHours = workingHours
        self.minuteOfDay = minuteOfDay
        self.now = now
        self.maxEventAge = maxEventAge
    }
}

/// Thứ tự quyết định cố định: kill switch → tài khoản → tin rác/cũ → takeover →
/// giờ làm việc → consent → luật cố định → AI → chuyển người thật.
public struct SGAutomationEngine: Sendable {
    public var rules: [SGKeywordRule]
    public var takeover: SGTakeoverPolicy
    public var consent: SGConsentPolicy

    public init(rules: [SGKeywordRule] = [], takeover: SGTakeoverPolicy = SGTakeoverPolicy(), consent: SGConsentPolicy = SGConsentPolicy()) {
        self.rules = rules
        self.takeover = takeover
        self.consent = consent
    }

    public func decide(event: SGInboundEvent, context: SGAutomationContext) -> SGAutomationDecision {
        if context.flags.killSwitch { return .ignore(reason: "kill-switch") }
        if !context.flags.automation { return .ignore(reason: "automation-off") }
        if !context.flags.platformEnabled(context.account.key.platform) { return .ignore(reason: "platform-off") }
        if !context.account.canSend { return .ignore(reason: "account-not-active") }
        if event.isFromSelf || event.isBot || event.isSystem { return .ignore(reason: "self-bot-system") }
        if event.receivedAt.timeIntervalSince(context.now) > 5 * 60 { return .ignore(reason: "future-event") }
        if context.now.timeIntervalSince(event.receivedAt) > context.maxEventAge { return .ignore(reason: "stale-event") }
        if takeover.isTakenOver(lastManualReplyAt: context.lastManualReplyAt, now: context.now) {
            return .ignore(reason: "manual-takeover")
        }
        if !context.workingHours.contains(minuteOfDay: context.minuteOfDay) {
            return .humanHandoff(reason: "outside-working-hours")
        }
        if let customer = context.customer,
           !consent.canContact(customer: customer, purpose: .reply, records: context.consentRecords, account: context.account.key) {
            return .ignore(reason: "no-consent")
        }
        if let rule = rules.first(where: { $0.matches(event.text) }) {
            return .fixedRule(ruleID: rule.id)
        }
        if context.flags.aiAutoReply {
            return .aiReply
        }
        return .humanHandoff(reason: "no-rule-no-ai")
    }
}
