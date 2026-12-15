import SwiftUI
import SGBusinessCore

// MARK: - Dữ liệu truyền vào

/// Tóm tắt proxy cho giao diện. Mật khẩu proxy không bao giờ nằm ở đây.
public struct SGProxySummary: Identifiable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var kind: String
    public var isHealthy: Bool
    public var latencyMs: Int?
    public var exitIP: String?
    public var accountNames: [String]

    public init(
        id: String,
        name: String,
        kind: String = "SOCKS5",
        isHealthy: Bool,
        latencyMs: Int? = nil,
        exitIP: String? = nil,
        accountNames: [String] = []
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.isHealthy = isHealthy
        self.latencyMs = latencyMs
        self.exitIP = exitIP
        self.accountNames = accountNames
    }
}

public struct SGCampaignSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var accountName: String
    public var sent: Int
    public var total: Int
    public var replies: Int
    public var orders: Int
    public var failures: Int
    public var isRunning: Bool

    public init(
        id: String,
        name: String,
        accountName: String,
        sent: Int,
        total: Int,
        replies: Int = 0,
        orders: Int = 0,
        failures: Int = 0,
        isRunning: Bool = false
    ) {
        self.id = id
        self.name = name
        self.accountName = accountName
        self.sent = sent
        self.total = total
        self.replies = replies
        self.orders = orders
        self.failures = failures
        self.isRunning = isRunning
    }

    public var progress: Double {
        total > 0 ? min(1, Double(sent) / Double(total)) : 0
    }
}

public struct SGAiSummary: Equatable, Sendable {
    public var providerName: String
    public var modelName: String
    public var repliedToday: Int
    public var handedOffToday: Int
    public var isConnected: Bool

    public init(
        providerName: String = "Chưa kết nối",
        modelName: String = "",
        repliedToday: Int = 0,
        handedOffToday: Int = 0,
        isConnected: Bool = false
    ) {
        self.providerName = providerName
        self.modelName = modelName
        self.repliedToday = repliedToday
        self.handedOffToday = handedOffToday
        self.isConnected = isConnected
    }
}

/// Toàn bộ dữ liệu Business Suite truyền vào giao diện.
/// Tầng adapter/storage chịu trách nhiệm nạp dữ liệu thật; view không tự gọi mạng.
public struct SGBusinessHomeData: Sendable {
    public var flags: SGFeatureFlags
    public var accounts: [SGBusinessAccount]
    public var customers: [SGCustomer]
    public var proxies: [SGProxySummary]
    public var campaigns: [SGCampaignSummary]
    public var rules: [SGKeywordRule]
    public var ai: SGAiSummary
    public var sentTodayByAccount: [String: Int]
    public var revenueTodayVND: Int

    public init(
        flags: SGFeatureFlags = SGFeatureFlags(),
        accounts: [SGBusinessAccount] = [],
        customers: [SGCustomer] = [],
        proxies: [SGProxySummary] = [],
        campaigns: [SGCampaignSummary] = [],
        rules: [SGKeywordRule] = [],
        ai: SGAiSummary = SGAiSummary(),
        sentTodayByAccount: [String: Int] = [:],
        revenueTodayVND: Int = 0
    ) {
        self.flags = flags
        self.accounts = accounts
        self.customers = customers
        self.proxies = proxies
        self.campaigns = campaigns
        self.rules = rules
        self.ai = ai
        self.sentTodayByAccount = sentTodayByAccount
        self.revenueTodayVND = revenueTodayVND
    }

    public var followUpCount: Int {
        customers.filter { customer in
            guard let due = customer.nextFollowUpAt else { return false }
            return due <= Date() && !customer.optedOut
        }.count
    }

    public var failedProxyCount: Int { proxies.filter { !$0.isHealthy }.count }
    public var externalAccountCount: Int {
        accounts.filter { $0.key.platform != .telegram }.count
    }
}

