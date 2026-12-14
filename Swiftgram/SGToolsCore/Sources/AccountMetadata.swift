import Foundation

/// Local account labels/groups for the Account Manager. Keyed by native
/// account record id; contains no credentials or session material.
public struct ToolsAccountMeta: Codable, Equatable {
    public var label: String = ""
    public var group: String = ""
    public init(label: String = "", group: String = "") { self.label = label; self.group = group }
    fileprivate func validated() throws -> ToolsAccountMeta {
        var copy = self
        copy.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.group = group.trimmingCharacters(in: .whitespacesAndNewlines)
        guard copy.label.utf8.count <= 128, copy.group.utf8.count <= 128 else { throw ToolsStoreError.invalid }
        return copy
    }
}
public final class ToolsAccountMetaStore {
    private struct Snapshot: Codable { var version = 1; var entries: [String: ToolsAccountMeta] }
    private static let lock = NSLock()
    public static let maximumBytes = 256 * 1024
    public static let maximumEntries = 500
    private let file: URL
    public init(directory: URL) { self.file = directory.appendingPathComponent("account-meta.json") }
    private func locked<T>(_ body: () throws -> T) rethrows -> T { Self.lock.lock(); defer { Self.lock.unlock() }; return try body() }
    private func load() throws -> Snapshot {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: file) }
        catch let e as NSError where e.domain == NSCocoaErrorDomain && (e.code == NSFileReadNoSuchFileError || e.code == NSFileNoSuchFileError) { return Snapshot(entries: [:]) }
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Self.maximumBytes + 1) ?? Data()
        guard data.count <= Self.maximumBytes else { throw ToolsStoreError.tooLarge }
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
        guard snapshot.version == 1 else { throw ToolsStoreError.unsupportedVersion }
        guard snapshot.entries.count <= Self.maximumEntries else { throw ToolsStoreError.tooLarge }
        // Canonical keys prevent aliases such as "1" and "01" from
        // collapsing to the same Int64 and trapping in Dictionary.
        for (key, entry) in snapshot.entries {
            guard let id = Int64(key), String(id) == key else { throw ToolsStoreError.invalidSnapshot }
            _ = try entry.validated()
        }
        return snapshot
    }
    private func save(_ snapshot: Snapshot) throws {
        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= Self.maximumBytes else { throw ToolsStoreError.tooLarge }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }
    public func all() throws -> [Int64: ToolsAccountMeta] {
        try locked {
            var result: [Int64: ToolsAccountMeta] = [:]
            for (key, value) in try load().entries {
                guard let id = Int64(key), result[id] == nil else { throw ToolsStoreError.invalidSnapshot }
                result[id] = value
            }
            return result
        }
    }
    public func set(_ meta: ToolsAccountMeta, for accountID: Int64) throws {
        try locked {
            var snapshot = try load()
            let value = try meta.validated()
            if value.label.isEmpty && value.group.isEmpty {
                snapshot.entries.removeValue(forKey: String(accountID))
            } else {
                guard snapshot.entries.count < Self.maximumEntries || snapshot.entries[String(accountID)] != nil else { throw ToolsStoreError.full }
                snapshot.entries[String(accountID)] = value
            }
            try save(snapshot)
        }
    }
    public func remove(accountID: Int64) throws { try set(ToolsAccountMeta(), for: accountID) }
    /// Search/filter helper: matches display name, label or group, diacritic-insensitive.
    public static func matches(query: String, name: String, meta: ToolsAccountMeta?) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return true }
        return [name, meta?.label ?? "", meta?.group ?? ""].contains {
            $0.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}
