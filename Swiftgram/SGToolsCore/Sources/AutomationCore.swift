import Foundation

/// Bot & Automation core (Phase 8). Foreground-first; NSE best-effort is
/// documented but not wired into the notification extension (see decisions).
/// Cloud is optional and off by default. Nothing here promises 24/7 local.
public enum AutomationMode: String, Codable, CaseIterable {
    case foreground, notificationExtension, telegramBusinessNative, cloudWebhook
    public var isReliable24x7: Bool { self == .telegramBusinessNative || self == .cloudWebhook }
}
public enum RuleTrigger: String, Codable, CaseIterable {
    case keyword, welcome, away, followUp, autoTag
}
public enum ReplyMode: String, Codable {
    case scripted, aiDraft, aiAutoSend, hybrid
}
public struct AutomationRule: Codable, Equatable, Identifiable {
    public var id = UUID()
    public let accountID: Int64
    public var name: String
    public var trigger: RuleTrigger
    public var keywords: [String] = []
    public var replyText: String = ""
    public var replyMode: ReplyMode = .scripted
    public var tag: String?
    public var peerScope: [Int64] = []   // explicit peer allowlist
    public var allowAllPrivateChats: Bool = false  // must be opted in explicitly
    public var priority: Int = 0
    public var quietStartHour: Int?
    public var quietEndHour: Int?
    public var enabled: Bool = false
    public init(accountID: Int64, name: String, trigger: RuleTrigger) {
        self.accountID = accountID; self.name = name; self.trigger = trigger
    }
    private enum CodingKeys: String, CodingKey {
        case id, accountID, name, trigger, keywords, replyText, replyMode, tag
        case peerScope, allowAllPrivateChats, priority, quietStartHour, quietEndHour, enabled
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        accountID = try c.decode(Int64.self, forKey: .accountID)
        name = try c.decode(String.self, forKey: .name)
        trigger = try c.decode(RuleTrigger.self, forKey: .trigger)
        keywords = try c.decodeIfPresent([String].self, forKey: .keywords) ?? []
        replyText = try c.decodeIfPresent(String.self, forKey: .replyText) ?? ""
        replyMode = try c.decodeIfPresent(ReplyMode.self, forKey: .replyMode) ?? .scripted
        tag = try c.decodeIfPresent(String.self, forKey: .tag)
        peerScope = try c.decodeIfPresent([Int64].self, forKey: .peerScope) ?? []
        allowAllPrivateChats = try c.decodeIfPresent(Bool.self, forKey: .allowAllPrivateChats) ?? false
        priority = try c.decodeIfPresent(Int.self, forKey: .priority) ?? 0
        quietStartHour = try c.decodeIfPresent(Int.self, forKey: .quietStartHour)
        quietEndHour = try c.decodeIfPresent(Int.self, forKey: .quietEndHour)
        let wasEnabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        // Legacy unscoped rules must be explicitly recreated with an approved peer.
        enabled = wasEnabled && !peerScope.isEmpty
        allowAllPrivateChats = false
    }
    public func validated() throws -> AutomationRule {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty, name.utf8.count <= 128,
              keywords.count <= 50, keywords.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 }),
              trigger != .keyword || !keywords.isEmpty,
              replyText.utf8.count <= 8192,
              trigger == .autoTag || replyMode == .aiDraft || replyMode == .aiAutoSend || !replyText.isEmpty,
              trigger != .autoTag || !(tag?.isEmpty ?? true),
              peerScope.count <= 1000,
              quietStartHour.map({ (0...23).contains($0) }) ?? true,
              quietEndHour.map({ (0...23).contains($0) }) ?? true else { throw CRMError.invalid }
        return self
    }
}
public struct IncomingEvent: Equatable {
    public var accountID: Int64
    public var peerID: Int64
    public var messageID: Int64
    public var text: String
    public var isOutgoing: Bool
    public var isBot: Bool
    public var isService: Bool
    public var isGroup: Bool
    public var date: Date
    public init(accountID: Int64, peerID: Int64, messageID: Int64, text: String,
                isOutgoing: Bool = false, isBot: Bool = false, isService: Bool = false,
                isGroup: Bool = false, date: Date = Date()) {
        self.accountID = accountID; self.peerID = peerID; self.messageID = messageID; self.text = text
        self.isOutgoing = isOutgoing; self.isBot = isBot; self.isService = isService; self.isGroup = isGroup; self.date = date
    }
}
public enum SkipReason: String, Codable {
    case disabled, emergencyStop, wrongAccount, outgoing, bot, service, groupScope,
         peerScope, quietHours, keywordMiss, duplicate, manualTakeover, aiAutoSendNotAuthorized
}
public enum RuleDecision: Equatable {
    case reply(String)
    case aiDraftNeeded
    case tag(String)
    case skip(SkipReason)
}
public struct AutomationEngine {
    public var emergencyStop: Bool = false
    public var manualTakeoverPeers: Set<Int64> = []
    public var aiAutoSendAuthorized: Bool = false
    private var seenMessageKeys: Set<String> = []
    public init() {}
    public mutating func evaluate(rule: AutomationRule, event: IncomingEvent,
                                  calendar: Calendar = .current) -> RuleDecision {
        if emergencyStop { return .skip(.emergencyStop) }
        guard rule.enabled else { return .skip(.disabled) }
        guard rule.accountID == event.accountID else { return .skip(.wrongAccount) }
        if event.isOutgoing { return .skip(.outgoing) }
        if event.isBot { return .skip(.bot) }
        if event.isService { return .skip(.service) }
        if event.isGroup && rule.peerScope.isEmpty { return .skip(.groupScope) }
        if manualTakeoverPeers.contains(event.peerID) { return .skip(.manualTakeover) }
        if rule.peerScope.isEmpty && !rule.allowAllPrivateChats { return .skip(.peerScope) }
        if !rule.peerScope.isEmpty && !rule.peerScope.contains(event.peerID) { return .skip(.peerScope) }
        if let start = rule.quietStartHour, let end = rule.quietEndHour {
            let hour = calendar.component(.hour, from: event.date)
            let quiet = start <= end ? (hour >= start && hour < end) : (hour >= start || hour < end)
            if quiet { return .skip(.quietHours) }
        }
        let key = "\(event.accountID):\(event.peerID):\(event.messageID):\(rule.id.uuidString)"
        if seenMessageKeys.contains(key) { return .skip(.duplicate) }
        switch rule.trigger {
        case .keyword:
            let folded = event.text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            let hit = rule.keywords.contains {
                folded.contains($0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil))
            }
            guard hit else { return .skip(.keywordMiss) }
        case .welcome, .away, .followUp, .autoTag:
            break
        }
        seenMessageKeys.insert(key)
        if seenMessageKeys.count > 10000 { seenMessageKeys.removeAll() }
        if rule.trigger == .autoTag, let tag = rule.tag { return .tag(tag) }
        switch rule.replyMode {
        case .scripted, .hybrid:
            return .reply(rule.replyText)
        case .aiDraft:
            return .aiDraftNeeded
        case .aiAutoSend:
            return aiAutoSendAuthorized ? .aiDraftNeeded : .skip(.aiAutoSendNotAuthorized)
        }
    }
}
public struct AutomationLogEntry: Codable, Equatable {
    public var date = Date()
    public var ruleID: UUID
    public var peerID: Int64
    public var outcome: String
    public init(ruleID: UUID, peerID: Int64, outcome: String) {
        self.ruleID = ruleID; self.peerID = peerID; self.outcome = outcome
    }
}
public final class AutomationStore {
    private struct Snapshot: Codable {
        var version = 1; var accountID: Int64
        var rules: [AutomationRule] = []; var log: [AutomationLogEntry] = []
        var mode: AutomationMode = .foreground
        var cloudEnabled: Bool = false
        var deliveryClaims: AutomationDeliveryClaims? = nil
    }
    private static let lock = NSLock()
    public static let maximumBytes = 4 * 1024 * 1024
    private let file: URL
    public let accountID: Int64
    public init(directory: URL, accountID: Int64) {
        self.accountID = accountID
        self.file = directory.appendingPathComponent("automation-\(accountID).json")
    }
    private func locked<T>(_ body: () throws -> T) rethrows -> T { Self.lock.lock(); defer { Self.lock.unlock() }; return try body() }
    private func load() throws -> Snapshot {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: file) }
        catch let e as NSError where e.domain == NSCocoaErrorDomain && (e.code == NSFileReadNoSuchFileError || e.code == NSFileNoSuchFileError) {
            return Snapshot(accountID: accountID)
        }
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.maximumBytes + 1) ?? Data()
        guard data.count <= Self.maximumBytes else { throw CRMError.tooLarge }
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
        guard snapshot.version == 1 else { throw CRMError.unsupportedVersion }
        guard snapshot.accountID == accountID,
              snapshot.rules.allSatisfy({ $0.accountID == accountID }) else { throw CRMError.wrongAccount }
        return snapshot
    }
    private func save(_ snapshot: Snapshot) throws {
        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= Self.maximumBytes else { throw CRMError.tooLarge }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }
    /// Read rule state and a bounded recent activity window from one snapshot.
    /// Activity is a local record, not evidence of remote message delivery.
    public func reviewSnapshot() throws -> (rules: [AutomationRule], recent: [AutomationLogEntry], total: Int) {
        try locked {
            let snapshot = try load()
            return (snapshot.rules, Array(snapshot.log.suffix(20).reversed()), snapshot.log.count)
        }
    }

    public func rules() throws -> [AutomationRule] { try locked { try load().rules } }
    /// Reserve one native event for at most one action. The claim is written
    /// before returning true; failure or uncertain delivery is never retried.
    public func claimDelivery(peerID: Int64, namespace: Int64, messageID: Int64,
                              eventDate: Date, now: Date = Date()) throws -> Bool {
        try locked {
            var snapshot = try load()
            guard snapshot.mode == .foreground, !snapshot.cloudEnabled else { return false }
            var claims = snapshot.deliveryClaims ?? AutomationDeliveryClaims()
            guard claims.claim(peerID: peerID, namespace: namespace, messageID: messageID,
                               eventDate: eventDate, now: now) else { return false }
            snapshot.deliveryClaims = claims
            try save(snapshot)
            return true
        }
    }
    /// Admit only the exact enabled rule still stored for this account and peer.
    /// Atomically persist the claim and its audit entry. A stale or disabled rule
    /// never consumes the event, and a failed write cannot authorize an action.
    public func claimReviewedDelivery(_ reviewed: AutomationRule, peerID: Int64, namespace: Int64,
                                      messageID: Int64, eventDate: Date, now: Date = Date()) throws -> Bool {
        guard reviewed.accountID == accountID, reviewed.enabled,
              reviewed.trigger == .keyword, reviewed.replyMode == .scripted,
              !reviewed.allowAllPrivateChats, reviewed.peerScope.contains(peerID) else { return false }
        return try locked {
            var snapshot = try load()
            guard snapshot.mode == .foreground, !snapshot.cloudEnabled,
                  snapshot.rules.contains(reviewed) else { return false }
            var claims = snapshot.deliveryClaims ?? AutomationDeliveryClaims()
            guard claims.claim(peerID: peerID, namespace: namespace, messageID: messageID,
                               eventDate: eventDate, now: now) else { return false }
            snapshot.deliveryClaims = claims
            var entry = AutomationLogEntry(ruleID: reviewed.id, peerID: peerID, outcome: "claimed")
            entry.date = now
            snapshot.log.append(entry)
            if snapshot.log.count > 1000 { snapshot.log.removeFirst(snapshot.log.count - 1000) }
            try save(snapshot)
            return true
        }
    }

    /// Disable or remove only the exact version reviewed by the operator.
    /// Never enable a rule or expand its scope through this management API.
    public func stopReviewedRule(_ reviewed: AutomationRule, delete: Bool) throws {
        guard reviewed.accountID == accountID else { throw CRMError.wrongAccount }
        try locked {
            var snapshot = try load()
            guard let index = snapshot.rules.firstIndex(where: { $0.id == reviewed.id }) else { throw CRMError.missing }
            guard snapshot.rules[index] == reviewed else { throw CRMError.stale }
            if delete {
                snapshot.rules.remove(at: index)
            } else {
                guard snapshot.rules[index].enabled else { return }
                snapshot.rules[index].enabled = false
            }
            try save(snapshot)
        }
    }

    /// Update an existing reviewed scripted keyword without expanding its
    /// recipients, changing activation state or replacing delivery claims.
    public func editReviewedKeywordRule(_ reviewed: AutomationRule, keyword: String, reply: String) throws {
        guard reviewed.accountID == accountID else { throw CRMError.wrongAccount }
        guard reviewed.trigger == .keyword, reviewed.replyMode == .scripted,
              reviewed.peerScope.count == 1, reviewed.keywords.count == 1,
              !reviewed.allowAllPrivateChats else { throw CRMError.invalid }
        try locked {
            var snapshot = try load()
            guard let index = snapshot.rules.firstIndex(where: { $0.id == reviewed.id }) else { throw CRMError.missing }
            guard snapshot.rules[index] == reviewed else { throw CRMError.stale }
            var updated = reviewed
            let normalized = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            updated.keywords = [normalized]
            updated.name = normalized
            updated.replyText = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            snapshot.rules[index] = try updated.validated()
            try save(snapshot)
        }
    }

    public func deleteRule(id: UUID) throws {
        try locked {
            var snapshot = try load()
            snapshot.rules.removeAll { $0.id == id && $0.accountID == accountID }
            try save(snapshot)
        }
    }
    public func saveRule(_ rule: AutomationRule) throws {
        guard rule.accountID == accountID else { throw CRMError.wrongAccount }
        try locked {
            var snapshot = try load()
            let rule = try rule.validated()
            if let index = snapshot.rules.firstIndex(where: { $0.id == rule.id }) {
                snapshot.rules[index] = rule
            } else {
                guard snapshot.rules.count < 200 else { throw CRMError.tooLarge }
                snapshot.rules.append(rule)
            }
            try save(snapshot)
        }
    }
    public func appendLog(_ entry: AutomationLogEntry) throws {
        try locked {
            var snapshot = try load()
            snapshot.log.append(entry)
            if snapshot.log.count > 1000 { snapshot.log.removeFirst(snapshot.log.count - 1000) }
            try save(snapshot)
        }
    }
    public func log() throws -> [AutomationLogEntry] { try locked { try load().log } }
    public func mode() throws -> (mode: AutomationMode, cloudEnabled: Bool) {
        try locked { let s = try load(); return (s.mode, s.cloudEnabled) }
    }
    public func purgeAccount() throws {
        try locked { if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) } }
    }
}
/// Bot Manager: only bots the user owns; token stays in Keychain (UI layer).
public struct ManagedBot: Codable, Equatable, Identifiable {
    public var id = UUID()
    public let accountID: Int64
    public var username: String
    public var welcomeText: String = ""
    public var awayText: String = ""
    public var quickReplies: [String] = []
    public var approveJoinRequests: Bool = false
    public init(accountID: Int64, username: String) { self.accountID = accountID; self.username = username }
    public func validated() throws -> ManagedBot {
        guard case .username = GroupLink.parse("@" + username.trimmingCharacters(in: CharacterSet(charactersIn: "@ "))),
              welcomeText.utf8.count <= 4096, awayText.utf8.count <= 4096,
              quickReplies.count <= 50 else { throw CRMError.invalid }
        return self
    }
    public static func isValidBotTokenShape(_ token: String) -> Bool {
        let parts = token.split(separator: ":", maxSplits: 1)
        return parts.count == 2 && parts[0].allSatisfy(\.isNumber) && parts[0].count >= 5
            && parts[1].count >= 30 && parts[1].utf8.allSatisfy { $0.isLetterOrDigitPublic || $0 == 45 || $0 == 95 }
    }
}
private extension UInt8 {
    var isLetterOrDigitPublic: Bool { (65...90).contains(self) || (97...122).contains(self) || (48...57).contains(self) }
}

