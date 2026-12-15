import Foundation

public enum CRMError: Error, Equatable { case invalid, wrongAccount, duplicate, missing, stale, unsupportedVersion, tooLarge }
public enum CRMStage: String, Codable, CaseIterable { case new, lead, consulting, purchased, vip }
public enum CRMConsentStatus: String, Codable { case unknown, granted, revoked }
public struct CRMConsent: Codable, Equatable {
    public let status: CRMConsentStatus
    public let evidence: String
    public let recordedAt: Date
    public let expiresAt: Date?
    public init(status: CRMConsentStatus, evidence: String, recordedAt: Date = Date(), expiresAt: Date? = nil) {
        self.status = status; self.evidence = evidence; self.recordedAt = recordedAt; self.expiresAt = expiresAt
    }
    public func isGranted(at date: Date) -> Bool {
        status == .granted && !evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && recordedAt <= date && (expiresAt.map { date < $0 } ?? true)
    }
}
public struct CRMHistoryEntry: Codable, Equatable, Identifiable {
    public let id: UUID
    public let at: Date
    public let kind: String
    public let text: String
    public init(id: UUID = UUID(), at: Date = Date(), kind: String, text: String) {
        self.id = id; self.at = at; self.kind = kind; self.text = text
    }
}
public struct CRMCustomer: Codable, Equatable, Identifiable {
    public let id: UUID
    public let accountID: Int64
    public var peerID: Int64?
    public var name: String
    public var username = ""
    public var phone = ""
    public var source = "manual"
    public var stage: CRMStage = .new
    public var labels: [String] = []
    public var notes = ""
    public var followUp: Date?
    public var consent: [String: CRMConsent] = [:]
    public var history: [CRMHistoryEntry] = []
    public internal(set) var revision = 0
    public let createdAt: Date
    public internal(set) var updatedAt: Date
    public init(id: UUID = UUID(), accountID: Int64, name: String, now: Date = Date()) {
        self.id = id; self.accountID = accountID; self.name = name; self.createdAt = now; self.updatedAt = now
    }
    private enum CodingKeys: String, CodingKey {
        case id, accountID, peerID, name, username, phone, source, stage, labels, notes, followUp, consent, history, revision, createdAt, updatedAt
    }
    /// Tolerates snapshots written before `history` existed.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        accountID = try c.decode(Int64.self, forKey: .accountID)
        peerID = try c.decodeIfPresent(Int64.self, forKey: .peerID)
        name = try c.decode(String.self, forKey: .name)
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        phone = try c.decodeIfPresent(String.self, forKey: .phone) ?? ""
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "manual"
        stage = try c.decodeIfPresent(CRMStage.self, forKey: .stage) ?? .new
        labels = try c.decodeIfPresent([String].self, forKey: .labels) ?? []
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        followUp = try c.decodeIfPresent(Date.self, forKey: .followUp)
        consent = try c.decodeIfPresent([String: CRMConsent].self, forKey: .consent) ?? [:]
        history = try c.decodeIfPresent([CRMHistoryEntry].self, forKey: .history) ?? []
        revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 0
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }
    fileprivate func validated() throws -> CRMCustomer {
        var c = self
        c.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        c.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        c.phone = phone.trimmingCharacters(in: .whitespacesAndNewlines)
        c.labels = Array(Set(labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
        guard !c.name.isEmpty, c.name.utf8.count <= 512, c.username.utf8.count <= 128, c.phone.utf8.count <= 64,
              source.utf8.count <= 512, notes.utf8.count <= 8192, c.labels.count <= 32, c.labels.allSatisfy({ $0.utf8.count <= 128 }),
              consent.count <= 16, consent.allSatisfy({ entry in !entry.key.isEmpty && entry.key.utf8.count <= 64 && entry.value.evidence.utf8.count <= 512 && (entry.value.status != .granted || !entry.value.evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) && (entry.value.expiresAt.map { $0 > entry.value.recordedAt } ?? true) }),
              history.count <= 200, history.allSatisfy({ $0.kind.utf8.count <= 64 && $0.text.utf8.count <= 2048 }),
              revision >= 0, revision < Int.max else { throw CRMError.invalid }
        return c
    }
    private var normalizedPhone: String { String(phone.filter { $0.isASCII && $0.isNumber }) }
    private var normalizedUsername: String { username.trimmingCharacters(in: CharacterSet(charactersIn: "@")).lowercased() }
    public func suggestsDuplicate(of other: CRMCustomer) -> Bool {
        guard accountID == other.accountID, id != other.id else { return false }
        return (peerID != nil && peerID == other.peerID) || (!normalizedPhone.isEmpty && normalizedPhone == other.normalizedPhone) || (!normalizedUsername.isEmpty && normalizedUsername == other.normalizedUsername)
    }
}

/// Bounded, single-process local repository. No Postbox changes, network or automatic merge.
public final class CRMStore {
    private struct Snapshot: Codable { let version: Int; let accountID: Int64; var customers: [CRMCustomer] }
    private static let lock = NSLock()
    public static let maximumBytes = 16 * 1024 * 1024
    public static let maximumCustomers = 5000
    private let file: URL
    public let accountID: Int64
    public init(directory: URL, accountID: Int64) {
        self.accountID = accountID; self.file = directory.appendingPathComponent("crm-\(accountID).json")
    }
    private func locked<T>(_ body: () throws -> T) rethrows -> T { Self.lock.lock(); defer { Self.lock.unlock() }; return try body() }
    private func validate(_ snapshot: Snapshot) throws {
        guard snapshot.version == 1 else { throw CRMError.unsupportedVersion }
        guard snapshot.accountID == accountID, snapshot.customers.allSatisfy({ $0.accountID == accountID }) else { throw CRMError.wrongAccount }
        guard snapshot.customers.count <= Self.maximumCustomers else { throw CRMError.tooLarge }
        guard Set(snapshot.customers.map(\.id)).count == snapshot.customers.count else { throw CRMError.duplicate }
        let peers = snapshot.customers.compactMap(\.peerID)
        guard Set(peers).count == peers.count else { throw CRMError.duplicate }
        for c in snapshot.customers { guard try c.validated() == c else { throw CRMError.invalid } }
    }
    private func load() throws -> Snapshot {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: file) }
        catch let e as NSError where e.domain == NSCocoaErrorDomain && e.code == NSFileNoSuchFileError { return Snapshot(version: 1, accountID: accountID, customers: []) }
        catch let e as NSError where e.domain == NSCocoaErrorDomain && e.code == NSFileReadNoSuchFileError { return Snapshot(version: 1, accountID: accountID, customers: []) }
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.maximumBytes + 1) ?? Data()
        guard data.count <= Self.maximumBytes else { throw CRMError.tooLarge }
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
        try validate(snapshot); return snapshot
    }
    private func save(_ snapshot: Snapshot) throws {
        try validate(snapshot)
        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= Self.maximumBytes else { throw CRMError.tooLarge }
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        var protectedDirectory = directory
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try protectedDirectory.setResourceValues(values)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }
    public func customers(query: String = "", stage: CRMStage? = nil, label: String? = nil) throws -> [CRMCustomer] {
        try locked { try load().customers.filter { c in
            (stage == nil || c.stage == stage) && (label.map { c.labels.contains($0) } ?? true) && (query.isEmpty || ([c.name, c.username, c.phone, c.notes] + c.labels).contains { $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil })
        }.sorted { $0.updatedAt == $1.updatedAt ? $0.id.uuidString < $1.id.uuidString : $0.updatedAt > $1.updatedAt } }
    }
    public func customerForPeer(_ peerID: Int64) throws -> CRMCustomer? {
        guard peerID != 0 else { throw CRMError.invalid }
        return try locked { try load().customers.first { $0.peerID == peerID } }
    }

    /// Resolve an existing reviewed binding, never by a mutable username or display name.
    /// A stale Inbox link must not open another customer's record.
    public func customerForReviewedLink(id: UUID, peerID: Int64) throws -> CRMCustomer {
        guard peerID != 0 else { throw CRMError.invalid }
        return try locked {
            let snapshot = try load()
            guard let customer = snapshot.customers.first(where: { $0.id == id }) else { throw CRMError.missing }
            guard customer.peerID == peerID else { throw CRMError.stale }
            return customer
        }
    }

    public func insert(_ customers: [CRMCustomer]) throws {
        try locked {
            var snapshot = try load()
            guard customers.count <= Self.maximumCustomers - snapshot.customers.count else { throw CRMError.tooLarge }
            guard customers.allSatisfy({ $0.revision == 0 }) else { throw CRMError.invalid }
            snapshot.customers += try customers.map { try $0.validated() }
            try save(snapshot)
        }
    }
    /// Confirm a reviewed offline import batch (CSV/TXT/vCard/XLSX) against the latest snapshot, atomically.
    /// A duplicate introduced after preview rejects the entire batch; never merge or grant consent.
    public func insertImported(_ customers: [CRMCustomer]) throws {
        try locked {
            var snapshot = try load()
            guard customers.count <= Self.maximumCustomers - snapshot.customers.count else { throw CRMError.tooLarge }
            guard customers.allSatisfy({ $0.accountID == accountID }) else { throw CRMError.wrongAccount }
            for customer in customers {
                guard customer.revision == 0, ["csv", "txt", "vcard", "xlsx"].contains(customer.source), customer.peerID == nil, customer.consent.isEmpty, customer.history.isEmpty else { throw CRMError.invalid }
                let candidate = try customer.validated()
                guard !snapshot.customers.contains(where: { $0.id == candidate.id || candidate.suggestsDuplicate(of: $0) }) else { throw CRMError.duplicate }
                snapshot.customers.append(candidate)
            }
            if !customers.isEmpty { try save(snapshot) }
        }
    }
    @discardableResult public func update(_ customer: CRMCustomer, now: Date = Date()) throws -> CRMCustomer {
        try locked {
            guard customer.accountID == accountID else { throw CRMError.wrongAccount }
            var s = try load(); guard let i = s.customers.firstIndex(where: { $0.id == customer.id }) else { throw CRMError.missing }
            guard s.customers[i].revision == customer.revision, s.customers[i].createdAt == customer.createdAt else { throw CRMError.stale }
            var c = try customer.validated(); c.revision += 1; c.updatedAt = now; s.customers[i] = c
            try save(s); return c
        }
    }
    public func delete(id: UUID, revision: Int) throws {
        try locked {
            var s = try load(); guard let i = s.customers.firstIndex(where: { $0.id == id }) else { throw CRMError.missing }
            guard s.customers[i].revision == revision else { throw CRMError.stale }
            s.customers.remove(at: i); try save(s)
        }
    }
}

