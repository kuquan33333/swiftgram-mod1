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
    public internal(set) var revision = 0
    public let createdAt: Date
    public internal(set) var updatedAt: Date
    public init(id: UUID = UUID(), accountID: Int64, name: String, now: Date = Date()) {
        self.id = id; self.accountID = accountID; self.name = name; self.createdAt = now; self.updatedAt = now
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
    public func insert(_ customers: [CRMCustomer]) throws {
        try locked {
            var snapshot = try load()
            guard customers.count <= Self.maximumCustomers - snapshot.customers.count else { throw CRMError.tooLarge }
            guard customers.allSatisfy({ $0.revision == 0 }) else { throw CRMError.invalid }
            snapshot.customers += try customers.map { try $0.validated() }
            try save(snapshot)
        }
    }
    /// Confirm a reviewed offline CSV batch against the latest snapshot, atomically.
    /// A duplicate introduced after preview rejects the entire batch; never merge or grant consent.
    public func insertImported(_ customers: [CRMCustomer]) throws {
        try locked {
            var snapshot = try load()
            guard customers.count <= Self.maximumCustomers - snapshot.customers.count else { throw CRMError.tooLarge }
            guard customers.allSatisfy({ $0.accountID == accountID }) else { throw CRMError.wrongAccount }
            for customer in customers {
                guard customer.revision == 0, customer.source == "csv", customer.peerID == nil, customer.consent.isEmpty else { throw CRMError.invalid }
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
