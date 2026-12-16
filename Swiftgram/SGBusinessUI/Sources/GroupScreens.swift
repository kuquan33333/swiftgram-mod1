import SwiftUI
import SGBusinessCore

/// Mục Nhóm: quét thành viên từ link/nhóm sẵn có, mời thành viên an toàn.
///
/// Transport/consent/trần ngày do tầng app cấp qua các provider; chưa
/// cấp thì nút thực thi báo rõ chưa nối, không giả vờ đã quét/mời.
/// Tầng app bắt buộc cấp: transport đúng nick (qua cổng proxy),
/// consent `.groupInvite` của nick đó, số đã mời hôm nay (bền vững
/// qua restart) và ghi lại báo cáo sau mỗi lượt mời.
public struct SGGroupsView: View {
    public var accounts: [SGBusinessAccount]
    public var transportProvider: (SGBusinessAccount) -> (any SGGroupTransport)?
    public var consentProvider: (SGBusinessAccount) -> Set<UUID>
    public var customerIDProvider: (SGBusinessAccount, String) -> UUID?
    public var invitedTodayProvider: (SGBusinessAccount) -> Int
    public var onInviteReport: (SGBusinessAccount, SGGroupInviteRunReport) -> Void

    @State private var platform: SGPlatform = .zalo
    @State private var selectedAccountKey: SGAccountKey?
    @State private var link: String = ""
    @State private var dailyCap: Int = 20
    @State private var targetGroupID: String = ""
    @State private var joinedGroups: [SGGroupSummary] = []
    @State private var scanResult: SGGroupScanResult?
    @State private var pendingPlan: SGGroupInvitePlan?
    @State private var showInviteConfirm = false
    @State private var isBusy = false
    @State private var message: String?

    public init(
        accounts: [SGBusinessAccount],
        transportProvider: @escaping (SGBusinessAccount) -> (any SGGroupTransport)? = { _ in nil },
        consentProvider: @escaping (SGBusinessAccount) -> Set<UUID> = { _ in [] },
        customerIDProvider: @escaping (SGBusinessAccount, String) -> UUID? = { _, _ in nil },
        invitedTodayProvider: @escaping (SGBusinessAccount) -> Int = { _ in 0 },
        onInviteReport: @escaping (SGBusinessAccount, SGGroupInviteRunReport) -> Void = { _, _ in }
    ) {
        self.accounts = accounts
        self.transportProvider = transportProvider
        self.consentProvider = consentProvider
        self.customerIDProvider = customerIDProvider
        self.invitedTodayProvider = invitedTodayProvider
        self.onInviteReport = onInviteReport
    }

    private var capabilities: SGGroupCapabilities { .forPlatform(platform) }
    private var platformAccounts: [SGBusinessAccount] { accounts.filter { $0.key.platform == platform } }
    private var selectedAccount: SGBusinessAccount? {
        platformAccounts.first { $0.key == selectedAccountKey } ?? platformAccounts.first
    }

