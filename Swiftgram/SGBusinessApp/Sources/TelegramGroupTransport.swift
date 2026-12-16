import Foundation
import SGBusinessCore

/// Transport nhóm Telegram qua engine gốc.
///
/// Module Business không import TelegramCore: tầng TelegramUI đăng ký
/// một `SGTelegramGroupEngine` bọc API engine đã xác minh trên nhánh
/// đích `swiftgram-muse` (đọc trực tiếp 16/12/2026, xem
/// docs/swiftgram-muse/23-telegram-group-transport.md):
/// `engine.peers.getChatListPeers`, `channelMembers`,
/// `searchGroupMembers`, `resolvePeerByName`, `joinLinkInformation`,
/// `addGroupMember`, `addChannelMember`.
///
/// Quy ước định danh khớp sender/đồng bộ nick:
/// - `accountID` là `String(context.account.id.int64)`.
/// - peerID là `peer.id.toInt64()` (đã đóng gói namespace), phía
///   TelegramUI khôi phục bằng `PeerId(peerID)`. ID nhóm đích và ID
///   thành viên trong UI/planner/runner đều là chuỗi số này.
///
/// Consent/trần ngày KHÔNG nằm ở transport: planner kẹp consent
/// `.groupInvite` + trần cứng 50/nick/ngày + `invitedToday` bền vững,
/// runner mời từng người một giãn cách 5 giây và dừng khi lỗi. File
/// này chỉ thêm trần quét và chặn mời trùng/không hợp lệ ở tầng gọi
/// engine để không đường nào vòng qua được runner mà mời ồ ạt.

/// Link nhóm Telegram đã phân loại. Quét link chỉ đọc: link mời
/// (`+hash`/`joinchat/hash`) chỉ lấy thông tin xem trước, tuyệt đối
/// không tự tham gia nhóm.
public enum SGTelegramGroupLink: Equatable, Sendable {
    /// Nhóm/kênh công khai theo username (`t.me/<username>`).
    case username(String)
    /// Link mời riêng (`t.me/+<hash>`, `t.me/joinchat/<hash>`).
    case inviteHash(String)

    /// Username hệ thống của Telegram, không phải nhóm: quét các
    /// đường này là quét nhầm tính năng khác của t.me.
    private static let reservedUsernames: Set<String> = [
        "joinchat", "addstickers", "addemoji", "addtheme", "share",
        "proxy", "socks", "setlanguage", "iv", "login", "confirmphone",
        "addlist", "boost", "giftcode", "premium", "business",
    ]

    public static func parse(_ url: URL) -> SGTelegramGroupLink? {
        guard url.scheme == "https", url.user == nil, url.password == nil,
              let host = url.host?.lowercased(),
              host == "t.me" || host == "telegram.me"
                || host.hasSuffix(".telegram.me")
        else { return nil }
        // Bỏ đoạn rỗng; link tin nhắn t.me/<username>/<id> có 2 đoạn
        // không phải link nhóm nên bị loại ở các nhánh dưới.
        let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard let first = parts.first else { return nil }
        if first.hasPrefix("+") {
            guard parts.count == 1 else { return nil }
            let hash = String(first.dropFirst())
            return isValidInviteHash(hash) ? .inviteHash(hash) : nil
        }
        if first.lowercased() == "joinchat" {
            guard parts.count == 2, isValidInviteHash(parts[1]) else { return nil }
            return .inviteHash(parts[1])
        }
        guard parts.count == 1, isValidUsername(first),
              !reservedUsernames.contains(first.lowercased())
        else { return nil }
        return .username(first)
    }

    private static func isValidUsername(_ value: String) -> Bool {
        // Username Telegram: chữ/số/gạch dưới, bắt đầu bằng chữ.
        // Nới lỏng độ dài tối thiểu để không loại username ngắn cũ.
        guard (3...32).contains(value.count),
              let first = value.first, first.isLetter, first.isASCII
        else { return false }
        return value.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_")
        }
    }

    private static func isValidInviteHash(_ value: String) -> Bool {
        guard (8...64).contains(value.count) else { return false }
        return value.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-")
        }
    }
}

/// Ảnh chụp nhóm/thành viên trung lập từ engine gốc.
public struct SGTelegramGroupSnapshot: Equatable, Sendable {
    public var peerID: Int64
    public var name: String
    public var totalMember: Int?
    public var hasMoreMember: Bool
    public init(peerID: Int64, name: String, totalMember: Int? = nil,
                hasMoreMember: Bool = false) {
        self.peerID = peerID; self.name = name
        self.totalMember = totalMember; self.hasMoreMember = hasMoreMember
    }
}