public enum CRMSort { case updatedDesc, nameAsc, followUpAsc, stageAsc }

extension CRMStore {
    public func customers(query: String = "", stage: CRMStage? = nil, label: String? = nil,
                          sort: CRMSort, offset: Int = 0, limit: Int = 100) throws -> [CRMCustomer] {
        var result = try customers(query: query, stage: stage, label: label)
        switch sort {
        case .updatedDesc: break
        case .nameAsc: result.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .followUpAsc: result.sort { ($0.followUp ?? .distantFuture) < ($1.followUp ?? .distantFuture) }
        case .stageAsc:
            let rank: [CRMStage: Int] = [.new: 0, .lead: 1, .consulting: 2, .purchased: 3, .vip: 4]
            result.sort { (rank[$0.stage] ?? 0) < (rank[$1.stage] ?? 0) }
        }
        return Array(result[CRMReviewPolicy.pageRange(count: result.count, offset: offset, limit: limit)])
    }
    public func allLabels() throws -> [String] {
        try locked { Array(Set(try load().customers.flatMap(\.labels))).sorted() }
    }
    public func followUpDue(before date: Date) throws -> [CRMCustomer] {
        try locked {
            try load().customers.filter { ($0.followUp.map { $0 <= date } ?? false) }
                .sorted { ($0.followUp ?? .distantFuture) < ($1.followUp ?? .distantFuture) }
        }
    }
    @discardableResult public func appendHistory(id: UUID, revision: Int, entry: CRMHistoryEntry, now: Date = Date()) throws -> CRMCustomer {
        try locked {
            var s = try load()
            guard let i = s.customers.firstIndex(where: { $0.id == id }) else { throw CRMError.missing }
            guard s.customers[i].revision == revision else { throw CRMError.stale }
            guard s.customers[i].history.count < 200 else { throw CRMError.tooLarge }
            s.customers[i].history.append(entry)
            s.customers[i].revision += 1
            s.customers[i].updatedAt = now
            _ = try s.customers[i].validated()
            try save(s)
            return s.customers[i]
        }
    }
    /// A confirmed native peer binding is a separate operation from editing
    /// a name/username. A changed identity never inherits an earlier grant.
    @discardableResult public func linkReviewedPeer(id: UUID, revision: Int, peerID: Int64, now: Date = Date()) throws -> CRMCustomer {
        guard peerID != 0 else { throw CRMError.invalid }
        return try locked {
            var snapshot = try load()
            guard let index = snapshot.customers.firstIndex(where: { $0.id == id }) else { throw CRMError.missing }
            guard snapshot.customers[index].revision == revision else { throw CRMError.stale }
            guard !snapshot.customers.contains(where: { $0.id != id && $0.peerID == peerID }) else { throw CRMError.duplicate }
            var customer = snapshot.customers[index]
            if customer.peerID == peerID { return customer }
            customer.peerID = peerID
            customer.consent = customer.consent.filter { $0.value.status == .revoked }
            customer.revision += 1
            customer.updatedAt = now
            snapshot.customers[index] = customer
            try save(snapshot)
            return customer
        }
    }

