import Foundation

/// Group & Channel Manager core (Phase 4). Permission and consent gates are
/// evaluated here before any native call; no member harvesting.
public enum GroupLink: Equatable {
    case username(String)
    case inviteHash(String)
    case invalid
    public static func parse(_ raw: String) -> GroupLink {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("@") {
            let name = String(value.dropFirst())
            return validUsername(name) ? .username(name.lowercased()) : .invalid
        }
        guard let components = URLComponents(string: value),
              let host = components.host?.lowercased(),
              ["t.me", "telegram.me", "telegram.dog"].contains(host) else {
            return validUsername(value) ? .username(value.lowercased()) : .invalid
        }
        let parts = components.path.split(separator: "/").map(String.init)
        guard let first = parts.first else { return .invalid }
        if first.hasPrefix("+") {
            let hash = String(first.dropFirst())
            return hash.count >= 8 && hash.utf8.allSatisfy({ $0.isLetterOrDigit || $0 == 45 || $0 == 95 }) ? .inviteHash(hash) : .invalid
        }
        if first == "joinchat", parts.count > 1 {
            let hash = parts[1]
            return hash.count >= 8 ? .inviteHash(hash) : .invalid
        }
        return validUsername(first) ? .username(first.lowercased()) : .invalid
    }
    private static func validUsername(_ name: String) -> Bool {
        name.count >= 5 && name.count <= 32 &&
        name.utf8.allSatisfy { $0.isLetterOrDigit || $0 == 95 } &&
        !(name.first?.isNumber ?? true)
    }
}
private extension UInt8 {
    var isLetterOrDigit: Bool { (65...90).contains(self) || (97...122).contains(self) || (48...57).contains(self) }
}

public struct GroupPermissions: Codable, Equatable {
    public var isAdmin: Bool = false
    public var canPost: Bool = false
    public var canEdit: Bool = false
    public var canDelete: Bool = false
    public var canInvite: Bool = false
    public var canApproveJoin: Bool = false
    public var canBan: Bool = false
    public var canChangeInfo: Bool = false
    public init() {}
}
public enum GroupAction: String, CaseIterable {
    case viewStats, post, editPost, deletePost, inviteLink, approveJoin, moderate, welcome, changeInfo
    public func isAllowed(by permissions: GroupPermissions) -> Bool {
        switch self {
        case .viewStats: return permissions.isAdmin
        case .post: return permissions.canPost
        case .editPost: return permissions.canEdit
        case .deletePost: return permissions.canDelete
        case .inviteLink: return permissions.canInvite
        case .approveJoin: return permissions.canApproveJoin
        case .moderate: return permissions.canBan
        case .welcome: return permissions.isAdmin && permissions.canPost
        case .changeInfo: return permissions.canChangeInfo
        }
    }
}
public struct GroupRef: Codable, Equatable, Identifiable {
    public let accountID: Int64
    public let peerID: Int64
    public var title: String
    public var username: String?
    public var isChannel: Bool
    public var memberCount: Int?
    public var permissions: GroupPermissions
    public var fetchedAt: Date
    public var id: Int64 { peerID }
    public init(accountID: Int64, peerID: Int64, title: String, username: String? = nil,
                isChannel: Bool, memberCount: Int? = nil, permissions: GroupPermissions = GroupPermissions(),
                fetchedAt: Date = Date()) {
        self.accountID = accountID; self.peerID = peerID; self.title = title; self.username = username
        self.isChannel = isChannel; self.memberCount = memberCount; self.permissions = permissions; self.fetchedAt = fetchedAt
    }
}
public struct GroupAggregateStats: Equatable {
    public let groups: Int
    public let channels: Int
    public let admined: Int
    public let totalMembersKnown: Int
    public let unknownMemberCounts: Int
    public static func from(_ refs: [GroupRef]) -> GroupAggregateStats {
        GroupAggregateStats(
            groups: refs.filter { !$0.isChannel }.count,
            channels: refs.filter { $0.isChannel }.count,
            admined: refs.filter { $0.permissions.isAdmin }.count,
            totalMembersKnown: refs.compactMap(\.memberCount).reduce(0, +),
            unknownMemberCounts: refs.filter { $0.memberCount == nil }.count)
    }
}

/// Per-group local configuration: welcome message and moderation switches.
/// Sending still requires native permission at execution time.
public struct GroupConfig: Codable, Equatable {
    public var welcomeEnabled: Bool = false
    public var welcomeText: String = ""
    public var deleteLinksFromNewMembers: Bool = false
    public var slowModeSeconds: Int = 0
    public init() {}
    public func validated() throws -> GroupConfig {
        guard welcomeText.utf8.count <= 4096, (0...86400).contains(slowModeSeconds),
              !welcomeEnabled || !welcomeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CRMError.invalid }
        return self
    }
    public func welcomeMessage(memberName: String) -> String? {
        guard welcomeEnabled else { return nil }
        return welcomeText.replacingOccurrences(of: "{name}", with: memberName)
    }
}
public final class GroupConfigStore {
    private struct Snapshot: Codable { var version = 1; var accountID: Int64; var configs: [String: GroupConfig] = [:] }
    private static let lock = NSLock()
    public static let maximumBytes = 1024 * 1024
    private let file: URL
    public let accountID: Int64
    public init(directory: URL, accountID: Int64) {
        self.accountID = accountID
        self.file = directory.appendingPathComponent("groups-\(accountID).json")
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
        guard snapshot.accountID == accountID else { throw CRMError.wrongAccount }
        for config in snapshot.configs.values { _ = try config.validated() }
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
    public func config(peerID: Int64) throws -> GroupConfig {
        try locked { try load().configs[String(peerID)] ?? GroupConfig() }
    }
    public func set(_ config: GroupConfig, peerID: Int64) throws {
        try locked {
            var snapshot = try load()
            snapshot.configs[String(peerID)] = try config.validated()
            try save(snapshot)
        }
    }
    public func purgeAccount() throws {
        try locked {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        }
    }
}

/// Join-request and invite policy: explicit consent/request only.
public enum GroupInvitePolicy {
    public static func canInvite(consent: CRMConsent?, at date: Date = Date()) -> Bool {
        consent?.isGranted(at: date) == true
    }
    public enum JoinDecision { case approve, reject, manualReview }
    public static func decideJoinRequest(hasAnsweredQuestions: Bool, accountAgeDays: Int?,
                                         isBot: Bool, autoApproveEnabled: Bool) -> JoinDecision {
        if isBot { return .manualReview }
        guard autoApproveEnabled else { return .manualReview }
        guard hasAnsweredQuestions else { return .manualReview }
        if let accountAgeDays, accountAgeDays < 1 { return .manualReview }
        return .approve
    }
}
