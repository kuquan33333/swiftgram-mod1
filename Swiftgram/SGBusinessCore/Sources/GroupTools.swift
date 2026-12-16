import Foundation

/// Khả năng nhóm theo nền tảng. Hiện rõ giới hạn, không hứa quét thành viên ẩn.
public struct SGGroupCapabilities: Sendable, Equatable {
    public var scanByLink: Bool
    public var scanJoinedGroups: Bool
    public var listMembers: Bool
    public var inviteMembers: Bool
    public var note: String
    public static func forPlatform(_ platform: SGPlatform) -> SGGroupCapabilities {
        switch platform {
        case .zalo:
            return .init(scanByLink: true, scanJoinedGroups: true, listMembers: true, inviteMembers: true,
                         note: "Zalo Web không chính thức: chỉ thấy thành viên hiển thị, mời hàng loạt có rủi ro hạn chế nick.")
        case .telegram:
            return .init(scanByLink: true, scanJoinedGroups: true, listMembers: true, inviteMembers: true,
                         note: "Telegram: chỉ nhóm công khai hoặc nick đã tham gia; tôn trọng quyền riêng tư và giới hạn nền tảng.")
        case .facebookPage:
            return .init(scanByLink: false, scanJoinedGroups: false, listMembers: false, inviteMembers: false,
                         note: "Fanpage chính thức không hỗ trợ quét/mời thành viên nhóm.")
        case .facebookPersonal:
            return .init(scanByLink: false, scanJoinedGroups: false, listMembers: false, inviteMembers: false,
                         note: "Facebook cá nhân chưa bật: rủi ro checkpoint/khoá, không dùng làm nền thương mại.")
        }
    }
}

public struct SGGroupMember: Codable, Sendable, Equatable, Identifiable {
    public var id: String { remoteUserID }
    public var remoteUserID: String
    public var displayName: String
    public var isAlreadyMemberOfTarget: Bool
    public var customerID: UUID?
    public init(remoteUserID: String, displayName: String, isAlreadyMemberOfTarget: Bool = false, customerID: UUID? = nil) {
        self.remoteUserID = remoteUserID; self.displayName = displayName
        self.isAlreadyMemberOfTarget = isAlreadyMemberOfTarget; self.customerID = customerID
    }
}

public struct SGGroupInvitePlan: Sendable, Equatable {
    public var eligible: [SGGroupMember]
    public var skippedAlreadyMember: Int
    public var skippedNoConsent: Int
    public var skippedOverDailyCap: Int
}

/// Lập kế hoạch mời an toàn: loại trùng, đã là thành viên, chưa đồng ý, vượt trần ngày.
public enum SGGroupInvitePlanner {
    public static func plan(
        members: [SGGroupMember],
        consentGrantedCustomerIDs: Set<UUID>,
        dailyCap: Int,
        invitedToday: Int
    ) -> SGGroupInvitePlan {
        var seen = Set<String>(); var eligible: [SGGroupMember] = []
        var already = 0, noConsent = 0, overCap = 0
        let remaining = max(0, dailyCap - max(0, invitedToday))
        for member in members {
            guard seen.insert(member.remoteUserID).inserted else { continue }
            if member.isAlreadyMemberOfTarget { already += 1; continue }
            guard let customerID = member.customerID, consentGrantedCustomerIDs.contains(customerID) else {
                noConsent += 1; continue
            }
            if eligible.count >= remaining { overCap += 1; continue }
            eligible.append(member)
        }
        return .init(eligible: eligible, skippedAlreadyMember: already,
                     skippedNoConsent: noConsent, skippedOverDailyCap: overCap)
    }

    /// Chuẩn hoá link nhóm, chỉ nhận https đúng miền nền tảng.
    public static func validatedGroupLink(_ raw: String, platform: SGPlatform) -> URL? {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https", let host = url.host?.lowercased() else { return nil }
        switch platform {
        case .zalo: return host.hasSuffix("zalo.me") ? url : nil
        case .telegram: return (host == "t.me" || host.hasSuffix("telegram.me")) ? url : nil
        case .facebookPage, .facebookPersonal: return nil
        }
    }
}
