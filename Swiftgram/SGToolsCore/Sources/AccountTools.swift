import Foundation

public enum ToolsProxyImportError: Error, Equatable { case tooLarge, invalidEncoding, invalidRecord, multipleRecords }

/// One user-selected, credential-free SOCKS5 endpoint. No activation or network access.
public struct ToolsProxyEndpoint: Equatable {
    public let host: String
    public let port: Int32
    public static let maximumBytes = 4096

    public static func parse(_ data: Data) throws -> ToolsProxyEndpoint {
        guard data.count <= maximumBytes else { throw ToolsProxyImportError.tooLarge }
        guard var text = String(data: data, encoding: .utf8) else { throw ToolsProxyImportError.invalidEncoding }
        if text.hasPrefix("\u{feff}") { text.removeFirst() }
        var rows = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if rows.first?.lowercased() == "host,port" { rows.removeFirst() }
        guard !rows.isEmpty else { throw ToolsProxyImportError.invalidRecord }
        guard rows.count == 1 else { throw ToolsProxyImportError.multipleRecords }
        var row = rows[0]
        if row.lowercased().hasPrefix("socks5://") { row = String(row.dropFirst(9)) }
        let separator: Character = row.contains(",") ? "," : ":"
        let fields = row.split(separator: separator, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard fields.count == 2 else { throw ToolsProxyImportError.invalidRecord }
        let host = fields[0].lowercased(), portText = fields[1]
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        let asciiLetter: (UInt8) -> Bool = { (97...122).contains($0) }
        let digit: (UInt8) -> Bool = { (48...57).contains($0) }
        guard !host.isEmpty, host.utf8.count <= 253, !parts.isEmpty,
              parts.allSatisfy({ part in
                  !part.isEmpty && part.utf8.count <= 63 && part.first != "-" && part.last != "-" && part.utf8.allSatisfy { asciiLetter($0) || digit($0) || $0 == 45 }
              }), !portText.isEmpty, portText.utf8.allSatisfy(digit),
              let port = Int32(portText), (1...65535).contains(port) else { throw ToolsProxyImportError.invalidRecord }
        if host.utf8.allSatisfy({ digit($0) || $0 == 46 }) {
            guard parts.count == 4, parts.allSatisfy({ part in
                (part.count == 1 || part.first != "0") && UInt8(part) != nil
            }) else { throw ToolsProxyImportError.invalidRecord }
        }
        return ToolsProxyEndpoint(host: host, port: port)
    }
}

/// Preserve native order, remove duplicate records, put the current account first.
public enum ToolsAccountRoster {
    public static func orderedIDs(_ ids: [Int64], current: Int64?) -> [Int64] {
        var seen = Set<Int64>()
        var result = ids.filter { seen.insert($0).inserted }
        if let current, let index = result.firstIndex(of: current) {
            result.remove(at: index)
            result.insert(current, at: 0)
        }
        return result
    }
    public static func canSwitch(to id: Int64, current: Int64?, available: [Int64], enabled: Bool) -> Bool {
        enabled && current != nil && current != id && available.contains(id)
    }
}

/// Bulk proxy import (Phase 2). Preview only: parsing never activates a proxy,
/// never touches the network, and redacts credentials in every display string.
/// Saving goes through the native shared proxy settings (global scope; the
/// engine has no verified per-account proxy), without changing enabled/active.
public enum ToolsProxyKind: String, Codable { case socks5, mtproto }
public struct ToolsProxyProfile: Equatable {
    public let kind: ToolsProxyKind
    public let host: String
    public let port: Int32
    public let username: String?
    public let password: String?
    public let secretHex: String?
    public let group: String
    public var secretData: Data? {
        guard let secretHex, secretHex.count % 2 == 0 else { return nil }
        var data = Data(); data.reserveCapacity(secretHex.count / 2)
        var index = secretHex.startIndex
        while index < secretHex.endIndex {
            let next = secretHex.index(index, offsetBy: 2)
            guard let byte = UInt8(secretHex[index..<next], radix: 16) else { return nil }
            data.append(byte); index = next
        }
        return data
    }
    /// Safe for UI/logs: never contains password or secret.
    public var redactedDescription: String {
        let auth = username == nil ? "" : " (có xác thực)"
        let grp = group.isEmpty ? "" : " · \(group)"
        return "\(kind.rawValue)://\(host):\(port)\(auth)\(grp)"
    }
    public var dedupeKey: String { "\(kind.rawValue)|\(host)|\(port)|\(username ?? "")|\(secretHex ?? "")" }
}
public enum ToolsProxyBulk {
    public static let maximumBytes = 256 * 1024
    public static let maximumRows = 500
    public struct Preview {
        public let profiles: [ToolsProxyProfile]
        public let duplicateRows: [Int]
        public let invalidRows: [Int]
    }
    private static func validHost(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !host.isEmpty, host.utf8.count <= 253, !parts.isEmpty else { return false }
        let ok: (UInt8) -> Bool = { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        guard parts.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 63 && $0.first != "-" && $0.last != "-" && $0.utf8.allSatisfy(ok) }) else { return false }
        if host.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }) {
            return parts.count == 4 && parts.allSatisfy { ($0.count == 1 || $0.first != "0") && UInt8($0) != nil }
        }
        return true
    }
    private static func make(kind: ToolsProxyKind, host rawHost: String, port rawPort: String, username: String?, password: String?, secret: String?, group: String) -> ToolsProxyProfile? {
        let host = rawHost.trimmingCharacters(in: .whitespaces).lowercased()
        let portText = rawPort.trimmingCharacters(in: .whitespaces)
        guard validHost(host), !portText.isEmpty, portText.utf8.allSatisfy({ (48...57).contains($0) }),
              let port = Int32(portText), (1...65535).contains(port),
              (username?.utf8.count ?? 0) <= 128, (password?.utf8.count ?? 0) <= 256,
              group.utf8.count <= 64 else { return nil }
        switch kind {
        case .socks5:
            guard secret == nil else { return nil }
            return ToolsProxyProfile(kind: kind, host: host, port: port, username: username, password: password, secretHex: nil, group: group)
        case .mtproto:
            guard let secret, !secret.isEmpty, secret.count % 2 == 0, secret.count <= 512,
                  secret.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0) }) else { return nil }
            return ToolsProxyProfile(kind: kind, host: host, port: port, username: nil, password: nil, secretHex: secret.lowercased(), group: group)
        }
    }
    private static func parseLine(_ raw: String) -> ToolsProxyProfile? {
        let line = raw.trimmingCharacters(in: .whitespaces)
        let lower = line.lowercased()
        if lower.hasPrefix("tg://proxy?") || lower.hasPrefix("https://t.me/proxy?") {
            guard let components = URLComponents(string: line) else { return nil }
            let items = Dictionary(components.queryItems?.compactMap { item in item.value.map { (item.name.lowercased(), $0) } } ?? [], uniquingKeysWith: { first, _ in first })
            guard let server = items["server"], let port = items["port"], let secret = items["secret"] else { return nil }
            return make(kind: .mtproto, host: server, port: port, username: nil, password: nil, secret: secret, group: "")
        }
        if lower.hasPrefix("socks5://") || lower.hasPrefix("mtproto://") {
            let kind: ToolsProxyKind = lower.hasPrefix("socks5://") ? .socks5 : .mtproto
            guard let components = URLComponents(string: line), let host = components.host, let port = components.port else { return nil }
            let secret = components.queryItems?.first(where: { $0.name.lowercased() == "secret" })?.value
            return make(kind: kind, host: host, port: String(port), username: components.user, password: components.password, secret: secret, group: "")
        }
        if line.contains(",") {
            let fields = line.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            // host,port[,username,password[,group]] or host,port,mtproto,secret[,group]
            if fields.count >= 4, fields[2].lowercased() == "mtproto" {
                return make(kind: .mtproto, host: fields[0], port: fields[1], username: nil, password: nil, secret: fields[3], group: fields.count > 4 ? fields[4] : "")
            }
            guard (2...5).contains(fields.count) else { return nil }
            return make(kind: .socks5, host: fields[0], port: fields[1],
                        username: fields.count > 2 && !fields[2].isEmpty ? fields[2] : nil,
                        password: fields.count > 3 && !fields[3].isEmpty ? fields[3] : nil,
                        secret: nil, group: fields.count > 4 ? fields[4] : "")
        }
        let fields = line.split(separator: ":", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        // host:port or host:port:username:password
        guard fields.count == 2 || fields.count == 4 else { return nil }
        return make(kind: .socks5, host: fields[0], port: fields[1],
                    username: fields.count == 4 ? fields[2] : nil,
                    password: fields.count == 4 ? fields[3] : nil, secret: nil, group: "")
    }
    public static func preview(_ data: Data, existingKeys: Set<String> = []) throws -> Preview {
        guard data.count <= maximumBytes else { throw ToolsProxyImportError.tooLarge }
        guard var text = String(data: data, encoding: .utf8) else { throw ToolsProxyImportError.invalidEncoding }
        if text.hasPrefix("\u{feff}") { text.removeFirst() }
        var profiles: [ToolsProxyProfile] = [], duplicates: [Int] = [], invalid: [Int] = []
        var seen = existingKeys
        var rowNumber = 0
        for rawLine in text.split(whereSeparator: \.isNewline) {
            rowNumber += 1
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let header = line.lowercased().replacingOccurrences(of: " ", with: "")
            if header == "host,port" || header == "host,port,username,password" || header == "host,port,username,password,group" || header == "host,port,type,secret,group" { continue }
            guard rowNumber <= maximumRows + 1 else { throw ToolsProxyImportError.tooLarge }
            guard let profile = parseLine(line) else { invalid.append(rowNumber); continue }
            if seen.contains(profile.dedupeKey) { duplicates.append(rowNumber); continue }
            seen.insert(profile.dedupeKey)
            profiles.append(profile)
        }
        return Preview(profiles: profiles, duplicateRows: duplicates, invalidRows: invalid)
    }
}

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
        for entry in snapshot.entries.values { _ = try entry.validated() }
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
        try locked { Dictionary(uniqueKeysWithValues: try load().entries.compactMap { key, value in Int64(key).map { ($0, value) } }) }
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
