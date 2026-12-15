import Foundation

/// Multi-account inbox work queue (Phase 3/7). Stores only workflow metadata
/// keyed by account + peer: no chat history copies.
public enum InboxStatus: String, Codable, CaseIterable { case unanswered, inProgress, done }
public struct InboxEntry: Codable, Equatable, Identifiable {
    public let id: UUID
    public let accountID: Int64
    public let peerID: Int64
    public var customerID: UUID?
    public var status: InboxStatus
    public var labels: [String]
    public var followUp: Date?
    public var lastInboundAt: Date?
    public var lastOutboundAt: Date?
    public var lastInboundMessageID: Int64?
    public var seenMessageIDs: [Int64] = []
    public private(set) var revision: Int
    public let createdAt: Date
    public private(set) var updatedAt: Date
    public init(id: UUID = UUID(), accountID: Int64, peerID: Int64, customerID: UUID? = nil, now: Date = Date()) {
        self.id = id; self.accountID = accountID; self.peerID = peerID; self.customerID = customerID
        self.status = .unanswered; self.labels = []; self.followUp = nil
        self.lastInboundAt = nil; self.lastOutboundAt = nil
        self.revision = 0; self.createdAt = now; self.updatedAt = now
    }
    fileprivate func validated() throws -> InboxEntry {
        var copy = self
        copy.labels = Array(Set(labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
        guard copy.labels.count <= 32, copy.labels.allSatisfy({ $0.utf8.count <= 128 }),
              revision >= 0, revision < Int.max else { throw CRMError.invalid }
        return copy
    }
    mutating func touch(now: Date) { revision += 1; updatedAt = now }
}
public struct QuickReply: Codable, Equatable, Identifiable {
    public let id: UUID
    public var title: String
    public var text: String
    public init(id: UUID = UUID(), title: String, text: String) {
        self.id = id; self.title = title; self.text = text
    }
    /// Personalize `{name}` placeholders only; no other templating.
    public func rendered(name: String) -> String {
        text.replacingOccurrences(of: "{name}", with: name)
    }
}
public final class InboxStore {
    private struct Snapshot: Codable {
        var version = 1
        var accountID: Int64
        var entries: [InboxEntry] = []
        var quickReplies: [QuickReply] = []
    }
    private static let lock = NSLock()
    public static let maximumBytes = 4 * 1024 * 1024
    public static let maximumEntries = 10000
    private let file: URL
    public let accountID: Int64
    public init(directory: URL, accountID: Int64) {
        self.accountID = accountID
        self.file = directory.appendingPathComponent("inbox-\(accountID).json")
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
        guard snapshot.accountID == accountID, snapshot.entries.allSatisfy({ $0.accountID == accountID }) else { throw CRMError.wrongAccount }
        guard snapshot.entries.count <= Self.maximumEntries,
              Set(snapshot.entries.map(\.peerID)).count == snapshot.entries.count else { throw CRMError.duplicate }
        for entry in snapshot.entries { _ = try entry.validated() }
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
    /// Minimal read-only counts for the explicitly opened multi-account overview.
    /// No message text, peer identities, labels or reply templates leave this store.
    public func workflowCounts() throws -> (total: Int, unanswered: Int, inProgress: Int, done: Int) {
        try locked {
            let entries = try load().entries
            var unanswered = 0, inProgress = 0, done = 0
            for entry in entries {
                switch entry.status {
                case .unanswered: unanswered += 1
                case .inProgress: inProgress += 1
                case .done: done += 1
                }
            }
            return (entries.count, unanswered, inProgress, done)
        }
    }

    /// Counts and a bounded list from the same local snapshot.
    public func overviewSnapshot() throws -> (counts: (total: Int, unanswered: Int, inProgress: Int, done: Int), conversations: [InboxOverviewConversation]) {
        try locked {
            let entries = try load().entries
            var unanswered = 0, inProgress = 0, done = 0
            var rows: [InboxOverviewConversation] = []
            rows.reserveCapacity(entries.count)
            for entry in entries {
                switch entry.status {
                case .unanswered: unanswered += 1
                case .inProgress: inProgress += 1
                case .done: done += 1
                }
                rows.append(InboxOverviewConversation(accountID: accountID, peerID: entry.peerID,
                    status: entry.status, activity: max(entry.lastInboundAt ?? entry.updatedAt, entry.updatedAt),
                    followUp: entry.followUp))
            }
            return ((entries.count, unanswered, inProgress, done),
                    Array(InboxOverviewProjection.recent(rows).prefix(InboxOverviewProjection.perAccountLimit)))
        }
    }

    public func entries(status: InboxStatus? = nil, label: String? = nil) throws -> [InboxEntry] {
        try locked {
            try load().entries.filter { entry in
                (status == nil || entry.status == status) && (label.map { entry.labels.contains($0) } ?? true)
            }.sorted { ($0.lastInboundAt ?? $0.updatedAt) > ($1.lastInboundAt ?? $1.updatedAt) }
        }
    }
    /// Link a CRM customer to a conversation WITHOUT fabricating an inbound
    /// event: status and inbound timestamps are preserved exactly.
    @discardableResult public func linkCustomer(peerID: Int64, customerID: UUID) throws -> InboxEntry {
        try locked {
            var s = try load()
            if let i = s.entries.firstIndex(where: { $0.peerID == peerID }) {
                if s.entries[i].customerID != customerID {
                    s.entries[i].customerID = customerID
                    s.entries[i].touch(now: Date())
                    try save(s)
                }
                return s.entries[i]
            }
            guard s.entries.count < Self.maximumEntries else { throw CRMError.tooLarge }
            var entry = InboxEntry(accountID: accountID, peerID: peerID, customerID: customerID)
            entry.status = .inProgress
            s.entries.append(entry)
            try save(s)
            return entry
        }
    }
    /// Sync reviewed CRM links with one bounded read and at most one atomic write.
    /// Missing CRM links are detached without deleting conversation workflow metadata.
    /// No incoming/outgoing event, consent or chat history is synthesized.
    public func syncCustomers(_ customers: [CRMCustomer], now: Date = Date()) throws {
        guard customers.allSatisfy({ $0.accountID == accountID }) else { throw CRMError.wrongAccount }
        var links: [Int64: UUID] = [:]
        for customer in customers {
            guard let peer = customer.peerID else { continue }
            guard links[peer] == nil else { throw CRMError.duplicate }
            links[peer] = customer.id
        }
        try locked {
            var snapshot = try load()
            let existing = Set(snapshot.entries.map(\.peerID))
            let newPeers = links.keys.filter { !existing.contains($0) }.sorted()
            guard newPeers.count <= Self.maximumEntries - snapshot.entries.count else { throw CRMError.tooLarge }
            var changed = false
            for index in snapshot.entries.indices {
                let target = links[snapshot.entries[index].peerID]
                if snapshot.entries[index].customerID != target {
                    snapshot.entries[index].customerID = target
                    snapshot.entries[index].touch(now: now)
                    changed = true
                }
            }
            for peer in newPeers {
                var entry = InboxEntry(accountID: accountID, peerID: peer, customerID: links[peer], now: now)
                entry.status = .inProgress
                snapshot.entries.append(entry)
                changed = true
            }
            if changed { try save(snapshot) }
        }
    }
    /// Minimal notification metadata, not a copy of chat content.
    public struct InboundEvent {
        public let peerID: Int64
        public let messageID: Int64
        public let date: Date
        public init(peerID: Int64, messageID: Int64, date: Date) {
            self.peerID = peerID
            self.messageID = messageID
            self.date = date
        }
    }

    private func applyInbound(_ event: InboundEvent, customerID: UUID?,
                              snapshot: inout Snapshot, indices: inout [Int64: Int]) throws -> InboxEntry? {
        if let i = indices[event.peerID] {
            guard !snapshot.entries[i].seenMessageIDs.contains(event.messageID) else { return nil }
            snapshot.entries[i].seenMessageIDs.append(event.messageID)
            if snapshot.entries[i].seenMessageIDs.count > 500 {
                snapshot.entries[i].seenMessageIDs.removeFirst(snapshot.entries[i].seenMessageIDs.count - 500)
            }
            // A delayed notification must not replace a newer inbound timestamp or reopen a completed chat.
            if snapshot.entries[i].lastInboundAt.map({ event.date >= $0 }) ?? true {
                snapshot.entries[i].lastInboundMessageID = event.messageID
                snapshot.entries[i].lastInboundAt = event.date
                if snapshot.entries[i].status == .done { snapshot.entries[i].status = .unanswered }
            }
            if let customerID { snapshot.entries[i].customerID = customerID }
            snapshot.entries[i].touch(now: max(snapshot.entries[i].updatedAt, event.date))
            return snapshot.entries[i]
        }
        guard snapshot.entries.count < Self.maximumEntries else { throw CRMError.tooLarge }
        var entry = InboxEntry(accountID: accountID, peerID: event.peerID, customerID: customerID, now: event.date)
        entry.lastInboundAt = event.date
        entry.lastInboundMessageID = event.messageID
        entry.seenMessageIDs = [event.messageID]
        indices[event.peerID] = snapshot.entries.count
        snapshot.entries.append(entry)
        return entry
    }

    /// Record a real notification batch with one read and at most one atomic write.
    /// Duplicates and out-of-order delivery are handled without copying text.
    @discardableResult public func recordInboundBatch(_ events: [InboundEvent]) throws -> Int {
        guard !events.isEmpty else { return 0 }
        guard events.count <= Self.maximumEntries else { throw CRMError.tooLarge }
        return try locked {
            var snapshot = try load()
            var indices = Dictionary(uniqueKeysWithValues: snapshot.entries.enumerated().map { ($0.element.peerID, $0.offset) })
            var count = 0
            for event in events {
                if try applyInbound(event, customerID: nil, snapshot: &snapshot, indices: &indices) != nil {
                    count += 1
                }
            }
            if count > 0 { try save(snapshot) }
            return count
        }
    }

    /// Record a REAL inbound Telegram message, deduplicated by message ID.
    /// Returns nil when the message was already processed.
    @discardableResult public func recordInbound(peerID: Int64, messageID: Int64, customerID: UUID? = nil, at date: Date = Date()) throws -> InboxEntry? {
        try locked {
            var snapshot = try load()
            var indices = Dictionary(uniqueKeysWithValues: snapshot.entries.enumerated().map { ($0.element.peerID, $0.offset) })
            let event = InboundEvent(peerID: peerID, messageID: messageID, date: date)
            let entry = try applyInbound(event, customerID: customerID, snapshot: &snapshot, indices: &indices)
            if entry != nil { try save(snapshot) }
            return entry
        }
    }
    @discardableResult public func recordOutbound(peerID: Int64, at date: Date = Date()) throws -> InboxEntry? {
        try locked {
            var s = try load()
            guard let i = s.entries.firstIndex(where: { $0.peerID == peerID }) else { return nil }
            s.entries[i].lastOutboundAt = date
            if s.entries[i].status == .unanswered { s.entries[i].status = .inProgress }
            s.entries[i].touch(now: date)
            try save(s)
            return s.entries[i]
        }
    }
    @discardableResult public func update(id: UUID, revision: Int, status: InboxStatus? = nil,
                                          labels: [String]? = nil, followUp: Date?? = nil,
                                          customerID: UUID?? = nil, now: Date = Date()) throws -> InboxEntry {
        try locked {
            var s = try load()
            guard let i = s.entries.firstIndex(where: { $0.id == id }) else { throw CRMError.missing }
            guard s.entries[i].revision == revision else { throw CRMError.stale }
            if let status { s.entries[i].status = status }
            if let labels { s.entries[i].labels = labels }
            if let followUp { s.entries[i].followUp = followUp }
            if let customerID { s.entries[i].customerID = customerID }
            s.entries[i] = try s.entries[i].validated()
            s.entries[i].touch(now: now)
            try save(s)
            return s.entries[i]
        }
    }
    public func followUpDue(before date: Date) throws -> [InboxEntry] {
        try locked {
            try load().entries.filter { ($0.followUp.map { $0 <= date } ?? false) && $0.status != .done }
                .sorted { ($0.followUp ?? .distantFuture) < ($1.followUp ?? .distantFuture) }
        }
    }
    /// Read a consistent view of conversations and saved replies without decoding twice.
    public func workspaceSnapshot() throws -> (entries: [InboxEntry], replies: [QuickReply]) {
        try locked {
            let snapshot = try load()
            let entries = snapshot.entries.sorted {
                let lhs = $0.lastInboundAt ?? $0.updatedAt
                let rhs = $1.lastInboundAt ?? $1.updatedAt
                if lhs != rhs { return lhs > rhs }
                return $0.id.uuidString < $1.id.uuidString
            }
            return (entries, snapshot.quickReplies)
        }
    }

    /// Delete only the version reviewed by the user; do not remove a newer edit.
    public func deleteReviewedQuickReply(_ reviewed: QuickReply) throws {
        try locked {
            var snapshot = try load()
            guard let index = snapshot.quickReplies.firstIndex(where: { $0.id == reviewed.id }) else { throw CRMError.missing }
            guard snapshot.quickReplies[index] == reviewed else { throw CRMError.stale }
            snapshot.quickReplies.remove(at: index)
            try save(snapshot)
        }
    }

    /// Save a new template or update only the exact version the editor opened.
    /// A stale/deleted template must never be silently recreated or overwritten.
    public func saveReviewedQuickReply(_ reply: QuickReply, reviewed: QuickReply?) throws {
        guard !reply.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !reply.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              reply.title.utf8.count <= 128, reply.text.utf8.count <= 4096 else { throw CRMError.invalid }
        try locked {
            var snapshot = try load()
            let index = snapshot.quickReplies.firstIndex(where: { $0.id == reply.id })
            if let reviewed {
                guard reviewed.id == reply.id else { throw CRMError.invalid }
                guard let index else { throw CRMError.missing }
                guard snapshot.quickReplies[index] == reviewed else { throw CRMError.stale }
                guard snapshot.quickReplies[index] != reply else { return }
                snapshot.quickReplies[index] = reply
            } else {
                guard index == nil else { throw CRMError.duplicate }
                guard snapshot.quickReplies.count < 200 else { throw CRMError.tooLarge }
                snapshot.quickReplies.append(reply)
            }
            try save(snapshot)
        }
    }

    public func quickReplies() throws -> [QuickReply] { try locked { try load().quickReplies } }
    public func saveQuickReply(_ reply: QuickReply) throws {
        guard !reply.title.isEmpty, reply.title.utf8.count <= 128, reply.text.utf8.count <= 4096 else { throw CRMError.invalid }
        try locked {
            var s = try load()
            if let i = s.quickReplies.firstIndex(where: { $0.id == reply.id }) {
                s.quickReplies[i] = reply
            } else {
                guard s.quickReplies.count < 200 else { throw CRMError.tooLarge }
                s.quickReplies.append(reply)
            }
            try save(s)
        }
    }
    public func deleteQuickReply(id: UUID) throws {
        try locked {
            var s = try load()
            s.quickReplies.removeAll { $0.id == id }
            try save(s)
        }
    }
    public func purgeAccount() throws {
        try locked {
            if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
        }
    }
}