/// Persistent manual-takeover peers per account (survives restart).
public final class TakeoverStore {
    private static let lock = NSLock()
    private let file: URL
    public let accountID: Int64
    public init(directory: URL, accountID: Int64) {
        self.accountID = accountID
        self.file = directory.appendingPathComponent("takeover-\(accountID).json")
    }
    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        Self.lock.lock(); defer { Self.lock.unlock() }; return try body()
    }
    private func readPeers() throws -> Set<Int64> {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: file) }
        catch let e as NSError where e.domain == NSCocoaErrorDomain && (e.code == NSFileNoSuchFileError || e.code == NSFileReadNoSuchFileError) { return [] }
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 256 * 1024 + 1) ?? Data()
        guard data.count <= 256 * 1024 else { throw CRMError.tooLarge }
        let peers = try JSONDecoder().decode([Int64].self, from: data)
        guard peers.count <= 10000 else { throw CRMError.tooLarge }
        return Set(peers)
    }
    public func peers() throws -> Set<Int64> { try locked { try readPeers() } }
    public func set(_ peerID: Int64, takenOver: Bool) throws {
        try locked {
            var current = try readPeers()
            if takenOver { current.insert(peerID) } else { current.remove(peerID) }
            guard current.count <= 10000 else { throw CRMError.tooLarge }
            let data = try JSONEncoder().encode(Array(current).sorted())
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            #if os(iOS)
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            #else
            try data.write(to: file, options: .atomic)
            #endif
        }
    }
    public func purgeAccount() throws {
        try locked {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        }
    }
}
