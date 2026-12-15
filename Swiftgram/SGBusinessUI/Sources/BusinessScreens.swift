import SwiftUI
import SGBusinessCore
import SGAIEngine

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
    public var aiConfig: SGAIConfig?
    public var sentTodayByAccount: [String: Int]
    public var revenueTodayVND: Int
    public var fanpageConnection: SGFanpageConnectionSummary
    public var jobIssues: [SGJob]

    public init(
        flags: SGFeatureFlags = SGFeatureFlags(),
        accounts: [SGBusinessAccount] = [],
        customers: [SGCustomer] = [],
        proxies: [SGProxySummary] = [],
        campaigns: [SGCampaignSummary] = [],
        rules: [SGKeywordRule] = [],
        ai: SGAiSummary = SGAiSummary(),
        aiConfig: SGAIConfig? = nil,
        sentTodayByAccount: [String: Int] = [:],
        revenueTodayVND: Int = 0,
        fanpageConnection: SGFanpageConnectionSummary = SGFanpageConnectionSummary(),
        jobIssues: [SGJob] = []
    ) {
        self.flags = flags
        self.accounts = accounts
        self.customers = customers
        self.proxies = proxies
        self.campaigns = campaigns
        self.rules = rules
        self.ai = ai
        self.aiConfig = aiConfig
        self.sentTodayByAccount = sentTodayByAccount
        self.revenueTodayVND = revenueTodayVND
        self.fanpageConnection = fanpageConnection
        self.jobIssues = jobIssues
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


/// Callback thao tác thật do tầng app/storage cung cấp. View cập nhật lạc quan
/// rồi gọi callback để lưu; callback nil thì hiện lỗi rõ, không giả vờ đã lưu.
public struct SGBusinessUIActions {
    public var onFlagsChanged: ((SGFeatureFlags) -> Void)?
    public var onRulesChanged: (([SGKeywordRule]) -> Void)?
    public var onAIConfigSaved: ((SGAIConfig, String) -> Void)?
    public var onUpsertCustomer: ((SGCustomer) -> Void)?
    public var onAccountEnabledChanged: ((SGBusinessAccount, Bool) -> Void)?
    public var onCheckProxy: ((String) async -> SGProxySummary?)?
    public var onCreateCampaign: ((String, String, String) -> SGCampaignSummary?)?
    public var onCampaignRunningChanged: ((String, Bool) -> Void)?
    public var onExportEncryptedBackup: ((String) async -> (Data?, String?))?
    public var onPreviewEncryptedBackup: ((Data, String) async -> (SGEncryptedBackupPreview?, String?))?
    public var onRestoreEncryptedBackup: ((SGBusinessBackup) -> String?)?
    public var onSaveFanpageConnection: ((String, String, String) -> String?)?
    public var onConnectFanpage: (() async -> (SGFanpageConnectionSummary?, String?))?
    public var onSelectFanpagePage: ((String) async -> (SGFanpageConnectionSummary?, String?))?
    public var onDisconnectFanpage: (() -> (SGFanpageConnectionSummary?, String?))?
    public var onResolveJobIssue: ((UUID, SGJobManualResolution) -> String?)?

    public init(
        onFlagsChanged: ((SGFeatureFlags) -> Void)? = nil,
        onRulesChanged: (([SGKeywordRule]) -> Void)? = nil,
        onAIConfigSaved: ((SGAIConfig, String) -> Void)? = nil,
        onUpsertCustomer: ((SGCustomer) -> Void)? = nil,
        onAccountEnabledChanged: ((SGBusinessAccount, Bool) -> Void)? = nil,
        onCheckProxy: ((String) async -> SGProxySummary?)? = nil,
        onCreateCampaign: ((String, String, String) -> SGCampaignSummary?)? = nil,
        onCampaignRunningChanged: ((String, Bool) -> Void)? = nil,
        onExportEncryptedBackup: ((String) async -> (Data?, String?))? = nil,
        onPreviewEncryptedBackup: ((Data, String) async -> (SGEncryptedBackupPreview?, String?))? = nil,
        onRestoreEncryptedBackup: ((SGBusinessBackup) -> String?)? = nil,
        onSaveFanpageConnection: ((String, String, String) -> String?)? = nil,
        onConnectFanpage: (() async -> (SGFanpageConnectionSummary?, String?))? = nil,
        onSelectFanpagePage: ((String) async -> (SGFanpageConnectionSummary?, String?))? = nil,
        onDisconnectFanpage: (() -> (SGFanpageConnectionSummary?, String?))? = nil,
        onResolveJobIssue: ((UUID, SGJobManualResolution) -> String?)? = nil
    ) {
        self.onFlagsChanged = onFlagsChanged
        self.onRulesChanged = onRulesChanged
        self.onAIConfigSaved = onAIConfigSaved
        self.onUpsertCustomer = onUpsertCustomer
        self.onAccountEnabledChanged = onAccountEnabledChanged
        self.onCheckProxy = onCheckProxy
        self.onCreateCampaign = onCreateCampaign
        self.onCampaignRunningChanged = onCampaignRunningChanged
        self.onExportEncryptedBackup = onExportEncryptedBackup
        self.onPreviewEncryptedBackup = onPreviewEncryptedBackup
        self.onRestoreEncryptedBackup = onRestoreEncryptedBackup
        self.onSaveFanpageConnection = onSaveFanpageConnection
        self.onConnectFanpage = onConnectFanpage
        self.onSelectFanpagePage = onSelectFanpagePage
        self.onDisconnectFanpage = onDisconnectFanpage
        self.onResolveJobIssue = onResolveJobIssue
    }
}

struct SGEmptyState: View {
    let systemImage: String
    let title: String
    let message: String
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage).font(.title2).foregroundColor(.secondary)
            Text(title).font(.headline)
            Text(message).font(.subheadline).foregroundColor(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 16)
    }
}

