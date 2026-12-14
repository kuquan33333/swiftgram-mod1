import Foundation

/// Feature flags persistence + account lifecycle (SEC-01, ACC-01).
public final class ToolsFlagsStore {
    private struct Snapshot: Codable {
        var version = 1
        var masterEnabled: Bool = false
        var enabledModules: [String] = []
    }
    private static let lock = NSLock()
    private let file: URL
    public init(directory: URL) {
        self.file = directory.appendingPathComponent("flags.json")
    }
    private func locked<T>(_ body: () throws -> T) rethrows -> T { Self.lock.lock(); defer { Self.lock.unlock() }; return try body() }
    private func load() throws -> Snapshot {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: file) }
        catch let e as NSError where e.domain == NSCocoaErrorDomain && (e.code == NSFileReadNoSuchFileError || e.code == NSFileNoSuchFileError) {
            return Snapshot()
        }
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 65537) ?? Data()
        guard data.count <= 65536 else { throw CRMError.tooLarge }
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
        guard snapshot.version == 1 else { throw CRMError.unsupportedVersion }
        return snapshot
    }
    public func flags() throws -> ToolsFeatureFlags {
        try locked {
            let snapshot = try load()
            return ToolsFeatureFlags(masterEnabled: snapshot.masterEnabled,
                                     enabledModules: Set(snapshot.enabledModules.compactMap(ToolsModule.init(rawValue:))))
        }
    }
    public func save(_ flags: ToolsFeatureFlags) throws {
        try locked {
            let snapshot = Snapshot(masterEnabled: flags.masterEnabled,
                                    enabledModules: flags.enabledModules.map(\.rawValue).sorted())
            let data = try JSONEncoder().encode(snapshot)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            #if os(iOS)
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            #else
            try data.write(to: file, options: .atomic)
            #endif
        }
    }
    /// Emergency stop: master off immediately, module choices preserved.
    public func killSwitch() throws {
        var flags = try flags()
        flags.killSwitch()
        try save(flags)
    }
    public func isEnabled(_ module: ToolsModule) -> Bool {
        (try? flags())?.isEnabled(module) ?? false
    }
}

/// Purges every Business Suite store for one account. Native Telegram data
/// is never touched. Used on logout/account removal and manual erase.
public enum AccountLifecycle {
    public struct Directories {
        public var ledger: URL
        public var crm: URL
        public var inbox: URL
        public var content: URL
        public var automation: URL
        public var groups: URL
        public var aiUsage: URL
        public var media: URL?
        public var metadata: URL?
        public init(ledger: URL, crm: URL, inbox: URL, content: URL, automation: URL, groups: URL, aiUsage: URL, media: URL? = nil, metadata: URL? = nil) {
            self.ledger = ledger; self.crm = crm; self.inbox = inbox; self.content = content
            self.automation = automation; self.groups = groups; self.aiUsage = aiUsage; self.media = media; self.metadata = metadata
        }
    }
    /// After the execution owner has stopped, record uncertainty and stop
    /// pending jobs. Explicit data purge is a separate operation.
    @discardableResult
    public static func prepareLogout(accountID: Int64, directories: Directories) throws -> Int {
        try ToolsLedger(directory: directories.ledger, accountID: accountID).quiesceAccount()
    }
    public struct PurgeFailure: Error, Equatable {
        public let stores: [String]
    }

    /// Explicit erase is best effort across independent stores. A failure
    /// must not prevent clearing other local data. No raw errors or secrets
    /// are included in the report. This operation is not a transaction.
    public static func purge(accountID: Int64, directories: Directories) throws {
        var failures: [String] = []
        func attempt(_ name: String, _ operation: () throws -> Void) {
            do { try operation() } catch { failures.append(name) }
        }
        attempt("ledger") { try ToolsLedger(directory: directories.ledger, accountID: accountID).purgeAccount() }
        attempt("crm") { try CRMStore(directory: directories.crm, accountID: accountID).purgeAccount() }
        attempt("inbox") { try InboxStore(directory: directories.inbox, accountID: accountID).purgeAccount() }
        attempt("content") { try ContentStore(directory: directories.content, accountID: accountID).purgeAccount() }
        attempt("automation") { try AutomationStore(directory: directories.automation, accountID: accountID).purgeAccount() }
        attempt("takeover") { try TakeoverStore(directory: directories.automation, accountID: accountID).purgeAccount() }
        attempt("story") { try StoryPlanStore(directory: directories.content, accountID: accountID).purgeAccount() }
        if let metadata = directories.metadata {
            attempt("metadata") { try ToolsAccountMetaStore(directory: metadata).remove(accountID: accountID) }
        }
        attempt("groups") { try GroupConfigStore(directory: directories.groups, accountID: accountID).purgeAccount() }
        if let media = directories.media {
            attempt("media") { try AccountMediaLibrary(base: media, accountID: accountID).purge() }
        }
        attempt("aiUsage") {
            let usage = directories.aiUsage.appendingPathComponent("ai-usage-\(accountID).json")
            do { try FileManager.default.removeItem(at: usage) }
            catch let error as NSError where error.domain == NSCocoaErrorDomain &&
                (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError) { }
        }
        if !failures.isEmpty { throw PurgeFailure(stores: failures) }
    }
}

/// Backup import preview (ACC-02). Lists entries without extracting to disk
/// or importing credentials. Native Swiftgram backup restore stays in the
/// official backup screen; Session/TData remains unsupported.
public struct BackupPreview: Equatable {
    public let entries: [String]
    public let totalBytes: Int
    public let looksLikeNativeBackup: Bool
    public static func preview(zip data: Data) throws -> BackupPreview {
        let files = try CRMZip.read(data)
        let names = files.keys.sorted()
        let native = names.contains { $0.lowercased().contains("account") || $0.lowercased().contains("postbox") || $0.lowercased().contains("backup") }
        return BackupPreview(entries: names,
                             totalBytes: files.values.reduce(0) { $0 + $1.count },
                             looksLikeNativeBackup: native)
    }
}

/// Account invalidation gate: after invalidate, no new work for that
/// account; other accounts unaffected. Idempotent.
public final class AccountGate {
    private var invalidated: Set<Int64> = []
    private let lock = NSLock()
    public init() {}
    public func invalidate(accountID: Int64) { lock.lock(); invalidated.insert(accountID); lock.unlock() }
    public func reactivate(accountID: Int64) { lock.lock(); invalidated.remove(accountID); lock.unlock() }
    public func allows(accountID: Int64) -> Bool { lock.lock(); defer { lock.unlock() }; return !invalidated.contains(accountID) }

    /// For short, synchronous local store operations only. No networking,
    /// UI calls or recursive gate access inside the closure. Invalidation
    /// waits for any admitted local write before allowing erase to proceed.
    public func withLocalAccess<T>(accountID: Int64, _ operation: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        guard !invalidated.contains(accountID) else { throw ToolsBlock.inactive }
        return try operation()
    }
}