public struct SGTelegramGroupMemberSnapshot: Equatable, Sendable {
    public var peerID: Int64
    public var displayName: String
    public init(peerID: Int64, displayName: String) {
        self.peerID = peerID; self.displayName = displayName
    }
}

public struct SGTelegramGroupScanSnapshot: Equatable, Sendable {
    public var group: SGTelegramGroupSnapshot
    public var members: [SGTelegramGroupMemberSnapshot]
    public init(group: SGTelegramGroupSnapshot,
                members: [SGTelegramGroupMemberSnapshot]) {
        self.group = group; self.members = members
    }
}

/// Điểm nối duy nhất sang engine Telegram gốc cho việc nhóm.
/// Tầng TelegramUI triển khai; mọi lỗi ném `SGGroupTransportError`:
/// `notConnected` khi nick chưa sẵn sàng (chắc chắn chưa chạy),
/// `rejected` khi nền tảng từ chối rõ ràng (kể cả flood-wait),
/// `ambiguous` khi không rõ kết quả (timeout...) — runner dừng ngay
/// ở cả ba trường hợp, không tự thử lại.
public protocol SGTelegramGroupEngine: Sendable {
    /// Nhóm (legacy group + supergroup) nick đã tham gia, chỉ đọc.
    func joinedGroups(accountID: String, limit: Int) async throws
        -> [SGTelegramGroupSnapshot]
    /// Thành viên hiển thị của một nhóm, tối đa `limit`, chỉ đọc.
    func groupMembers(accountID: String, peerID: Int64, limit: Int)
        async throws -> SGTelegramGroupScanSnapshot
    /// Quét từ link đã phân loại, chỉ đọc, không tham gia nhóm.
    func groupByLink(accountID: String, link: SGTelegramGroupLink,
                     limit: Int) async throws -> SGTelegramGroupScanSnapshot
    /// Mời ĐÚNG một người vào nhóm đích. Thành công khi engine xác
    /// nhận; mọi trường hợp còn lại ném lỗi phân loại như trên.
    func invite(accountID: String, targetPeerID: Int64,
                memberPeerID: Int64) async throws
}

/// Adapter `SGGroupTransport` cho một nick Telegram.
public struct SGTelegramGroupTransport: SGGroupTransport {
    /// Trần quét mỗi lượt: đủ cho CRM, không biến nút quét thành
    /// vòng lặp phân trang vô hạn trên nhóm trăm nghìn thành viên.
    public static let maxJoinedGroups = 500
    public static let maxMembersPerScan = 200

    public let accountID: String
    private let engine: any SGTelegramGroupEngine

    public init(accountID: String, engine: any SGTelegramGroupEngine) {
        self.accountID = accountID
        self.engine = engine
    }

    public func scanJoinedGroups() async throws -> [SGGroupSummary] {
        let groups = try await engine.joinedGroups(
            accountID: accountID, limit: Self.maxJoinedGroups)
        var seen = Set<Int64>()
        return groups.prefix(Self.maxJoinedGroups).compactMap { group in
            guard group.peerID != 0, seen.insert(group.peerID).inserted
            else { return nil }
            return SGGroupSummary(
                groupID: String(group.peerID),
                name: group.name.isEmpty ? "Nhóm Telegram" : group.name,
                totalMember: group.totalMember,
                hasMoreMember: group.hasMoreMember)
        }
    }

    public func scanMembersByLink(_ link: URL) async throws -> SGGroupScanResult {
        guard let parsed = SGTelegramGroupLink.parse(link) else {
            throw SGGroupTransportError.rejected("invalid-telegram-group-link")
        }
        let snapshot = try await engine.groupByLink(
            accountID: accountID, link: parsed, limit: Self.maxMembersPerScan)
        return Self.scanResult(from: snapshot)
    }

    public func scanGroupMembers(groupID: String) async throws -> SGGroupScanResult {
        guard let peerID = Self.peerID(from: groupID) else {
            throw SGGroupTransportError.rejected("invalid-telegram-group-id")
        }
        let snapshot = try await engine.groupMembers(
            accountID: accountID, peerID: peerID, limit: Self.maxMembersPerScan)
        return Self.scanResult(from: snapshot)
    }