struct SGErrorBanner: View {
    let message: String
    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.subheadline).foregroundColor(.orange)
    }
}

// MARK: - Trang chủ Business Suite (mở từ Cài đặt)

public struct SGBusinessSuiteHomeView: View {
    public let data: SGBusinessHomeData
    public let actions: SGBusinessUIActions

    public init(data: SGBusinessHomeData, actions: SGBusinessUIActions = SGBusinessUIActions()) {
        self.data = data
        self.actions = actions
    }

    public var body: some View {
        List {
            Section("Business Suite") {
                NavigationLink {
                    SGCRMView(customers: data.customers, revenueTodayVND: data.revenueTodayVND, onUpsertCustomer: actions.onUpsertCustomer)
                } label: {
                    SGMenuRow(
                        systemImage: "person.2.fill",
                        color: .blue,
                        title: "CRM khách hàng",
                        value: data.followUpCount > 0 ? "\(data.followUpCount) cần chăm" : nil
                    )
                }
                NavigationLink {
                    SGAutomationView(flags: data.flags, rules: data.rules, ai: data.ai, aiConfig: data.aiConfig, onFlagsChanged: actions.onFlagsChanged, onRulesChanged: actions.onRulesChanged, onAIConfigSaved: actions.onAIConfigSaved)
                } label: {
                    SGMenuRow(
                        systemImage: "sparkles",
                        color: .purple,
                        title: "Tự động hoá & AI",
                        value: data.flags.automation ? "Đang bật" : "Đang tắt"
                    )
                }
                NavigationLink {
                    SGAccountsView(accounts: data.accounts, sentTodayByAccount: data.sentTodayByAccount, onAccountEnabledChanged: actions.onAccountEnabledChanged)
                } label: {
                    SGMenuRow(
                        systemImage: "person.crop.circle.badge.checkmark",
                        color: Color(red: 0, green: 0.41, blue: 1),
                        title: "Tài khoản Zalo / Facebook",
                        value: "\(data.externalAccountCount) nick"
                    )
                }
                NavigationLink {
                    SGProxyView(proxies: data.proxies, onCheckProxy: actions.onCheckProxy)
                } label: {
                    SGMenuRow(
                        systemImage: "network",
                        color: .green,
                        title: "Proxy từng tài khoản",
                        value: data.failedProxyCount > 0 ? "\(data.failedProxyCount) lỗi" : "Ổn định"
                    )
                }
                NavigationLink {
                    SGCampaignsView(campaigns: data.campaigns, revenueTodayVND: data.revenueTodayVND, accountNames: data.accounts.map(\.displayName), onCreateCampaign: actions.onCreateCampaign, onCampaignRunningChanged: actions.onCampaignRunningChanged)
                } label: {
                    SGMenuRow(
                        systemImage: "megaphone.fill",
                        color: .orange,
                        title: "Chiến dịch & Báo cáo",
                        value: data.campaigns.contains(where: \.isRunning) ? "Đang chạy" : nil
                    )
                }
            }

            Section("Vận hành") {
                NavigationLink {
                    SGFanpageConnectionView(summary: data.fanpageConnection, onSave: actions.onSaveFanpageConnection, onConnect: actions.onConnectFanpage, onSelectPage: actions.onSelectFanpagePage, onDisconnect: actions.onDisconnectFanpage)
                } label: {
                    SGMenuRow(systemImage: "f.square.fill", color: Color(red: 0.09, green: 0.47, blue: 0.95), title: "Kết nối Fanpage", value: data.fanpageConnection.state.title)
                }
                NavigationLink {
                    SGJobIssuesView(jobs: data.jobIssues, onResolve: actions.onResolveJobIssue)
                } label: {
                    SGMenuRow(systemImage: "exclamationmark.triangle.fill", color: .orange, title: "Tác vụ cần xử lý", value: data.jobIssues.isEmpty ? "Không có lỗi" : "\(data.jobIssues.count) tác vụ")
                }
                NavigationLink {
                    SGEncryptedBackupView(onExport: actions.onExportEncryptedBackup, onPreview: actions.onPreviewEncryptedBackup, onRestore: actions.onRestoreEncryptedBackup)
                } label: {
                    SGMenuRow(systemImage: "lock.shield.fill", color: .indigo, title: "Sao lưu mã hoá", value: nil)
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
    public let actions: SGBusinessUIActions

    public init(data: SGBusinessHomeData, actions: SGBusinessUIActions = SGBusinessUIActions()) {
        self.data = data
        self.actions = actions
    }

    public var body: some View {
        NavigationView {
            SGBusinessSuiteHomeView(data: data, actions: actions)
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - CRM

public struct SGCRMView: View {
    @State private var customers: [SGCustomer]
    public let revenueTodayVND: Int
    public var onUpsertCustomer: ((SGCustomer) -> Void)?
    @State private var searchText = ""
    @State private var editingCustomer: SGCustomerEditItem?
    @State private var showingAdd = false
    @State private var errorMessage: String?

    public init(customers: [SGCustomer], revenueTodayVND: Int = 0, onUpsertCustomer: ((SGCustomer) -> Void)? = nil) {
        _customers = State(initialValue: customers)
        self.revenueTodayVND = revenueTodayVND
        self.onUpsertCustomer = onUpsertCustomer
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
            if let errorMessage {
                Section { SGErrorBanner(message: errorMessage) }
            }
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
                if customers.isEmpty {
                    SGEmptyState(systemImage: "person.2", title: "Chưa có khách hàng", message: "Bấm dấu + để thêm khách đầu tiên.")
                } else if filtered.isEmpty {
                    SGEmptyState(systemImage: "magnifyingglass", title: "Không tìm thấy", message: "Thử tên, số điện thoại hoặc nhãn khác.")
                } else {
                    ForEach(filtered, id: \.id) { customer in
                        Button { editingCustomer = SGCustomerEditItem(customer: customer) } label: {
                            SGCustomerRow(customer: customer)
                        }
                        .buttonStyle(.plain)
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
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showingAdd = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Thêm khách hàng")
            }
        }
        .sheet(isPresented: $showingAdd) {
            SGCustomerFormView(customer: nil) { save($0) }
        }
        .sheet(item: $editingCustomer) { item in
            SGCustomerFormView(customer: item.customer) { save($0) }
        }
    }

    private func save(_ customer: SGCustomer) {
        guard let onUpsertCustomer else {
            errorMessage = "Chưa nối lưu trữ CRM nên chưa lưu được khách."
            return
        }
        errorMessage = nil
        if let index = customers.firstIndex(where: { $0.id == customer.id }) {
            customers[index] = customer
        } else {
            customers.append(customer)
        }
        onUpsertCustomer(customer)
    }

    private func count(_ stage: SGCrmStage) -> Int {
        customers.filter { $0.stage == stage }.count
    }
}

struct SGCustomerEditItem: Identifiable {
    let customer: SGCustomer
    var id: UUID { customer.id }
}

struct SGCustomerFormView: View {
    let customer: SGCustomer?
    let onSave: (SGCustomer) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var phone: String
    @State private var tags: String
    @State private var stage: SGCrmStage
    @State private var optedOut: Bool
    @State private var errorMessage: String?

    init(customer: SGCustomer?, onSave: @escaping (SGCustomer) -> Void) {
        self.customer = customer
        self.onSave = onSave
        _name = State(initialValue: customer?.displayName ?? "")
        _phone = State(initialValue: customer?.phone ?? "")
        _tags = State(initialValue: customer?.tags.joined(separator: ", ") ?? "")
        _stage = State(initialValue: customer?.stage ?? .new)
        _optedOut = State(initialValue: customer?.optedOut ?? false)
    }

    var body: some View {
        NavigationView {
            Form {
                if let errorMessage { SGErrorBanner(message: errorMessage) }
                Section("Thông tin") {
                    TextField("Tên khách hàng", text: $name)
                    TextField("Số điện thoại", text: $phone)
                        .keyboardType(.phonePad)
                    TextField("Nhãn, cách nhau bằng dấu phẩy", text: $tags)
                }
                Section("Chăm sóc") {
                    Picker("Giai đoạn", selection: $stage) {
                        Text("Mới").tag(SGCrmStage.new)
                        Text("Tiềm năng").tag(SGCrmStage.potential)
                        Text("Đang tư vấn").tag(SGCrmStage.consulting)
                        Text("Đang chốt").tag(SGCrmStage.closing)
                        Text("Đã mua").tag(SGCrmStage.purchased)
                        Text("VIP").tag(SGCrmStage.vip)
                        Text("Ngừng chăm sóc").tag(SGCrmStage.dormant)
                    }
                    Toggle("Đã từ chối nhận tin", isOn: $optedOut)
                }
            }
            .navigationTitle(customer == nil ? "Thêm khách" : "Sửa khách")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Huỷ") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") { save() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func save() {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            errorMessage = "Nhập tên khách hàng trước khi lưu."
            return
        }
        var value = customer ?? SGCustomer(displayName: cleanName)
        value.displayName = cleanName
        let cleanPhone = phone.trimmingCharacters(in: .whitespacesAndNewlines)
        value.phone = cleanPhone.isEmpty ? nil : cleanPhone
        value.tags = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        value.stage = stage
        value.optedOut = optedOut
        onSave(value)
        dismiss()
    }
}


// MARK: - Tự động hoá & AI

public struct SGAutomationView: View {
    @State private var flags: SGFeatureFlags
    @State private var rules: [SGKeywordRule]
    public let ai: SGAiSummary
    public var onFlagsChanged: ((SGFeatureFlags) -> Void)?
    public var onRulesChanged: (([SGKeywordRule]) -> Void)?
    public var onAIConfigSaved: ((SGAIConfig, String) -> Void)?
    @State private var provider: SGAIProviderKind
    @State private var model: String
    @State private var endpoint: String
    @State private var apiKey = ""
    @State private var personaName: String
    @State private var shopName: String
    @State private var availableModels: [String] = []
    @State private var isTestingAI = false
    @State private var aiStatus: String?
    @State private var aiError: String?
    @State private var showingAddRule = false

    public init(
        flags: SGFeatureFlags,
        rules: [SGKeywordRule] = [],
        ai: SGAiSummary = SGAiSummary(),
        aiConfig: SGAIConfig? = nil,
        onFlagsChanged: ((SGFeatureFlags) -> Void)? = nil,
        onRulesChanged: (([SGKeywordRule]) -> Void)? = nil,
        onAIConfigSaved: ((SGAIConfig, String) -> Void)? = nil
    ) {
        _flags = State(initialValue: flags)
        _rules = State(initialValue: rules)
        self.ai = ai
        self.onFlagsChanged = onFlagsChanged
        self.onRulesChanged = onRulesChanged
        self.onAIConfigSaved = onAIConfigSaved
        _provider = State(initialValue: aiConfig?.provider ?? .openAI)
        _model = State(initialValue: aiConfig?.model ?? ai.modelName)
        _endpoint = State(initialValue: aiConfig?.endpoint ?? "")
        _personaName = State(initialValue: aiConfig?.personaName ?? "")
        _shopName = State(initialValue: aiConfig?.shopName ?? "")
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
                    SGEmptyState(systemImage: "text.bubble", title: "Chưa có luật nào", message: "Thêm luật hỏi giá, ship, bảo hành để trả lời cố định.")
                } else {
                    ForEach(rules.indices, id: \.self) { index in
                        Toggle(isOn: ruleBinding(index)) {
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
                Button {
                    showingAddRule = true
                } label: {
                    Label("Thêm luật", systemImage: "plus.circle.fill")
                }
            }

            Section("Kết nối AI") {
                Picker("Nhà cung cấp", selection: $provider) {
                    Text("OpenAI").tag(SGAIProviderKind.openAI)
                    Text("Gemini").tag(SGAIProviderKind.gemini)
                    Text("OpenRouter").tag(SGAIProviderKind.openRouter)
                    Text("DeepSeek").tag(SGAIProviderKind.deepSeek)
                    Text("Claude").tag(SGAIProviderKind.claude)
                    Text("Tuỳ chỉnh / 9Router").tag(SGAIProviderKind.custom)
                }
                if provider == .custom {
                    TextField("Địa chỉ API https://…", text: $endpoint)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                    if let warning = SGAIHTTPRequestBuilder.endpointWarning(config: currentConfig()) {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline).foregroundColor(.orange)
                    }
                }
                SecureField("API key", text: $apiKey)
                    .autocapitalization(.none)
                if availableModels.isEmpty {
                    TextField("Model, để trống để tự nhận", text: $model)
                        .autocapitalization(.none)
                } else {
                    Picker("Model", selection: $model) {
                        ForEach(availableModels, id: \.self) { item in
                            Text(item).tag(item)
                        }
                    }
                }
                TextField("Tên nhân viên AI", text: $personaName)
                TextField("Tên shop", text: $shopName)
                Button {
                    testAI()
                } label: {
                    HStack {
                        if isTestingAI { ProgressView() }
                        Text(isTestingAI ? "Đang kiểm tra…" : "Kiểm tra kết nối AI")
                    }
                }
                .disabled(isTestingAI)
                Button("Lưu cấu hình AI") { saveAI() }
                if let aiStatus {
                    Label(aiStatus, systemImage: "checkmark.circle.fill")
                        .font(.subheadline).foregroundColor(.green)
                }
                if let aiError {
                    SGErrorBanner(message: aiError)
                }
                SGValueRow(title: "Trạng thái đã lưu", value: ai.isConnected ? "Đã kết nối" : "Chưa kết nối")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Tự động hoá & AI")
        .sheet(isPresented: $showingAddRule) {
            SGKeywordRuleFormView { rule in
                guard let onRulesChanged else {
                    aiError = "Chưa nối lưu luật trả lời nên luật chưa được lưu."
                    return
                }
                rules.append(rule)
                onRulesChanged(rules)
            }
        }
    }

    private func currentConfig() -> SGAIConfig {
        SGAIConfig(
            provider: provider,
            model: model.trimmingCharacters(in: .whitespacesAndNewlines),
            endpoint: provider == .custom && !endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? endpoint.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
            personaName: personaName.trimmingCharacters(in: .whitespacesAndNewlines),
            shopName: shopName.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private func testAI() {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            aiStatus = nil
            aiError = "Nhập API key trước khi kiểm tra kết nối."
            return
        }
        isTestingAI = true
        aiStatus = nil
        aiError = nil
        let config = currentConfig()
        Task {
            let result = await SGAIHTTPTransport(apiKey: key).testConnection(config: config)
            await MainActor.run {
                isTestingAI = false
                availableModels = result.availableChatModels
                if result.isSuccess {
                    if let selected = result.selectedModel { model = selected }
                    aiStatus = "Kết nối thành công · \(result.latencyMs) ms"
                    aiError = nil
                } else {
                    aiStatus = nil
                    aiError = result.errorMessage ?? "Không kết nối được nhà cung cấp AI."
                }
            }
        }
    }

    private func saveAI() {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            aiError = "Nhập API key trước khi lưu cấu hình AI."
            return
        }
        if provider == .custom {
            let raw = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            let url = URL(string: raw)
            let isLocal = url?.host == "localhost" || url?.host == "127.0.0.1"
            guard let url, url.scheme == "https" || (url.scheme == "http" && isLocal), url.host != nil, url.user == nil, url.password == nil else {
                aiError = "Địa chỉ API tuỳ chỉnh phải là https:// hợp lệ để API key không lộ trên đường truyền."
                return
            }
        }
        guard let onAIConfigSaved else {
            aiError = "Chưa nối lưu cấu hình AI nên chưa lưu được."
            return
        }
        onAIConfigSaved(currentConfig(), key)
        aiStatus = "Đã gửi cấu hình để lưu vào Keychain."
        aiError = nil
    }

    private func binding(_ keyPath: WritableKeyPath<SGFeatureFlags, Bool>) -> Binding<Bool> {
        Binding(
            get: { flags[keyPath: keyPath] },
            set: { newValue in
                guard let onFlagsChanged else {
                    aiError = "Chưa nối lưu cấu hình tự động hoá nên thay đổi chưa được lưu."
                    return
                }
                flags[keyPath: keyPath] = newValue
                onFlagsChanged(flags)
            }
        )
    }

    private func ruleBinding(_ index: Int) -> Binding<Bool> {
        Binding(
            get: { rules.indices.contains(index) ? rules[index].enabled : false },
            set: { newValue in
                guard rules.indices.contains(index) else { return }
                guard let onRulesChanged else {
                    aiError = "Chưa nối lưu luật trả lời nên thay đổi chưa được lưu."
                    return
                }
                rules[index].enabled = newValue
                onRulesChanged(rules)
            }
        )
    }
}

struct SGKeywordRuleFormView: View {
    let onSave: (SGKeywordRule) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var keywords = ""
    @State private var reply = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationView {
            Form {
                if let errorMessage { SGErrorBanner(message: errorMessage) }
                Section("Khi khách nhắn chứa") {
                    TextField("Ví dụ: giá, bao nhiêu", text: $keywords)
                }
                Section("Trả lời cố định") {
                    TextEditor(text: $reply).frame(minHeight: 100)
                }
            }
            .navigationTitle("Thêm luật")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        let words = keywords.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !words.isEmpty, !text.isEmpty else {
                            errorMessage = "Nhập từ khoá và nội dung trả lời."
                            return
                        }
                        onSave(SGKeywordRule(id: UUID().uuidString, keywords: words, replyTemplate: text))
                        dismiss()
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}


// MARK: - Tài khoản

public struct SGAccountsView: View {
    @State private var accounts: [SGBusinessAccount]
    public let sentTodayByAccount: [String: Int]
    public var onAccountEnabledChanged: ((SGBusinessAccount, Bool) -> Void)?
    @State private var errorMessage: String?

    public init(accounts: [SGBusinessAccount], sentTodayByAccount: [String: Int] = [:], onAccountEnabledChanged: ((SGBusinessAccount, Bool) -> Void)? = nil) {
        _accounts = State(initialValue: accounts)
        self.sentTodayByAccount = sentTodayByAccount
        self.onAccountEnabledChanged = onAccountEnabledChanged
    }

    public var body: some View {
        List {
            Section {
                Text("Mỗi nick một phiên, một proxy và giới hạn riêng. Proxy lỗi thì nick tự tạm dừng.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            if let errorMessage {
                Section { SGErrorBanner(message: errorMessage) }
            }
            Section("Tài khoản") {
                if accounts.isEmpty {
                    SGEmptyState(systemImage: "person.crop.circle.badge.plus", title: "Chưa có tài khoản", message: "Kết nối Zalo/Facebook để nick xuất hiện tại đây.")
                } else {
                    ForEach(accounts.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 8) {
                            SGAccountRow(
                                account: accounts[index],
                                sentToday: sentTodayByAccount[accounts[index].key.description] ?? 0
                            )
                            if accounts[index].state == .active || accounts[index].state == .paused {
                                Toggle("Cho nick hoạt động", isOn: accountBinding(index))
                            } else {
                                Text("Nick đang ở trạng thái cần xử lý nên chưa bật/tắt tại đây được.")
                                    .font(.caption).foregroundColor(.orange)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Tài khoản")
    }

    private func accountBinding(_ index: Int) -> Binding<Bool> {
        Binding(
            get: { accounts.indices.contains(index) && accounts[index].state == .active },
            set: { enabled in
                guard accounts.indices.contains(index) else { return }
                guard let onAccountEnabledChanged else {
                    errorMessage = "Chưa nối lưu trạng thái nick nên chưa đổi được."
                    return
                }
                errorMessage = nil
                accounts[index].state = enabled ? .active : .paused
                onAccountEnabledChanged(accounts[index], enabled)
            }
        )
    }
}


// MARK: - Proxy

public struct SGProxyView: View {
    @State private var proxies: [SGProxySummary]
    public var onCheckProxy: ((String) async -> SGProxySummary?)?
    @State private var checkingIDs: Set<String> = []
    @State private var errorMessage: String?

    public init(proxies: [SGProxySummary], onCheckProxy: ((String) async -> SGProxySummary?)? = nil) {
        _proxies = State(initialValue: proxies)
        self.onCheckProxy = onCheckProxy
    }

    public var body: some View {
        List {
            Section {
                Text("Một nick gắn ổn định với một proxy. Proxy mất kết nối thì nick dừng, không chạy bằng IP thật.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            if let errorMessage {
                Section { SGErrorBanner(message: errorMessage) }
            }
            Section("Proxy") {
                if proxies.isEmpty {
                    SGEmptyState(systemImage: "network", title: "Chưa có proxy", message: "Thêm proxy và gắn cho từng nick trước khi chạy automation.")
                } else {
                    ForEach(proxies.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(proxies[index].name).font(.headline)
                                Spacer()
                                Text(proxies[index].isHealthy ? "Ổn định" : "Lỗi")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(proxies[index].isHealthy ? .green : .orange)
                            }
                            Text(detail(proxies[index]))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            if !proxies[index].accountNames.isEmpty {
                                Text("Đang dùng: \(proxies[index].accountNames.joined(separator: ", "))")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Button {
                                check(index)
                            } label: {
                                HStack {
                                    if checkingIDs.contains(proxies[index].id) { ProgressView() }
                                    Text(checkingIDs.contains(proxies[index].id) ? "Đang kiểm tra…" : "Kiểm tra proxy")
                                }
                            }
                            .disabled(checkingIDs.contains(proxies[index].id))
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Proxy")
    }

    private func check(_ index: Int) {
        guard proxies.indices.contains(index) else { return }
        guard let onCheckProxy else {
            errorMessage = "Chưa nối kiểm tra proxy thật nên chưa kiểm tra được."
            return
        }
        let id = proxies[index].id
        checkingIDs.insert(id)
        errorMessage = nil
        Task {
            let updated = await onCheckProxy(id)
            await MainActor.run {
                checkingIDs.remove(id)
                if let updated, let current = proxies.firstIndex(where: { $0.id == id }) {
                    proxies[current] = updated
                } else {
                    errorMessage = "Kiểm tra proxy thất bại. Nick liên quan vẫn tạm dừng."
                    if let current = proxies.firstIndex(where: { $0.id == id }) {
                        proxies[current].isHealthy = false
                    }
                }
            }
        }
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
    @State private var campaigns: [SGCampaignSummary]
    public let revenueTodayVND: Int
    public let accountNames: [String]
    public var onCreateCampaign: ((String, String, String) -> SGCampaignSummary?)?
    public var onCampaignRunningChanged: ((String, Bool) -> Void)?
    @State private var showingCreate = false
    @State private var errorMessage: String?

    public init(
        campaigns: [SGCampaignSummary],
        revenueTodayVND: Int = 0,
        accountNames: [String] = [],
        onCreateCampaign: ((String, String, String) -> SGCampaignSummary?)? = nil,
        onCampaignRunningChanged: ((String, Bool) -> Void)? = nil,
    ) {
        _campaigns = State(initialValue: campaigns)
        self.revenueTodayVND = revenueTodayVND
        self.accountNames = accountNames
        self.onCreateCampaign = onCreateCampaign
        self.onCampaignRunningChanged = onCampaignRunningChanged
    }

    public var body: some View {
        List {
            if let errorMessage {
                Section { SGErrorBanner(message: errorMessage) }
            }
            Section("Báo cáo hôm nay") {
                SGValueRow(title: "Doanh thu", value: SGMoneyFormat.vnd(revenueTodayVND))
                SGValueRow(title: "Đã gửi", value: "\(campaigns.reduce(0) { $0 + $1.sent })")
                SGValueRow(title: "Trả lời", value: "\(campaigns.reduce(0) { $0 + $1.replies })")
                SGValueRow(title: "Tạo đơn", value: "\(campaigns.reduce(0) { $0 + $1.orders })")
            }
            Section("Chiến dịch") {
                if campaigns.isEmpty {
                    SGEmptyState(systemImage: "megaphone", title: "Chưa có chiến dịch", message: "Tạo chiến dịch chỉ gửi cho khách đã đồng ý nhận tin.")
                } else {
                    ForEach(campaigns.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(campaigns[index].name).font(.headline)
                                Spacer()
                                Text(campaigns[index].isRunning ? "Đang chạy" : "Đã dừng")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(campaigns[index].isRunning ? .blue : .secondary)
                            }
                            Text(campaigns[index].accountName)
                                .font(.caption)
                                .foregroundColor(.secondary)
                            ProgressView(value: campaigns[index].progress)
                            Text("Đã gửi \(campaigns[index].sent)/\(campaigns[index].total) · Trả lời \(campaigns[index].replies) · Đơn \(campaigns[index].orders) · Lỗi \(campaigns[index].failures)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Button(campaigns[index].isRunning ? "Dừng chiến dịch" : "Chạy chiến dịch") {
                                setRunning(index, !campaigns[index].isRunning)
                            }
                            .foregroundColor(campaigns[index].isRunning ? .red : .blue)
                        }
                        .padding(.vertical, 2)
                    }
                }
                Button {
                    showingCreate = true
                } label: {
                    Label("Tạo chiến dịch", systemImage: "plus.circle.fill")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Chiến dịch & Báo cáo")
        .sheet(isPresented: $showingCreate) {
            SGCampaignFormView(accountNames: accountNames) { name, account, template in
                create(name: name, account: account, template: template)
            }
        }
    }

    private func create(name: String, account: String, template: String) {
        guard let onCreateCampaign else {
            errorMessage = "Chưa nối tạo chiến dịch thật nên chưa tạo được."
            return
        }
        guard let created = onCreateCampaign(name, account, template) else {
            errorMessage = "Không tạo được chiến dịch. Kiểm tra nick và khách đã đồng ý nhận tin."
            return
        }
        errorMessage = nil
        campaigns.insert(created, at: 0)
    }

    private func setRunning(_ index: Int, _ running: Bool) {
        guard campaigns.indices.contains(index) else { return }
        guard let onCampaignRunningChanged else {
            errorMessage = "Chưa nối điều khiển chiến dịch nên chưa đổi trạng thái được."
            return
        }
        errorMessage = nil
        campaigns[index].isRunning = running
        onCampaignRunningChanged(campaigns[index].id, running)
    }
}

struct SGCampaignFormView: View {
    let accountNames: [String]
    let onSave: (String, String, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var account: String
    @State private var template = ""
    @State private var errorMessage: String?

    init(accountNames: [String], onSave: @escaping (String, String, String) -> Void) {
        self.accountNames = accountNames
        self.onSave = onSave
        _account = State(initialValue: accountNames.first ?? "")
    }

    var body: some View {
        NavigationView {
            Form {
                if let errorMessage { SGErrorBanner(message: errorMessage) }
                Section("Chiến dịch") {
                    TextField("Tên chiến dịch", text: $name)
                    if accountNames.isEmpty {
                        Text("Chưa có nick để gửi. Kết nối tài khoản trước.")
                            .foregroundColor(.orange)
                    } else {
                        Picker("Nick gửi", selection: $account) {
                            ForEach(accountNames, id: \.self) { item in Text(item).tag(item) }
                        }
                    }
                }
                Section("Nội dung, dùng {ten} cho tên khách") {
                    TextEditor(text: $template).frame(minHeight: 110)
                }
                Section {
                    Text("Chỉ gửi cho khách đã đồng ý nhận tin, có trần ngày và giãn cách an toàn.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .navigationTitle("Tạo chiến dịch")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Tạo") {
                        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanTemplate = template.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleanName.isEmpty, !account.isEmpty, !cleanTemplate.isEmpty else {
                            errorMessage = "Nhập tên, chọn nick và nội dung chiến dịch."
                            return
                        }
                        onSave(cleanName, account, cleanTemplate)
                        dismiss()
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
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