    @discardableResult public func setConsent(id: UUID, revision: Int, purpose: String, consent: CRMConsent, now: Date = Date()) throws -> CRMCustomer {
        try locked {
            var s = try load()
            guard let i = s.customers.firstIndex(where: { $0.id == id }) else { throw CRMError.missing }
            guard s.customers[i].revision == revision else { throw CRMError.stale }
            s.customers[i].consent[purpose] = consent
            s.customers[i].history.append(CRMHistoryEntry(at: now, kind: "consent", text: "\(purpose): \(consent.status.rawValue)"))
            s.customers[i].revision += 1
            s.customers[i].updatedAt = now
            _ = try s.customers[i].validated()
            try save(s)
            return s.customers[i]
        }
    }
    /// Preview of a merge without writing: labels union, notes/history combined,
    /// revoked consent always wins; grants never move from the duplicate.
    /// Keep the linked record as primary; never silently change its identity.
    public static func mergePreview(primary: CRMCustomer, duplicate: CRMCustomer) throws -> CRMCustomer {
        guard primary.accountID == duplicate.accountID, primary.id != duplicate.id else { throw CRMError.invalid }
        guard CRMReviewPolicy.allowsMerge(primaryPeerID: primary.peerID, duplicatePeerID: duplicate.peerID) else { throw CRMError.invalid }
        var merged = primary
        if !CRMReviewPolicy.retainsPrimaryGrant(peerID: primary.peerID) {
            merged.consent = merged.consent.filter { $0.value.status == .revoked }
        }
        if merged.username.isEmpty { merged.username = duplicate.username }
        if merged.phone.isEmpty { merged.phone = duplicate.phone }
        merged.labels = Array(Set(primary.labels + duplicate.labels)).sorted()
        let notes = [primary.notes, duplicate.notes].filter { !$0.isEmpty }
        merged.notes = notes.joined(separator: "\n---\n")
        let rank: [CRMStage: Int] = [.new: 0, .lead: 1, .consulting: 2, .purchased: 3, .vip: 4]
        if (rank[duplicate.stage] ?? 0) > (rank[primary.stage] ?? 0) { merged.stage = duplicate.stage }
        merged.followUp = [primary.followUp, duplicate.followUp].compactMap { $0 }.min()
        for (purpose, consent) in duplicate.consent where consent.status == .revoked {
            if let existing = merged.consent[purpose], existing.status == .revoked,
               existing.recordedAt >= consent.recordedAt { continue }
            merged.consent[purpose] = consent
        }
        merged.history = (primary.history + duplicate.history).sorted { $0.at < $1.at }
        return try merged.validated()
    }
    @discardableResult public func merge(primaryID: UUID, duplicateID: UUID, primaryRevision: Int, duplicateRevision: Int, now: Date = Date()) throws -> CRMCustomer {
        try locked {
            var s = try load()
            guard let pi = s.customers.firstIndex(where: { $0.id == primaryID }),
                  let di = s.customers.firstIndex(where: { $0.id == duplicateID }) else { throw CRMError.missing }
            guard s.customers[pi].revision == primaryRevision, s.customers[di].revision == duplicateRevision else { throw CRMError.stale }
            var merged = try Self.mergePreview(primary: s.customers[pi], duplicate: s.customers[di])
            merged.history.append(CRMHistoryEntry(at: now, kind: "merge", text: "merged \(duplicateID.uuidString)"))
            merged.revision = s.customers[pi].revision + 1
            merged.updatedAt = now
            s.customers[pi] = merged
            s.customers.remove(at: di)
            try save(s)
            return merged
        }
    }
    private struct Backup: Codable { var version = 1; var accountID: Int64; var exportedAt: Date; var customers: [CRMCustomer] }
    public func backupData(now: Date = Date()) throws -> Data {
        try locked {
            let snapshot = try load()
            let data = try JSONEncoder().encode(Backup(accountID: accountID, exportedAt: now, customers: snapshot.customers))
            guard data.count <= Self.maximumBytes else { throw CRMError.tooLarge }
            return data
        }
    }
    /// Immutable reviewed, additive restore. Existing records (including
    /// revocations) are never overwritten by an older backup.
    public struct RestorePreview {
        public let accountID: Int64
        public let exportedAt: Date
        public let skippedCount: Int
        public var readyCount: Int { candidates.count }
        fileprivate let baseline: [CRMCustomer]
        fileprivate let candidates: [CRMCustomer]
    }
    public func previewRestore(_ data: Data, now: Date = Date()) throws -> RestorePreview {
        guard data.count <= Self.maximumBytes else { throw CRMError.tooLarge }
        let backup = try JSONDecoder().decode(Backup.self, from: data)
        guard backup.version == 1 else { throw CRMError.unsupportedVersion }
        guard backup.accountID == accountID else { throw CRMError.wrongAccount }
        try validate(Snapshot(version: 1, accountID: accountID, customers: backup.customers))
        return try locked {
            let baseline = try load().customers
            var compared = baseline
            var candidates: [CRMCustomer] = []
            var skipped = 0
            for original in backup.customers {
                if compared.contains(where: { $0.id == original.id || original.suggestsDuplicate(of: $0) }) {
                    skipped += 1
                    continue
                }
                // Preserve the original identity for repeat-import detection,
                // but never revive a transport binding or an old grant.
                var candidate = CRMCustomer(id: original.id, accountID: accountID, name: original.name, now: now)
                candidate.username = original.username
                candidate.phone = original.phone
                candidate.source = "backup"
                candidate.stage = original.stage
                candidate.labels = original.labels
                candidate.notes = original.notes
                candidate.followUp = original.followUp
                candidate.history = original.history
                candidate.consent = original.consent.filter { $0.value.status == .revoked }
                candidate = try candidate.validated()
                candidates.append(candidate)
                compared.append(original)
            }
            guard candidates.count <= Self.maximumCustomers - baseline.count else { throw CRMError.tooLarge }
            return RestorePreview(accountID: accountID, exportedAt: backup.exportedAt,
                                  skippedCount: skipped, baseline: baseline, candidates: candidates)
        }
    }
    /// Confirm only the exact reviewed snapshot. Any intervening CRM update
    /// requires a fresh preview, so revocations cannot be lost in a race.
    public func confirmRestore(_ preview: RestorePreview) throws {
        guard preview.accountID == accountID else { throw CRMError.wrongAccount }
        try locked {
            var snapshot = try load()
            guard snapshot.customers == preview.baseline else { throw CRMError.stale }
            guard preview.candidates.count <= Self.maximumCustomers - snapshot.customers.count else { throw CRMError.tooLarge }
            guard !preview.candidates.isEmpty else { return }
            snapshot.customers += preview.candidates
            try save(snapshot)
        }
    }
    /// Compatibility for explicit callers. Restores missing records only;
    /// interactive UI must use previewRestore/confirmRestore separately.
    public func restoreBackup(_ data: Data) throws {
        try confirmRestore(previewRestore(data))
    }
    public func purgeAccount() throws {
        try locked {
            if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
        }
    }
}
