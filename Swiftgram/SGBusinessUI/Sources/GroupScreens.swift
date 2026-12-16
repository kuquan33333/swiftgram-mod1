import SwiftUI
import SGBusinessCore

/// Mục Nhóm: quét thành viên từ link/nhóm sẵn có, mời thành viên an toàn.
/// Transport quét/mời thật chưa nối ở tầng app nên nút thực thi báo rõ,
/// không giả vờ đã quét/mời.
public struct SGGroupsView: View {
    public var accounts: [SGBusinessAccount]
    @State private var platform: SGPlatform = .zalo
    @State private var link: String = ""
    @State private var dailyCap: Int = 20
    @State private var message: String?

    public init(accounts: [SGBusinessAccount]) { self.accounts = accounts }

    private var capabilities: SGGroupCapabilities { .forPlatform(platform) }
    private var platformAccounts: [SGBusinessAccount] { accounts.filter { $0.key.platform == platform } }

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
                    Text("Chưa có nick \(platform == .zalo ? "Zalo" : platform == .telegram ? "Telegram" : "Fanpage") nào. Thêm nick ở mục Tài khoản trước.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Section("Quét thành viên") {
                TextField("Dán link nhóm", text: $link)
                    .textInputAutocapitalization(.never).autocorrectionDisabled(true)
                Button("Quét từ link nhóm") {
                    if SGGroupInvitePlanner.validatedGroupLink(link, platform: platform) == nil {
                        message = "Link nhóm không hợp lệ với nền tảng đã chọn."
                    } else {
                        message = "Chưa nối transport quét nhóm thật ở bản này. Link đã hợp lệ, sẽ quét khi tầng kết nối hoàn thiện."
                    }
                }
                .disabled(!capabilities.scanByLink)
                Button("Quét nhóm nick đã tham gia") {
                    message = "Chưa nối transport liệt kê nhóm thật ở bản này."
                }
                .disabled(!capabilities.scanJoinedGroups)
            }
            Section("Mời thành viên an toàn") {
                Stepper("Trần mời mỗi nick/ngày: \(dailyCap)", value: $dailyCap, in: 0...100)
                Text("Chỉ mời khách đã đồng ý nhận lời mời nhóm, loại trùng và người đã là thành viên, giãn cách giữa các lượt mời. Vượt trần ngày sẽ dừng.")
                    .font(.caption).foregroundColor(.secondary)
                Button("Mời thành viên đã chọn") {
                    message = "Chưa có danh sách thành viên đã quét và transport mời thật chưa nối."
                }
                .disabled(!capabilities.inviteMembers)
            }
            if let message {
                Section { Text(message).font(.caption) }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Nhóm")
        .navigationBarTitleDisplayMode(.inline)
    }
}