    public var body: some View {
        List {
            Section("Nền tảng") {
                Picker("Nền tảng", selection: $platform) {
                    Text("Zalo").tag(SGPlatform.zalo)
                    Text("Telegram").tag(SGPlatform.telegram)
                    Text("Facebook Fanpage").tag(SGPlatform.facebookPage)
                }
                Text(capabilities.note).font(.caption).foregroundColor(.secondary)
                if platformAccounts.isEmpty {
                    Text("Chưa có nick \(platformName) nào. Thêm nick ở mục Tài khoản trước.")
                        .font(.caption).foregroundColor(.secondary)
                } else {
                    Picker("Nick thực hiện", selection: accountSelection) {
                        ForEach(platformAccounts, id: \.key) { account in
                            Text(account.displayName).tag(Optional(account.key))
                        }
                    }
                }
            }
            Section("Quét thành viên (chỉ đọc)") {
                TextField("Dán link nhóm", text: $link)
                    .textInputAutocapitalization(.never).autocorrectionDisabled(true)
                Button("Quét từ link nhóm") { scanByLink() }
                    .disabled(!capabilities.scanByLink || isBusy)
                Button("Quét nhóm nick đã tham gia") { scanJoined() }
                    .disabled(!capabilities.scanJoinedGroups || isBusy)
                if !joinedGroups.isEmpty {
                    ForEach(joinedGroups) { group in
                        Button {
                            scanMembers(groupID: group.groupID)
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(group.name).foregroundColor(.primary)
                                    Text(groupSubtitle(group))
                                        .font(.caption).foregroundColor(.secondary)
                                }
                                Spacer()
                                Text("Quét").font(.caption)
                            }
                        }
                        .disabled(isBusy)
                    }
                }
                if let scanResult {
                    Text("Đã quét \(scanResult.members.count) thành viên hiển thị của \(scanResult.group.name)"
                         + (scanResult.group.totalMember.map { " (nhóm có \($0) thành viên)" } ?? "")
                         + (scanResult.group.hasMoreMember ? ". Còn thành viên chưa hiển thị hết." : "."))
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Section("Mời thành viên an toàn") {
                TextField("ID nhóm đích", text: $targetGroupID)
                    .textInputAutocapitalization(.never).autocorrectionDisabled(true)
                Stepper("Trần mời mỗi nick/ngày: \(dailyCap)",
                        value: $dailyCap, in: 0...SGGroupInvitePlanner.hardDailyCap)
                Text("Chỉ mời khách đã đồng ý nhận lời mời nhóm, loại trùng và người đã là thành viên, giãn cách 5 giây giữa các lượt mời. Vượt trần ngày sẽ dừng. Mời hàng loạt có rủi ro bị hạn chế nick.")
                    .font(.caption).foregroundColor(.secondary)
                Button("Xem trước và mời thành viên đã quét") { prepareInvite() }
                    .disabled(!capabilities.inviteMembers || isBusy)
            }
            if isBusy {
                Section { Text("Đang thực hiện…").font(.caption) }
            }
            if let message {
                Section { Text(message).font(.caption) }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Nhóm")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: platform) { _ in
            selectedAccountKey = nil
            joinedGroups = []
            scanResult = nil
            pendingPlan = nil
            message = nil
        }
        .confirmationDialog(
            "Xác nhận mời thành viên",
            isPresented: $showInviteConfirm, titleVisibility: .visible
        ) {
            Button("Mời \(pendingPlan?.eligible.count ?? 0) người", role: .destructive) {
                runInvite()
            }
            Button("Huỷ", role: .cancel) { pendingPlan = nil }
        } message: {
            Text(confirmMessage)
        }
    }

    private var platformName: String {
        switch platform {
        case .zalo: return "Zalo"
        case .telegram: return "Telegram"
        case .facebookPage, .facebookPersonal: return "Fanpage"
        }
    }

    private var accountSelection: Binding<SGAccountKey?> {
        Binding(
            get: { selectedAccount?.key },
            set: { selectedAccountKey = $0 })
    }

    private var confirmMessage: String {
        guard let plan = pendingPlan else { return "" }
        return "Sẽ mời \(plan.eligible.count) khách đã đồng ý vào nhóm đích, giãn cách 5 giây/người. "
            + "Bỏ qua: \(plan.skippedAlreadyMember) đã là thành viên, \(plan.skippedNoConsent) chưa đồng ý, "
            + "\(plan.skippedOverDailyCap) vượt trần ngày, \(plan.skippedDuplicate) trùng. "
            + "Mời hàng loạt có rủi ro bị hạn chế nick; lỗi giữa chừng sẽ dừng ngay."
    }

    private func groupSubtitle(_ group: SGGroupSummary) -> String {
        if let total = group.totalMember { return "\(total) thành viên" }
        return "ID \(group.groupID)"
    }

    /// Transport của nick đang chọn; nil kèm thông báo rõ lý do.
    private func requireTransport() -> (SGBusinessAccount, any SGGroupTransport)? {
        guard let account = selectedAccount else {
            message = "Chưa có nick \(platformName) nào. Thêm nick ở mục Tài khoản trước."
            return nil
        }
        guard let transport = transportProvider(account) else {
            message = capabilities.transportImplemented
                ? "Nick \(account.displayName) chưa sẵn sàng quét/mời nhóm (cần nick đang hoạt động; Zalo cần thêm proxy khoẻ). Chưa quét/mời gì."
                : "Transport nhóm \(platformName) chưa nối ở bản này. Chưa quét/mời gì."
            return nil
        }
        return (account, transport)
    }

    private func scanByLink() {
        guard let url = SGGroupInvitePlanner.validatedGroupLink(link, platform: platform) else {
            message = "Link nhóm không hợp lệ với nền tảng đã chọn."
            return
        }
        guard let (_, transport) = requireTransport() else { return }
        runBusy {
            let result = try await transport.scanMembersByLink(url)
            scanResult = result
            message = "Quét xong: \(result.members.count) thành viên hiển thị. Chỉ đọc, chưa tham gia nhóm."
        }
    }

    private func scanJoined() {
        guard let (_, transport) = requireTransport() else { return }
        runBusy {
            joinedGroups = try await transport.scanJoinedGroups()
            message = "Nick đã tham gia \(joinedGroups.count) nhóm. Bấm một nhóm để quét thành viên hiển thị."
        }
    }

    private func scanMembers(groupID: String) {
        guard let (_, transport) = requireTransport() else { return }
        runBusy {
            let result = try await transport.scanGroupMembers(groupID: groupID)
            scanResult = result
            message = "Quét xong: \(result.members.count) thành viên hiển thị của \(result.group.name)."
        }
    }

    private func prepareInvite() {
        guard let account = selectedAccount else {
            message = "Chưa có nick \(platformName) nào. Thêm nick ở mục Tài khoản trước."
            return
        }
        guard let scanResult, !scanResult.members.isEmpty else {
            message = "Chưa có danh sách thành viên đã quét. Quét nhóm trước rồi mới mời."
            return
        }
        let target = targetGroupID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else {
            message = "Nhập ID nhóm đích trước (lấy từ danh sách nhóm nick đã tham gia)."
            return
        }
        // Đánh dấu người đã là thành viên nhóm đích khi quét đúng nhóm đó,
        // gắn khách CRM để kiểm tra consent mời nhóm của nick này.
        let targetMemberIDs: Set<String> = scanResult.group.groupID == target
            ? Set(scanResult.members.map(\.remoteUserID)) : []
        let members = scanResult.members.map { member in
            SGGroupMember(
                remoteUserID: member.remoteUserID,
                displayName: member.displayName,
                isAlreadyMemberOfTarget: member.isAlreadyMemberOfTarget
                    || targetMemberIDs.contains(member.remoteUserID),
                customerID: member.customerID ?? customerIDProvider(account, member.remoteUserID))
        }
        let plan = SGGroupInvitePlanner.plan(
            members: members,
            consentGrantedCustomerIDs: consentProvider(account),
            dailyCap: dailyCap,
            invitedToday: invitedTodayProvider(account))
        guard !plan.eligible.isEmpty else {
            message = "Không có ai đủ điều kiện mời: \(plan.skippedNoConsent) chưa đồng ý, "
                + "\(plan.skippedAlreadyMember) đã là thành viên, \(plan.skippedOverDailyCap) vượt trần ngày."
            return
        }
        pendingPlan = plan
        showInviteConfirm = true
    }

    private func runInvite() {
        guard let plan = pendingPlan else { return }
        pendingPlan = nil
        guard let (account, transport) = requireTransport() else { return }
        let target = targetGroupID.trimmingCharacters(in: .whitespacesAndNewlines)
        isBusy = true
        Task { @MainActor in
            let report = await SGGroupInviteRunner.run(
                plan: plan, targetGroupID: target, transport: transport)
            isBusy = false
            onInviteReport(account, report)
            var text = "Đã mời \(report.invitedMemberIDs.count) người"
            if !report.failedMemberIDs.isEmpty {
                text += ", \(report.failedMemberIDs.count) người bị từ chối"
            }
            if !report.unknownMemberIDs.isEmpty {
                text += ", \(report.unknownMemberIDs.count) người chưa rõ kết quả (không tự mời lại, kiểm tra tay)"
            }
            if let reason = report.stoppedReason {
                text += ". Đã dừng: \(reason)."
            } else {
                text += "."
            }
            message = text
        }
    }

    private func runBusy(_ work: @escaping () async throws -> Void) {
        isBusy = true
        Task { @MainActor in
            do {
                try await work()
            } catch let error as SGGroupTransportError {
                switch error {
                case .notConnected:
                    message = "Nick chưa kết nối transport nhóm. Chưa quét/mời gì."
                case .rejected(let reason):
                    message = "Nền tảng từ chối: \(reason)"
                case .ambiguous(let reason):
                    message = "Không rõ kết quả (\(reason)). Kiểm tra lại trước khi thử tiếp."
                }
            } catch {
                message = "Lỗi: \(error.localizedDescription)"
            }
            isBusy = false
        }
    }
}
