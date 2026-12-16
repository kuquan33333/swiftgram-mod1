import Foundation

/// Khả năng nhóm theo nền tảng. Hiện rõ giới hạn, không hứa quét thành viên ẩn.
/// `transportImplemented` chỉ nói code transport đã viết + có mock test;
/// chưa phải bằng chứng chạy thật trên iPhone/tài khoản thật.
public struct SGGroupCapabilities: Sendable, Equatable {
    public var scanByLink: Bool
    public var scanJoinedGroups: Bool
    public var listMembers: Bool
    public var inviteMembers: Bool
    public var transportImplemented: Bool
    public var note: String
    public static func forPlatform(_ platform: SGPlatform) -> SGGroupCapabilities {
        switch platform {
        case .zalo:
            return .init(scanByLink: true, scanJoinedGroups: true, listMembers: true, inviteMembers: true,
                         transportImplemented: true,
                         note: "Zalo Web không chính thức: chỉ thấy thành viên hiển thị, mời hàng loạt có rủi ro hạn chế nick. Transport đã code theo zca-js, chưa kiểm chứng trên iPhone.")
        case .telegram:
            return .init(scanByLink: true, scanJoinedGroups: true, listMembers: true, inviteMembers: true,
                         transportImplemented: true,
                         note: "Telegram: chỉ nhóm công khai hoặc nick đã tham gia, quét tối đa 200 thành viên hiển thị/lượt, link mời chỉ xem trước không tự tham gia. Transport đã code theo API engine gốc, chưa kiểm chứng trên iPhone.")
        case .facebookPage:
            return .init(scanByLink: false, scanJoinedGroups: false, listMembers: false, inviteMembers: false,
                         transportImplemented: false,
                         note: "Fanpage chính thức không hỗ trợ quét/mời thành viên nhóm.")
        case .facebookPersonal:
            return .init(scanByLink: false, scanJoinedGroups: false, listMembers: false, inviteMembers: false,
                         transportImplemented: false,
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

/// Tóm tắt một nhóm quét được. `totalMember` là số nền tảng báo;
/// `members` trong kết quả quét có thể ít hơn (chỉ thành viên hiển thị,
/// phân trang) — UI phải hiện cả hai, không hứa đủ.
public struct SGGroupSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String { groupID }
    public var groupID: String
    public var name: String
    public var totalMember: Int?
    public var hasMoreMember: Bool
    public init(groupID: String, name: String, totalMember: Int? = nil, hasMoreMember: Bool = false) {
        self.groupID = groupID; self.name = name
        self.totalMember = totalMember; self.hasMoreMember = hasMoreMember
    }
}

public struct SGGroupScanResult: Sendable, Equatable {
    public var group: SGGroupSummary
    public var members: [SGGroupMember]
    public init(group: SGGroupSummary, members: [SGGroupMember]) {
        self.group = group; self.members = members
    }
}

/// Kết quả mời một lượt: ID server báo lỗi nằm ở `failedMemberIDs`,
/// không suy đoán thành công khi server không xác nhận.
public struct SGGroupInviteOutcome: Sendable, Equatable {
    public var invitedMemberIDs: [String]
    public var failedMemberIDs: [String]
    public init(invitedMemberIDs: [String], failedMemberIDs: [String]) {
        self.invitedMemberIDs = invitedMemberIDs; self.failedMemberIDs = failedMemberIDs
    }
}

public enum SGGroupTransportError: Error, Equatable, Sendable {
    /// Chưa nối transport cho nền tảng/nick này (chắc chắn chưa chạy).
    case notConnected
    /// Server từ chối rõ ràng (mã lỗi nền tảng).
    case rejected(String)
    /// Không rõ kết quả (mất mạng giữa chừng...): không tự thử lại.
    case ambiguous(String)
}

/// Transport quét/mời nhóm của MỘT nick. Tầng app cấp bản thật theo nền
/// tảng (Zalo Web đã có; Telegram chờ engine gốc xác minh API).
/// Mọi bản thật phải qua cổng proxy của nick và fail-closed như gửi tin.
public protocol SGGroupTransport: Sendable {
    /// Nhóm nick đã tham gia (chỉ đọc).
    func scanJoinedGroups() async throws -> [SGGroupSummary]
    /// Quét thành viên hiển thị từ link nhóm (chỉ đọc, không tự tham gia).
    func scanMembersByLink(_ link: URL) async throws -> SGGroupScanResult
    /// Quét thành viên hiển thị của nhóm theo ID (chỉ đọc).
    func scanGroupMembers(groupID: String) async throws -> SGGroupScanResult
    /// Mời các thành viên vào nhóm đích. Gọi từng người một ở tầng chạy
    /// để giãn cách/dừng được; transport không tự nhân bản lượt mời.
    func invite(memberIDs: [String], toGroupID groupID: String) async throws -> SGGroupInviteOutcome
}

public struct SGGroupInvitePlan: Sendable, Equatable {
    public var eligible: [SGGroupMember]
    public var skippedAlreadyMember: Int
    public var skippedNoConsent: Int
    public var skippedOverDailyCap: Int
    public var skippedDuplicate: Int
    public var skippedInvalid: Int
}

/// Lập kế hoạch mời an toàn: loại trùng, đã là thành viên, chưa đồng ý, vượt trần ngày.
public enum SGGroupInvitePlanner {
    /// Trần cứng mỗi nick/ngày, UI đặt cao hơn cũng bị kẹp xuống mức này.
    public static let hardDailyCap = 50

    public static func plan(
        members: [SGGroupMember],
        consentGrantedCustomerIDs: Set<UUID>,
        dailyCap: Int,
        invitedToday: Int
    ) -> SGGroupInvitePlan {
        var seen = Set<String>(); var eligible: [SGGroupMember] = []
        var already = 0, noConsent = 0, overCap = 0, duplicate = 0, invalid = 0
        let cap = min(max(0, dailyCap), hardDailyCap)
        let remaining = max(0, cap - max(0, invitedToday))
        for member in members {
            let remoteID = member.remoteUserID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !remoteID.isEmpty else { invalid += 1; continue }
            guard seen.insert(remoteID).inserted else { duplicate += 1; continue }
            if member.isAlreadyMemberOfTarget { already += 1; continue }
            guard let customerID = member.customerID, consentGrantedCustomerIDs.contains(customerID) else {
                noConsent += 1; continue
            }
            if eligible.count >= remaining { overCap += 1; continue }
            eligible.append(member)
        }
        return .init(eligible: eligible, skippedAlreadyMember: already,
                     skippedNoConsent: noConsent, skippedOverDailyCap: overCap,
                     skippedDuplicate: duplicate, skippedInvalid: invalid)
    }

    /// Tập khách được mời nhóm theo đúng consent `.groupInvite` của nick
    /// gửi (opt-out/thu hồi thắng, xem SGConsentPolicy). UI/tầng app
    /// không tự suy diễn đồng ý từ consent chiến dịch/trả lời.
    public static func consentGrantedCustomerIDs(
        customers: [SGCustomer], records: [SGConsentRecord], account: SGAccountKey
    ) -> Set<UUID> {
        let policy = SGConsentPolicy()
        return Set(customers.filter {
            policy.canContact(customer: $0, purpose: .groupInvite, records: records, account: account)
        }.map(\.id))
    }

    /// Chuẩn hoá link nhóm, chỉ nhận https đúng miền nền tảng.
    /// Host phải là miền gốc hoặc miền con thật (`evilzalo.me` bị loại),
    /// không userinfo, phải có đường dẫn nhóm.
    public static func validatedGroupLink(_ raw: String, platform: SGPlatform) -> URL? {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https", url.user == nil, url.password == nil,
              let host = url.host?.lowercased(),
              !url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty
        else { return nil }
        func isDomain(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
        switch platform {
        case .zalo: return isDomain("zalo.me") ? url : nil
        case .telegram: return (host == "t.me" || isDomain("telegram.me")) ? url : nil
        case .facebookPage, .facebookPersonal: return nil
        }
    }
}

/// Báo cáo một lượt chạy mời. `unknownMemberIDs`: đã gọi transport nhưng
/// không rõ kết quả — không tự mời lại, người dùng kiểm tra tay.
public struct SGGroupInviteRunReport: Sendable, Equatable {
    /// Nhóm đích của lượt mời, để báo cáo lưu trữ truy vết được.
    public var targetGroupID: String = ""
    public var invitedMemberIDs: [String] = []
    public var failedMemberIDs: [String] = []
    public var unknownMemberIDs: [String] = []
    public var stoppedReason: String?
    public init() {}
}

/// Chạy mời theo kế hoạch đã xác nhận: từng người một, giãn cách giữa
/// các lượt, dừng ngay khi transport lỗi/không rõ kết quả (circuit),
/// không vượt số người trong kế hoạch (trần ngày đã kẹp ở planner).
public enum SGGroupInviteRunner {
    public static func run(
        plan: SGGroupInvitePlan,
        targetGroupID: String,
        transport: any SGGroupTransport,
        spacingSeconds: TimeInterval = 5,
        sleep: @Sendable (TimeInterval) async -> Void = { seconds in
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
        },
        isCancelled: @Sendable () -> Bool = { Task.isCancelled }
    ) async -> SGGroupInviteRunReport {
        var report = SGGroupInviteRunReport()
        let target = targetGroupID.trimmingCharacters(in: .whitespacesAndNewlines)
        report.targetGroupID = target
        guard !target.isEmpty else {
            report.stoppedReason = "missing-target-group"
            return report
        }
        for (index, member) in plan.eligible.enumerated() {
            if isCancelled() {
                report.stoppedReason = "cancelled"
                break
            }
            if index > 0, spacingSeconds > 0 { await sleep(spacingSeconds) }
            if isCancelled() {
                report.stoppedReason = "cancelled"
                break
            }
            do {
                let outcome = try await transport.invite(
                    memberIDs: [member.remoteUserID], toGroupID: target)
                if outcome.failedMemberIDs.contains(member.remoteUserID) {
                    report.failedMemberIDs.append(member.remoteUserID)
                } else if outcome.invitedMemberIDs.contains(member.remoteUserID) {
                    report.invitedMemberIDs.append(member.remoteUserID)
                } else {
                    // Transport không xác nhận người này: coi như chưa rõ,
                    // dừng để tránh mời tiếp khi trạng thái không chắc.
                    report.unknownMemberIDs.append(member.remoteUserID)
                    report.stoppedReason = "unconfirmed-outcome"
                    break
                }
            } catch let error as SGGroupTransportError {
                switch error {
                case .notConnected:
                    report.stoppedReason = "not-connected"
                case .rejected(let reason):
                    report.failedMemberIDs.append(member.remoteUserID)
                    report.stoppedReason = "rejected:\(reason)"
                case .ambiguous(let reason):
                    report.unknownMemberIDs.append(member.remoteUserID)
                    report.stoppedReason = "ambiguous:\(reason)"
                }
                break
            } catch {
                report.unknownMemberIDs.append(member.remoteUserID)
                report.stoppedReason = "ambiguous:\(type(of: error))"
                break
            }
        }
        return report
    }
}