    /// Mời tuần tự từng người, dừng ở lỗi đầu tiên. Đường chính là
    /// runner (một người/lượt, giãn cách, consent/trần đã kẹp ở
    /// planner); gọi thẳng nhiều người vẫn không song song và không
    /// tiếp tục sau khi nền tảng từ chối/không rõ kết quả.
    public func invite(memberIDs: [String], toGroupID groupID: String)
        async throws -> SGGroupInviteOutcome {
        guard let targetPeerID = Self.peerID(from: groupID) else {
            throw SGGroupTransportError.rejected("invalid-telegram-group-id")
        }
        var invited: [String] = []
        var failed: [String] = []
        var seen = Set<Int64>()
        for rawID in memberIDs {
            guard let memberPeerID = Self.peerID(from: rawID),
                  memberPeerID != targetPeerID else {
                failed.append(rawID)
                continue
            }
            guard seen.insert(memberPeerID).inserted else {
                failed.append(rawID)
                continue
            }
            do {
                try await engine.invite(
                    accountID: accountID, targetPeerID: targetPeerID,
                    memberPeerID: memberPeerID)
                invited.append(rawID)
            } catch let error as SGGroupTransportError {
                switch error {
                case .rejected:
                    // Người này bị từ chối rõ ràng: ghi failed và dừng,
                    // không mời tiếp khi nền tảng đã chặn (flood/privacy).
                    failed.append(rawID)
                    return SGGroupInviteOutcome(
                        invitedMemberIDs: invited, failedMemberIDs: failed)
                case .notConnected, .ambiguous:
                    // Chưa rõ/chưa chạy: ném lên để runner ghi unknown
                    // hoặc not-connected và dừng, không tự mời lại.
                    throw error
                }
            }
        }
        return SGGroupInviteOutcome(
            invitedMemberIDs: invited, failedMemberIDs: failed)
    }

    private static func peerID(from raw: String) -> Int64? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int64(trimmed), value != 0 else { return nil }
        return value
    }

    private static func scanResult(
        from snapshot: SGTelegramGroupScanSnapshot
    ) -> SGGroupScanResult {
        var seen = Set<Int64>()
        let members = snapshot.members.prefix(maxMembersPerScan).compactMap {
            member -> SGGroupMember? in
            guard member.peerID != 0, seen.insert(member.peerID).inserted
            else { return nil }
            return SGGroupMember(
                remoteUserID: String(member.peerID),
                displayName: member.displayName.isEmpty
                    ? "Thành viên Telegram" : member.displayName)
        }
        let group = snapshot.group
        return SGGroupScanResult(
            group: SGGroupSummary(
                // Link mời chưa tham gia không có peerID thật: để rỗng
                // thay vì bịa ID, UI không dùng nó làm nhóm đích được.
                groupID: group.peerID == 0 ? "" : String(group.peerID),
                name: group.name.isEmpty ? "Nhóm Telegram" : group.name,
                totalMember: group.totalMember,
                hasMoreMember: group.hasMoreMember
                    || snapshot.members.count > maxMembersPerScan),
            members: members)
    }
}

extension SGBusinessApp {
    /// Tầng TelegramUI đăng ký engine nhóm lúc khởi tạo root
    /// controller, huỷ đăng ký (nil) khi huỷ context — cùng vòng đời
    /// với sender Telegram.
    public func registerTelegramGroupEngine(
        _ engine: (any SGTelegramGroupEngine)?
    ) {
        telegramRuntime.setGroupEngine(engine)
    }

    public func unregisterTelegramGroupEngine(
        ifCurrent engine: any SGTelegramGroupEngine
    ) {
        telegramRuntime.clearGroupEngine(ifIdenticalTo: engine)
    }

    public var hasTelegramGroupEngine: Bool {
        telegramRuntime.groupEngine != nil
    }

    /// Transport nhóm Telegram của một nick: chỉ khi nick đang
    /// active và engine gốc đã đăng ký. Chưa đủ thì nil để UI báo
    /// rõ chưa nối, không giả vờ quét/mời được.
    func telegramGroupTransport(
        for account: SGBusinessAccount
    ) -> (any SGGroupTransport)? {
        guard account.key.platform == .telegram, account.state == .active,
              let engine = telegramRuntime.groupEngine else { return nil }
        return SGTelegramGroupTransport(
            accountID: account.key.localAccountID, engine: engine)
    }
}