// MARK: - Trang chủ Business Suite (mở từ Cài đặt)

public struct SGBusinessSuiteHomeView: View {
    public let data: SGBusinessHomeData

    public init(data: SGBusinessHomeData) {
        self.data = data
    }

    public var body: some View {
        List {
            Section("Business Suite") {
                NavigationLink {
                    SGCRMView(customers: data.customers, revenueTodayVND: data.revenueTodayVND)
                } label: {
                    SGMenuRow(
                        systemImage: "person.2.fill",
                        color: .blue,
                        title: "CRM khách hàng",
                        value: data.followUpCount > 0 ? "\(data.followUpCount) cần chăm" : nil
                    )
                }
                NavigationLink {
                    SGAutomationView(flags: data.flags, rules: data.rules, ai: data.ai)
                } label: {
                    SGMenuRow(
                        systemImage: "sparkles",
                        color: .purple,
                        title: "Tự động hoá & AI",
                        value: data.flags.automation ? "Đang bật" : "Đang tắt"
                    )
                }
                NavigationLink {
                    SGAccountsView(accounts: data.accounts, sentTodayByAccount: data.sentTodayByAccount)
                } label: {
                    SGMenuRow(
                        systemImage: "person.crop.circle.badge.checkmark",
                        color: Color(red: 0, green: 0.41, blue: 1),
                        title: "Tài khoản Zalo / Facebook",
                        value: "\(data.externalAccountCount) nick"
                    )
                }
                NavigationLink {
                    SGProxyView(proxies: data.proxies)
                } label: {
                    SGMenuRow(
                        systemImage: "network",
                        color: .green,
                        title: "Proxy từng tài khoản",
                        value: data.failedProxyCount > 0 ? "\(data.failedProxyCount) lỗi" : "Ổn định"
                    )
                }
                NavigationLink {
                    SGCampaignsView(campaigns: data.campaigns, revenueTodayVND: data.revenueTodayVND)
                } label: {
                    SGMenuRow(
                        systemImage: "megaphone.fill",
                        color: .orange,
                        title: "Chiến dịch & Báo cáo",
                        value: data.campaigns.contains(where: \.isRunning) ? "Đang chạy" : nil
                    )
                }
            }

            if data.flags.killSwitch {
                Section {
                    Label("Đã dừng khẩn cấp mọi tự động hoá", systemImage: "octagon.fill")
                        .foregroundColor(.red)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Business Suite")
    }
}

/// Bản bọc có điều hướng riêng, tiện cho xem trước và nhúng từ UIKit.
public struct SGBusinessSuiteRootView: View {
    public let data: SGBusinessHomeData

    public init(data: SGBusinessHomeData) {
        self.data = data
    }

    public var body: some View {
        NavigationView {
            SGBusinessSuiteHomeView(data: data)
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - CRM

public struct SGCRMView: View {
    public let customers: [SGCustomer]
    public let revenueTodayVND: Int
    @State private var searchText = ""

    public init(customers: [SGCustomer], revenueTodayVND: Int = 0) {
        self.customers = customers
        self.revenueTodayVND = revenueTodayVND
    }

    private var filtered: [SGCustomer] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let sorted = customers.sorted { $0.score > $1.score }
        guard !query.isEmpty else { return sorted }
        return sorted.filter {
            $0.displayName.lowercased().contains(query)
                || ($0.phone?.contains(query) ?? false)
                || $0.tags.contains { $0.lowercased().contains(query) }
        }
    }

    public var body: some View {
        List {
            Section {
                HStack(spacing: 8) {
                    SGStageTile(title: "Mới", count: count(.new))
                    SGStageTile(title: "Tiềm năng", count: count(.potential))
                    SGStageTile(title: "Đang chốt", count: count(.closing))
                    SGStageTile(title: "Đã mua", count: count(.purchased))
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
            }

            Section("Khách hàng") {
                if filtered.isEmpty {
                    Text("Chưa có khách hàng nào.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(filtered, id: \.id) { customer in
                        SGCustomerRow(customer: customer)
                    }
                }
            }

            Section("Hôm nay") {
                SGValueRow(title: "Doanh thu", value: SGMoneyFormat.vnd(revenueTodayVND))
                SGValueRow(title: "Khách VIP", value: "\(count(.vip))")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("CRM khách hàng")
        .searchable(text: $searchText, prompt: "Tìm tên, số điện thoại, nhãn")
    }

    private func count(_ stage: SGCrmStage) -> Int {
        customers.filter { $0.stage == stage }.count
    }
}

// MARK: - Tự động hoá & AI

public struct SGAutomationView: View {
    @State private var flags: SGFeatureFlags
    @State private var rules: [SGKeywordRule]
    public let ai: SGAiSummary
    public var onFlagsChanged: ((SGFeatureFlags) -> Void)?

    public init(
        flags: SGFeatureFlags,
        rules: [SGKeywordRule] = [],
        ai: SGAiSummary = SGAiSummary(),
        onFlagsChanged: ((SGFeatureFlags) -> Void)? = nil
    ) {
        _flags = State(initialValue: flags)
        _rules = State(initialValue: rules)
        self.ai = ai
        self.onFlagsChanged = onFlagsChanged
    }

    public var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label(
                        flags.automation && !flags.killSwitch ? "AI đang hoạt động" : "AI đang tắt",
                        systemImage: "sparkles"
                    )
                    .font(.headline)
                    Text("Hôm nay trả lời \(ai.repliedToday) tin · Chuyển người thật \(ai.handedOffToday) lần")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)

                Toggle("Tự động hoá", isOn: binding(\.automation))
                Toggle("AI tự trả lời", isOn: binding(\.aiAutoReply))
                Toggle("Dừng khẩn cấp", isOn: binding(\.killSwitch))
                    .tint(.red)
            }

            Section("Luật trả lời") {
                if rules.isEmpty {
                    Text("Chưa có luật nào. Thêm luật hỏi giá, ship, bảo hành…")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(rules.indices, id: \.self) { index in
                        Toggle(isOn: $rules[index].enabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rules[index].keywords.joined(separator: ", "))
                                Text(rules[index].replyTemplate)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                }
            }

            Section("Kết nối AI") {
                SGValueRow(title: "Nhà cung cấp", value: ai.providerName)
                if !ai.modelName.isEmpty {
                    SGValueRow(title: "Model", value: ai.modelName)
                }
                SGValueRow(title: "Trạng thái", value: ai.isConnected ? "Đã kết nối" : "Chưa kết nối")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Tự động hoá & AI")
    }

    private func binding(_ keyPath: WritableKeyPath<SGFeatureFlags, Bool>) -> Binding<Bool> {
        Binding(
            get: { flags[keyPath: keyPath] },
            set: { newValue in
                flags[keyPath: keyPath] = newValue
                onFlagsChanged?(flags)
            }
        )
    }
}

// MARK: - Tài khoản

public struct SGAccountsView: View {
    public let accounts: [SGBusinessAccount]
    public let sentTodayByAccount: [String: Int]

    public init(accounts: [SGBusinessAccount], sentTodayByAccount: [String: Int] = [:]) {
        self.accounts = accounts
        self.sentTodayByAccount = sentTodayByAccount
    }

    public var body: some View {
        List {
            Section {
                Text("Mỗi nick một phiên, một proxy và giới hạn riêng. Proxy lỗi thì nick tự tạm dừng.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            Section("Tài khoản") {
                if accounts.isEmpty {
                    Text("Chưa kết nối tài khoản Zalo/Facebook nào.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(accounts, id: \.key.description) { account in
                        SGAccountRow(
                            account: account,
                            sentToday: sentTodayByAccount[account.key.description] ?? 0
                        )
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Tài khoản")
    }
}

// MARK: - Proxy

public struct SGProxyView: View {
    public let proxies: [SGProxySummary]

    public init(proxies: [SGProxySummary]) {
        self.proxies = proxies
    }

    public var body: some View {
        List {
            Section {
                Text("Một nick gắn ổn định với một proxy. Proxy mất kết nối thì nick dừng, không chạy bằng IP thật.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            Section("Proxy") {
                if proxies.isEmpty {
                    Text("Chưa có proxy nào.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(proxies) { proxy in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(proxy.name).font(.headline)
                                Spacer()
                                Text(proxy.isHealthy ? "Ổn định" : "Lỗi")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(proxy.isHealthy ? .green : .orange)
                            }
                            Text(detail(proxy))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            if !proxy.accountNames.isEmpty {
                                Text("Đang dùng: \(proxy.accountNames.joined(separator: ", "))")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Proxy")
    }

    private func detail(_ proxy: SGProxySummary) -> String {
        var parts = [proxy.kind]
        if let latencyMs = proxy.latencyMs { parts.append("\(latencyMs) ms") }
        if let exitIP = proxy.exitIP { parts.append("IP \(exitIP)") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Chiến dịch & Báo cáo

public struct SGCampaignsView: View {
    public let campaigns: [SGCampaignSummary]
    public let revenueTodayVND: Int

    public init(campaigns: [SGCampaignSummary], revenueTodayVND: Int = 0) {
        self.campaigns = campaigns
        self.revenueTodayVND = revenueTodayVND
    }

    public var body: some View {
        List {
            Section("Báo cáo hôm nay") {
                SGValueRow(title: "Doanh thu", value: SGMoneyFormat.vnd(revenueTodayVND))
                SGValueRow(title: "Đã gửi", value: "\(campaigns.reduce(0) { $0 + $1.sent })")
                SGValueRow(title: "Trả lời", value: "\(campaigns.reduce(0) { $0 + $1.replies })")
                SGValueRow(title: "Tạo đơn", value: "\(campaigns.reduce(0) { $0 + $1.orders })")
            }

            Section("Chiến dịch") {
                if campaigns.isEmpty {
                    Text("Chưa có chiến dịch nào.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(campaigns) { campaign in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(campaign.name).font(.headline)
                                Spacer()
                                Text(campaign.isRunning ? "Đang chạy" : "Đã dừng")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(campaign.isRunning ? .blue : .secondary)
                            }
                            Text(campaign.accountName)
                                .font(.caption)
                                .foregroundColor(.secondary)
                            ProgressView(value: campaign.progress)
                            Text("Đã gửi \(campaign.sent)/\(campaign.total) · Trả lời \(campaign.replies) · Đơn \(campaign.orders) · Lỗi \(campaign.failures)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Chiến dịch & Báo cáo")
    }
}

// MARK: - Thành phần dùng chung

struct SGMenuRow: View {
    let systemImage: String
    let color: Color
    let title: String
    var value: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 30, height: 30)
                .background(color)
                .cornerRadius(8)
                .accessibilityHidden(true)
            Text(title)
            Spacer()
            if let value {
                Text(value)
                    .foregroundColor(.secondary)
            }
        }
        .frame(minHeight: 44)
    }
}

struct SGValueRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundColor(.secondary)
        }
        .frame(minHeight: 44)
    }
}

struct SGStageTile: View {
    let title: String
    let count: Int

    var body: some View {
        VStack(spacing: 2) {
            Text("\(count)")
                .font(.title3.weight(.bold))
            Text(title)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color.secondary.opacity(0.12))
        .cornerRadius(14)
    }
}

struct SGCustomerRow: View {
    let customer: SGCustomer

    var body: some View {
        HStack(spacing: 12) {
            SGInitialAvatar(name: customer.displayName, platform: customer.identities.first?.platform)
            VStack(alignment: .leading, spacing: 2) {
                Text(customer.displayName)
                    .font(.headline)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                if !customer.tags.isEmpty {
                    Text(customer.tags.joined(separator: " · "))
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.blue)
                        .lineLimit(1)
                }
            }
            Spacer()
            Text("\(customer.score) điểm")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .frame(minHeight: 44)
    }

    private var subtitle: String {
        var parts = [stageTitle]
        if let phone = customer.phone { parts.append(phone) }
        if customer.optedOut { parts.append("Đã từ chối nhận tin") }
        return parts.joined(separator: " · ")
    }

    private var stageTitle: String {
        switch customer.stage {
        case .new: return "Mới"
        case .potential: return "Tiềm năng"
        case .consulting: return "Đang tư vấn"
        case .closing: return "Đang chốt"
        case .purchased: return "Đã mua"
        case .vip: return "VIP"
        case .dormant: return "Ngừng chăm sóc"
        }
    }
}

struct SGAccountRow: View {
    let account: SGBusinessAccount
    let sentToday: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                SGInitialAvatar(name: account.displayName, platform: account.key.platform)
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.displayName)
                        .font(.headline)
                        .lineLimit(1)
                    Text(stateText)
                        .font(.caption)
                        .foregroundColor(stateColor)
                }
                Spacer()
                Image(systemName: account.canSend ? "checkmark.circle.fill" : "pause.circle.fill")
                    .foregroundColor(account.canSend ? .green : .orange)
                    .accessibilityHidden(true)
            }
            if account.dailySendLimit > 0 {
                ProgressView(value: min(1, Double(sentToday) / Double(account.dailySendLimit)))
                Text("Đã gửi hôm nay \(sentToday)/\(account.dailySendLimit)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private var stateText: String {
        let platform: String
        switch account.key.platform {
        case .telegram: platform = "Telegram"
        case .zalo: platform = "Zalo"
        case .facebookPage: platform = "Facebook Fanpage"
        case .facebookPersonal: platform = "Facebook cá nhân"
        }
        let state: String
        switch account.state {
        case .active: state = "Đang chạy"
        case .paused: state = "Đã tạm dừng"
        case .needsLogin: state = "Cần đăng nhập lại"
        case .proxyFailed: state = "Proxy lỗi · đã tự tạm dừng"
        case .restricted: state = "Đang bị hạn chế"
        case .loggedOut: state = "Đã đăng xuất"
        }
        return "\(platform) · \(state)"
    }

    private var stateColor: Color {
        account.canSend ? .secondary : .orange
    }
}

/// Avatar chữ cái đầu kèm chấm màu nền tảng, không đóng gói ảnh.
struct SGInitialAvatar: View {
    let name: String
    var platform: SGPlatform?

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Circle()
                .fill(Color.secondary.opacity(0.25))
                .frame(width: 46, height: 46)
                .overlay(
                    Text(initials)
                        .font(.headline)
                        .foregroundColor(.primary)
                )
            if let platform {
                Circle()
                    .fill(platformColor(platform))
                    .frame(width: 14, height: 14)
                    .overlay(Circle().stroke(Color(UIColor.systemBackground), lineWidth: 2))
            }
        }
        .accessibilityHidden(true)
    }

    private var initials: String {
        let parts = name.split(separator: " ").suffix(2)
        let letters = parts.compactMap { $0.first }.map(String.init).joined()
        return letters.isEmpty ? "?" : letters.uppercased()
    }

    private func platformColor(_ platform: SGPlatform) -> Color {
        switch platform {
        case .telegram: return Color(red: 0.13, green: 0.62, blue: 0.85)
        case .zalo: return Color(red: 0, green: 0.41, blue: 1)
        case .facebookPage, .facebookPersonal: return Color(red: 0.09, green: 0.47, blue: 0.95)
        }
    }
}

enum SGMoneyFormat {
    static func vnd(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "vi_VN")
        let number = formatter.string(from: NSNumber(value: value)) ?? "\(value)"
        return "\(number) đ"
    }
}
