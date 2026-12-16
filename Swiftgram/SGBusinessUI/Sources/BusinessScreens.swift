import SwiftUI
import UIKit
import Display
import SGSwiftUI
import LegacyUI
import SGBusinessCore
import SGAIEngine
import SGUnifiedInbox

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
    public var host: String
    public var port: Int
    public var username: String?
    public var hasPassword: Bool
    public var countryCode: String?
    /// IP thoát đã ghim; khác IP này khi kiểm tra thì nick dừng (fail-closed).
    public var pinnedExitIP: String?
    /// Nick đang gắn proxy này, để gán/gỡ và cảnh báo dùng chung.
    public var assignedAccounts: [SGAccountKey]

    public init(
        id: String,
        name: String,
        kind: String = "SOCKS5",
        isHealthy: Bool,
        latencyMs: Int? = nil,
        exitIP: String? = nil,
        accountNames: [String] = [],
        host: String = "",
        port: Int = 0,
        username: String? = nil,
        hasPassword: Bool = false,
        countryCode: String? = nil,
        pinnedExitIP: String? = nil,
        assignedAccounts: [SGAccountKey] = []
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.isHealthy = isHealthy
        self.latencyMs = latencyMs
        self.exitIP = exitIP
        self.accountNames = accountNames
        self.host = host
        self.port = port
        self.username = username
        self.hasPassword = hasPassword
        self.countryCode = countryCode
        self.pinnedExitIP = pinnedExitIP
        self.assignedAccounts = assignedAccounts
    }

    /// Nhiều nick dùng chung một proxy: rủi ro liên kết nick, phải cảnh báo.
    public var isShared: Bool { assignedAccounts.count > 1 }
}

/// Dữ liệu form thêm/sửa proxy. Mật khẩu chỉ đi qua callback để tầng app
/// cất Keychain; để trống khi sửa nghĩa là giữ mật khẩu cũ.
public struct SGProxyFormData: Sendable, Equatable {
    public var id: String?
    public var name: String
    public var kind: String
    public var host: String
    public var port: Int
    public var username: String
    public var password: String
    public var countryCode: String

    public init(id: String? = nil, name: String, kind: String, host: String, port: Int,
                username: String = "", password: String = "", countryCode: String = "") {
        self.id = id
        self.name = name
        self.kind = kind
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.countryCode = countryCode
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
    public var consentRecords: [SGConsentRecord]
    public var orders: [SGOrder]
    public var payments: [SGPaymentRecord]
    public var shipments: [SGShipment]
    public var appointments: [SGAppointment]
    public var catalog: SGShopCatalog
    public var bankAccount: SGBankAccountConfig
    /// Kết nối API ngân hàng/vận chuyển cấu hình được (không chứa khoá).
    public var connectors: [SGConnectorSummary]
    public var conversations: [SGConversationSummary]
    /// Khoá Face ID/che đa nhiệm/trần cache/retention (Privacy.swift).
    public var privacy: SGPrivacySummary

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
        jobIssues: [SGJob] = [],
        consentRecords: [SGConsentRecord] = [],
        orders: [SGOrder] = [],
        payments: [SGPaymentRecord] = [],
        shipments: [SGShipment] = [],
        appointments: [SGAppointment] = [],
        catalog: SGShopCatalog = SGShopCatalog(),
        bankAccount: SGBankAccountConfig = SGBankAccountConfig(),
        connectors: [SGConnectorSummary] = [],
        conversations: [SGConversationSummary] = [],
        privacy: SGPrivacySummary = SGPrivacySummary()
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
        self.consentRecords = consentRecords
        self.orders = orders
        self.payments = payments
        self.shipments = shipments
        self.appointments = appointments
        self.catalog = catalog
        self.bankAccount = bankAccount
        self.connectors = connectors
        self.conversations = conversations
        self.privacy = privacy
    }

    public var followUpCount: Int {
        let now = Date()
        let endOfToday = Calendar.current.date(
            byAdding: .day, value: 1,
            to: Calendar.current.startOfDay(for: now)) ?? now
        var customerIDs = Set(customers.compactMap { customer -> UUID? in
            guard let due = customer.nextFollowUpAt, due <= now,
                  !customer.optedOut else { return nil }
            return customer.id
        })
        // Lịch hẹn quá hạn/trong hôm nay cũng là việc cần chăm, tính theo
        // khách để một khách nhiều lịch không làm badge phình.
        for appointment in appointments
        where !appointment.isDone && appointment.dueAt < endOfToday {
            customerIDs.insert(appointment.customerID)
        }
        return customerIDs.count
    }

    public var failedProxyCount: Int { proxies.filter { !$0.isHealthy }.count }
    public var externalAccountCount: Int {
        accounts.filter { $0.key.platform != .telegram }.count
    }
}


/// Callback thao tác thật do tầng app/storage cung cấp. View cập nhật lạc quan
/// rồi gọi callback để lưu; callback nil thì hiện lỗi rõ, không giả vờ đã lưu.
public struct SGBusinessUIActions {
    public var onRefreshData: (() async -> SGBusinessHomeData?)?
    public var onFlagsChanged: ((SGFeatureFlags) -> Void)?
    public var onRulesChanged: (([SGKeywordRule]) -> Void)?
    public var onAIConfigSaved: ((SGAIConfig, String) -> Void)?
    public var onUpsertCustomer: ((SGCustomer) -> Void)?
    public var onAccountEnabledChanged: ((SGBusinessAccount, Bool) -> Void)?
    public var onCheckProxy: ((String) async -> SGProxySummary?)?
    public var onSaveProxy: ((SGProxyFormData) -> (SGProxySummary?, String?))?
    public var onDeleteProxy: ((String) -> String?)?
    /// Gán proxy cho nick; profileID nil là gỡ gán. Trả danh sách proxy mới.
    public var onAssignProxy: ((String?, SGAccountKey) -> ([SGProxySummary]?, String?))?
    public var onResetProxyPin: ((String) -> (SGProxySummary?, String?))?
    public var onConsentChanged: ((SGConsentRecord) -> String?)?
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
    public var onBeginZaloQR: ((String, String?, Bool) async -> (SGZaloConnectionSummary?, String?))?
    public var onPollZaloQR: ((SGAccountKey) async -> (SGZaloConnectionSummary?, String?))?
    public var onRestartZaloQR: ((SGAccountKey) async -> (SGZaloConnectionSummary?, String?))?
    public var onLogoutZalo: ((SGAccountKey) -> String?)?
    public var onDeleteZaloAccount: ((SGAccountKey) -> String?)?
    public var onSaveOrder: ((SGOrder) -> SGCRMActionResult)?
    public var onDeleteOrder: ((UUID) -> SGCRMActionResult)?
    public var onSavePayment: ((SGPaymentRecord) -> SGCRMActionResult)?
    public var onDeletePayment: ((UUID) -> SGCRMActionResult)?
    public var onSaveShipment: ((SGShipment) -> SGCRMActionResult)?
    public var onDeleteShipment: ((UUID) -> SGCRMActionResult)?
    public var onSaveAppointment: ((SGAppointment) async -> SGCRMActionResult)?
    public var onDeleteAppointment: ((UUID) -> SGCRMActionResult)?
    public var onSaveCatalog: ((SGShopCatalog) -> SGCRMActionResult)?
    public var onSaveBankAccount: ((SGBankAccountConfig) -> String?)?
    /// Lưu kết nối ngân hàng/vận chuyển; khoá đi thẳng vào Keychain ở
    /// tầng app, trả lỗi (nếu có) + danh sách kết nối mới nhất.
    public var onSaveConnector: ((SGExternalConnectorConfig, String, String) -> (String?, [SGConnectorSummary]))?
    public var onDeleteConnector: ((UUID) -> (String?, [SGConnectorSummary]))?
    /// Đồng bộ ngay; trả tổng kết + tiền/vận đơn/kết nối mới nhất để
    /// giao diện cập nhật đúng dữ liệu vừa ghi.
    public var onSyncConnector: ((UUID) async -> (SGConnectorSyncSummary, [SGPaymentRecord], [SGShipment], [SGConnectorSummary]))?
    /// Kiểm tra kết nối không ghi dữ liệu (mã vận đơn mẫu cho hãng).
    public var onTestConnector: ((UUID, String) async -> SGConnectorSyncSummary)?
    public var onMergeCustomers: ((UUID, UUID) -> SGCRMActionResult)?
    public var onImportCustomers: ((SGImportExport.ImportResult) -> SGCRMImportSummary)?
    /// Provider chat Zalo/Fanpage do tầng app cấp (lịch sử/gửi/AI/đã đọc).
    public var chatActions: SGChatActions?
    public var chatSendBlockedReason: ((SGConversationSummary) -> String?)?
    /// Provider transport nhóm theo nick; nil = nền tảng chưa nối thật.
    public var groupTransportProvider: ((SGBusinessAccount) -> (any SGGroupTransport)?)?
    public var onGroupInviteReport: ((SGBusinessAccount, SGGroupInviteRunReport) -> Void)?
    public var groupConsentProvider: ((SGBusinessAccount) -> Set<UUID>)?
    public var groupCustomerIDProvider: ((SGBusinessAccount, String) -> UUID?)?
    public var groupInvitedTodayProvider: ((SGBusinessAccount) -> Int)?
    /// Xác thực mở khoá Business Suite; trả nil khi thành công.
    public var onUnlockBusinessSuite: (() async -> String?)?
    /// Bật/tắt khoá Face ID/mật mã (tầng app xác thực trước khi đổi).
    public var onSetAppLockEnabled: ((Bool) async -> String?)?
    /// Lưu cài đặt quyền riêng tư (trừ bật/tắt khoá) + áp dụng ngay.
    public var onPrivacySettingsChanged: ((SGPrivacySettings) -> SGPrivacySummary?)?
    public var onClearMediaCache: (() -> SGPrivacySummary?)?
    public var onApplyHistoryRetention: (() -> SGHistoryPruneResult?)?
    /// Xoá toàn bộ dữ liệu Business; tham số là cụm từ xác nhận đã gõ.
    public var onWipeAllBusinessData: (@Sendable (String) -> String?)?
    /// Dữ liệu ảnh avatar từ cache có trần dung lượng của tầng app.
    public var avatarImageDataProvider: ((SGConversationSummary) -> Data?)?
    /// Thumbnail media đến theo đúng nick/Page; nil thì UI hiện placeholder, không tải thẳng CDN.
    public var mediaThumbnailDataProvider: ((SGConversationSummary, URL) -> Data?)?

    public init(
        onRefreshData: (() async -> SGBusinessHomeData?)? = nil,
        onFlagsChanged: ((SGFeatureFlags) -> Void)? = nil,
        onRulesChanged: (([SGKeywordRule]) -> Void)? = nil,
        onAIConfigSaved: ((SGAIConfig, String) -> Void)? = nil,
        onUpsertCustomer: ((SGCustomer) -> Void)? = nil,
        onAccountEnabledChanged: ((SGBusinessAccount, Bool) -> Void)? = nil,
        onCheckProxy: ((String) async -> SGProxySummary?)? = nil,
        onSaveProxy: ((SGProxyFormData) -> (SGProxySummary?, String?))? = nil,
        onDeleteProxy: ((String) -> String?)? = nil,
        onAssignProxy: ((String?, SGAccountKey) -> ([SGProxySummary]?, String?))? = nil,
        onResetProxyPin: ((String) -> (SGProxySummary?, String?))? = nil,
        onConsentChanged: ((SGConsentRecord) -> String?)? = nil,
        onCreateCampaign: ((String, String, String) -> SGCampaignSummary?)? = nil,
        onCampaignRunningChanged: ((String, Bool) -> Void)? = nil,
        onExportEncryptedBackup: ((String) async -> (Data?, String?))? = nil,
        onPreviewEncryptedBackup: ((Data, String) async -> (SGEncryptedBackupPreview?, String?))? = nil,
        onRestoreEncryptedBackup: ((SGBusinessBackup) -> String?)? = nil,
        onSaveFanpageConnection: ((String, String, String) -> String?)? = nil,
        onConnectFanpage: (() async -> (SGFanpageConnectionSummary?, String?))? = nil,
        onSelectFanpagePage: ((String) async -> (SGFanpageConnectionSummary?, String?))? = nil,
        onDisconnectFanpage: (() -> (SGFanpageConnectionSummary?, String?))? = nil,
        onBeginZaloQR: ((String, String?, Bool) async -> (SGZaloConnectionSummary?, String?))? = nil,
        onPollZaloQR: ((SGAccountKey) async -> (SGZaloConnectionSummary?, String?))? = nil,
        onRestartZaloQR: ((SGAccountKey) async -> (SGZaloConnectionSummary?, String?))? = nil,
        onLogoutZalo: ((SGAccountKey) -> String?)? = nil,
        onDeleteZaloAccount: ((SGAccountKey) -> String?)? = nil,
        onResolveJobIssue: ((UUID, SGJobManualResolution) -> String?)? = nil,
        onSaveOrder: ((SGOrder) -> SGCRMActionResult)? = nil,
        onDeleteOrder: ((UUID) -> SGCRMActionResult)? = nil,
        onSavePayment: ((SGPaymentRecord) -> SGCRMActionResult)? = nil,
        onDeletePayment: ((UUID) -> SGCRMActionResult)? = nil,
        onSaveShipment: ((SGShipment) -> SGCRMActionResult)? = nil,
        onDeleteShipment: ((UUID) -> SGCRMActionResult)? = nil,
        onSaveAppointment: ((SGAppointment) async -> SGCRMActionResult)? = nil,
        onDeleteAppointment: ((UUID) -> SGCRMActionResult)? = nil,
        onSaveCatalog: ((SGShopCatalog) -> SGCRMActionResult)? = nil,
        onSaveBankAccount: ((SGBankAccountConfig) -> String?)? = nil,
        onSaveConnector: ((SGExternalConnectorConfig, String, String) -> (String?, [SGConnectorSummary]))? = nil,
        onDeleteConnector: ((UUID) -> (String?, [SGConnectorSummary]))? = nil,
        onSyncConnector: ((UUID) async -> (SGConnectorSyncSummary, [SGPaymentRecord], [SGShipment], [SGConnectorSummary]))? = nil,
        onTestConnector: ((UUID, String) async -> SGConnectorSyncSummary)? = nil,
        onMergeCustomers: ((UUID, UUID) -> SGCRMActionResult)? = nil,
        onImportCustomers: ((SGImportExport.ImportResult) -> SGCRMImportSummary)? = nil,
        chatActions: SGChatActions? = nil,
        chatSendBlockedReason: ((SGConversationSummary) -> String?)? = nil,
        groupTransportProvider: ((SGBusinessAccount) -> (any SGGroupTransport)?)? = nil,
        onGroupInviteReport: ((SGBusinessAccount, SGGroupInviteRunReport) -> Void)? = nil,
        groupConsentProvider: ((SGBusinessAccount) -> Set<UUID>)? = nil,
        groupCustomerIDProvider: ((SGBusinessAccount, String) -> UUID?)? = nil,
        groupInvitedTodayProvider: ((SGBusinessAccount) -> Int)? = nil,
        onUnlockBusinessSuite: (() async -> String?)? = nil,
        onSetAppLockEnabled: ((Bool) async -> String?)? = nil,
        onPrivacySettingsChanged: ((SGPrivacySettings) -> SGPrivacySummary?)? = nil,
        onClearMediaCache: (() -> SGPrivacySummary?)? = nil,
        onApplyHistoryRetention: (() -> SGHistoryPruneResult?)? = nil,
        onWipeAllBusinessData: (@Sendable (String) -> String?)? = nil,
        avatarImageDataProvider: ((SGConversationSummary) -> Data?)? = nil,
        mediaThumbnailDataProvider: ((SGConversationSummary, URL) -> Data?)? = nil
    ) {
        self.onRefreshData = onRefreshData
        self.onFlagsChanged = onFlagsChanged
        self.onRulesChanged = onRulesChanged
        self.onAIConfigSaved = onAIConfigSaved
        self.onUpsertCustomer = onUpsertCustomer
        self.onAccountEnabledChanged = onAccountEnabledChanged
        self.onCheckProxy = onCheckProxy
        self.onSaveProxy = onSaveProxy
        self.onDeleteProxy = onDeleteProxy
        self.onAssignProxy = onAssignProxy
        self.onResetProxyPin = onResetProxyPin
        self.onConsentChanged = onConsentChanged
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
        self.onBeginZaloQR = onBeginZaloQR
        self.onPollZaloQR = onPollZaloQR
        self.onRestartZaloQR = onRestartZaloQR
        self.onLogoutZalo = onLogoutZalo
        self.onDeleteZaloAccount = onDeleteZaloAccount
        self.onSaveOrder = onSaveOrder
        self.onDeleteOrder = onDeleteOrder
        self.onSavePayment = onSavePayment
        self.onDeletePayment = onDeletePayment
        self.onSaveShipment = onSaveShipment
        self.onDeleteShipment = onDeleteShipment
        self.onSaveAppointment = onSaveAppointment
        self.onDeleteAppointment = onDeleteAppointment
        self.onSaveCatalog = onSaveCatalog
        self.onSaveBankAccount = onSaveBankAccount
        self.onSaveConnector = onSaveConnector
        self.onDeleteConnector = onDeleteConnector
        self.onSyncConnector = onSyncConnector
        self.onTestConnector = onTestConnector
        self.onMergeCustomers = onMergeCustomers
        self.onImportCustomers = onImportCustomers
        self.chatActions = chatActions
        self.chatSendBlockedReason = chatSendBlockedReason
        self.groupTransportProvider = groupTransportProvider
        self.onGroupInviteReport = onGroupInviteReport
        self.groupConsentProvider = groupConsentProvider
        self.groupCustomerIDProvider = groupCustomerIDProvider
        self.groupInvitedTodayProvider = groupInvitedTodayProvider
        self.onUnlockBusinessSuite = onUnlockBusinessSuite
        self.onSetAppLockEnabled = onSetAppLockEnabled
        self.onPrivacySettingsChanged = onPrivacySettingsChanged
        self.onClearMediaCache = onClearMediaCache
        self.onApplyHistoryRetention = onApplyHistoryRetention
        self.onWipeAllBusinessData = onWipeAllBusinessData
        self.avatarImageDataProvider = avatarImageDataProvider
        self.mediaThumbnailDataProvider = mediaThumbnailDataProvider
    }
}

struct SGEmptyState: View {
    let systemImage: String
    let title: String
    let message: String
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage).font(.title2).foregroundColor(.secondary)
                .accessibilityHidden(true)
            Text(title).font(.headline)
            Text(message).font(.subheadline).foregroundColor(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 16)
        .accessibilityElement(children: .combine)
    }
}

struct SGErrorBanner: View {
    let message: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange).accessibilityHidden(true)
            Text(message).font(.subheadline).foregroundColor(.primary)
        }
        .accessibilityElement(children: .combine)
        .onAppear { announce() }
        .onChange(of: message) { _ in announce() }
    }

    private func announce() {
        UIAccessibility.post(notification: .announcement, argument: message)
    }
}

// MARK: - Trang chủ Business Suite (mở từ Cài đặt)

public struct SGBusinessSuiteHomeView: View {
    @State private var data: SGBusinessHomeData
    @State private var isRefreshing = false
    @State private var refreshError: String?
    public let actions: SGBusinessUIActions
    public weak var wrapperController: LegacyController?
    /// Báo cài đặt quyền riêng tư mới lên cổng khoá ở root view.
    public var onPrivacySummaryChanged: ((SGPrivacySummary) -> Void)?

    public init(data: SGBusinessHomeData, actions: SGBusinessUIActions = SGBusinessUIActions(), wrapperController: LegacyController? = nil, onPrivacySummaryChanged: ((SGPrivacySummary) -> Void)? = nil) {
        _data = State(initialValue: data)
        self.actions = actions
        self.wrapperController = wrapperController
        self.onPrivacySummaryChanged = onPrivacySummaryChanged
    }

    private func refresh() async {
        guard let onRefreshData = actions.onRefreshData, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        if let updated = await onRefreshData() {
            data = updated
            refreshError = nil
        } else {
            refreshError = "Chưa làm mới được dữ liệu. Kiểm tra kết nối rồi kéo xuống thử lại."
        }
    }

    public var body: some View {
        List {
            if let refreshError {
                Section { SGErrorBanner(message: refreshError) }
            }
            Section("Business Suite") {
                NavigationLink {
                    SGUnifiedInboxView(
                        container: SGUnifiedInboxContainer(
                            store: SGUnifiedInboxStore(items: data.conversations)),
                        onSelect: { _ in },
                        onRefresh: {
                            guard let updated = await actions.onRefreshData?() else { return nil }
                            data = updated
                            return SGUnifiedInboxContainer(
                                store: SGUnifiedInboxStore(items: updated.conversations))
                        },
                        avatarImageProvider: actions.avatarImageDataProvider.map { provider in
                            { summary in provider(summary).flatMap { UIImage(data: $0) } }
                        },
                        mediaThumbnailProvider: actions.mediaThumbnailDataProvider.map { provider in
                            { summary, url in provider(summary, url).flatMap { UIImage(data: $0) } }
                        },
                        chatActions: actions.chatActions,
                        // Mẫu nhanh lấy từ rules hiện tại của dữ liệu,
                        // không chụp cứng lúc tạo uiActions (sửa luật
                        // trong cùng phiên phải thấy ngay).
                        chatQuickReplies: SGChatQuickReply.from(rules: data.rules),
                        chatAccountNameProvider: { key in
                            data.accounts.first(where: { $0.key == key })?.displayName
                        },
                        chatSendBlockedReasonProvider: actions.chatSendBlockedReason)
                        .navigationTitle("Hộp thư chung")
                } label: {
                    SGMenuRow(
                        systemImage: "tray.full.fill",
                        color: .indigo,
                        title: "Hộp thư chung",
                        value: data.conversations.contains(where: { $0.unreadCount > 0 })
                            ? "\(data.conversations.reduce(0) { $0 + $1.unreadCount }) chưa đọc" : nil
                    )
                }
                NavigationLink {
                    SGCRMView(customers: data.customers, revenueTodayVND: data.revenueTodayVND, accounts: data.accounts, consentRecords: data.consentRecords, orders: data.orders, payments: data.payments, shipments: data.shipments, appointments: data.appointments, catalog: data.catalog, bankAccount: data.bankAccount, connectors: data.connectors, onUpsertCustomer: actions.onUpsertCustomer, onConsentChanged: actions.onConsentChanged, actions: actions)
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
                    SGAccountsView(accounts: data.accounts, sentTodayByAccount: data.sentTodayByAccount, proxies: data.proxies, fanpageConnection: data.fanpageConnection, onAccountEnabledChanged: actions.onAccountEnabledChanged, actions: actions)
                } label: {
                    SGMenuRow(
                        systemImage: "person.crop.circle.badge.checkmark",
                        color: Color(red: 0, green: 0.41, blue: 1),
                        title: "Tài khoản",
                        value: "\(data.accounts.count) nick"
                    )
                }
                NavigationLink {
                    SGProxyView(proxies: data.proxies, accounts: data.accounts, onCheckProxy: actions.onCheckProxy, onSaveProxy: actions.onSaveProxy, onDeleteProxy: actions.onDeleteProxy, onAssignProxy: actions.onAssignProxy, onResetProxyPin: actions.onResetProxyPin)
                } label: {
                    SGMenuRow(
                        systemImage: "network",
                        color: .green,
                        title: "Proxy từng tài khoản",
                        value: data.failedProxyCount > 0 ? "\(data.failedProxyCount) lỗi" : "Ổn định"
                    )
                }
                NavigationLink {
                    SGGroupsView(
                        accounts: data.accounts,
                        transportProvider: { account in
                            actions.groupTransportProvider?(account)
                        },
                        consentProvider: { account in
                            actions.groupConsentProvider?(account) ?? []
                        },
                        customerIDProvider: { account, remoteID in
                            actions.groupCustomerIDProvider?(account, remoteID)
                        },
                        invitedTodayProvider: { account in
                            actions.groupInvitedTodayProvider?(account) ?? 0
                        },
                        onInviteReport: { account, report in
                            actions.onGroupInviteReport?(account, report)
                        })
                } label: {
                    SGMenuRow(systemImage: "person.3.fill", color: .teal, title: "Nhóm", value: nil)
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

            Section("Hiển thị") {
                Toggle("Hiện tab CRM ở thanh dưới", isOn: Binding(
                    get: { data.flags.crmBottomTab },
                    set: { newValue in
                        guard let onFlagsChanged = actions.onFlagsChanged else {
                            refreshError = "Chưa nối lưu cấu hình nên lựa chọn chưa được lưu."
                            return
                        }
                        var flags = data.flags
                        flags.crmBottomTab = newValue
                        data.flags = flags
                        onFlagsChanged(flags)
                        NotificationCenter.default.post(name: .sgCRMTabPreferenceChanged, object: nil)
                    }
                ))
                Text("Mặc định tắt để giữ thanh tab gốc. Bật lên sẽ thêm tab CRM; tắt đi chỉ ẩn tab, dữ liệu CRM vẫn giữ nguyên.")
                    .font(.caption).foregroundColor(.secondary)
            }

            Section("Vận hành") {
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
                NavigationLink {
                    SGPrivacySettingsView(summary: data.privacy, actions: actions) { summary in
                        data.privacy = summary
                        onPrivacySummaryChanged?(summary)
                    }
                } label: {
                    SGMenuRow(
                        systemImage: "lock.shield.fill",
                        color: .blue,
                        title: "Quyền riêng tư & dữ liệu",
                        value: data.privacy.settings.appLockEnabled ? "Đã khoá" : nil)
                }
                NavigationLink {
                    SGLegalView()
                } label: {
                    SGMenuRow(systemImage: "doc.text.fill", color: .gray, title: "Điều khoản & Quyền riêng tư", value: nil)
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
        .refreshable { await refresh() }
        .onAppear { Task { await refresh() } }
        .navigationTitle("Business Suite")
        .navigationBarTitleDisplayMode(.inline)
        .tgNavigationBackButton(wrapperController: wrapperController)
    }
}

/// Bản bọc có điều hướng riêng, tiện cho xem trước và nhúng từ UIKit.
///
/// Cổng khoá Business Suite nằm ở `SGBusinessLockGateView`: bật khoá
/// Face ID/mật mã thì mở Business Suite (từ Cài đặt hoặc tab CRM) phải
/// xác thực trước khi thấy dữ liệu; rời app quá thời gian ân hạn cũng
/// khoá lại. Khi app không còn ở tiền cảnh, lớp che phủ kín nội dung
/// để ảnh màn hình đa nhiệm không lộ CRM (tầng app còn một lớp phủ
/// UIKit trên toàn cửa sổ cho cả phần ngoài Business Suite).
public struct SGBusinessSuiteRootView: View {
    public let data: SGBusinessHomeData
    public let actions: SGBusinessUIActions
    public weak var wrapperController: LegacyController?

    @State private var privacySettings: SGPrivacySettings

    public init(data: SGBusinessHomeData, actions: SGBusinessUIActions = SGBusinessUIActions(), wrapperController: LegacyController? = nil) {
        self.data = data
        self.actions = actions
        self.wrapperController = wrapperController
        _privacySettings = State(initialValue: data.privacy.settings)
    }

    public var body: some View {
        SGBusinessLockGateView(
            privacy: data.privacy,
            settings: privacySettings,
            onUnlock: actions.onUnlockBusinessSuite
        ) { _ in
            NavigationView {
                SGBusinessSuiteHomeView(data: data, actions: actions, wrapperController: wrapperController) { summary in
                    privacySettings = summary.settings
                }
            }
            .navigationViewStyle(.stack)
        }
    }
}

/// Gốc màn chat mở thẳng từ tab Chat (chạm dòng Zalo/Facebook): vào
/// đúng hội thoại đó, KHÔNG qua trang chủ Business Suite/Hộp thư
/// chung. Quay lại một cấp là về tab Chat vì controller này được push
/// thẳng lên ngăn xếp của tab Chat và nút quay lại của wrapper
/// (`tgNavigationBackButton`, cùng cơ chế trang chủ Business Suite)
/// pop đúng controller này; không có cấp trung gian nào để lùi nhầm.
///
/// Vẫn qua cổng khoá như Business Suite: bật khoá Face ID/mật mã thì
/// phải xác thực trước khi thấy lịch sử/gửi tin, mở thẳng từ tab Chat
/// không vòng qua khoá. Đang khoá lúc mới mở thì chưa dựng màn chat
/// (chưa nạp lịch sử, chưa đánh dấu đã đọc); đã mở rồi mà khoá lại
/// khi rời app thì giữ nguyên màn chat dưới lớp khoá để không mất
/// nội dung đang soạn.
public struct SGExternalChatRootView: View {
    public let summary: SGConversationSummary
    public let data: SGBusinessHomeData
    public let actions: SGBusinessUIActions
    public weak var wrapperController: LegacyController?

    @State private var hasOpenedChat: Bool

    public init(
        summary: SGConversationSummary,
        data: SGBusinessHomeData = SGBusinessHomeData(),
        actions: SGBusinessUIActions = SGBusinessUIActions(),
        wrapperController: LegacyController? = nil
    ) {
        // Tóm tắt mới nhất trong dữ liệu (nếu còn) thắng bản chụp ở
        // dòng vừa chạm: tên/chưa đọc/cần trả lời không bị cũ.
        self.summary = data.conversations.first(where: { $0.key == summary.key }) ?? summary
        self.data = data
        self.actions = actions
        self.wrapperController = wrapperController
        _hasOpenedChat = State(initialValue: !data.privacy.lockRequiredAtEntry)
    }

    public var body: some View {
        SGBusinessLockGateView(
            privacy: data.privacy,
            settings: data.privacy.settings,
            onUnlock: actions.onUnlockBusinessSuite
        ) { isLocked in
            Group {
                if isLocked && !hasOpenedChat {
                    Color(UIColor.systemBackground)
                        .ignoresSafeArea()
                } else {
                    NavigationView {
                        SGExternalChatView(
                            summary: summary,
                            accountName: data.accounts
                                .first(where: { $0.key == summary.key.account })?.displayName,
                            actions: actions.chatActions ?? SGChatActions(),
                            quickReplies: SGChatQuickReply.from(rules: data.rules),
                            sendBlockedReason: actions.chatSendBlockedReason?(summary),
                            avatarImageProvider: actions.avatarImageDataProvider.map { provider in
                                { summary in provider(summary).flatMap { UIImage(data: $0) } }
                            },
                            mediaThumbnailProvider: actions.mediaThumbnailDataProvider.map { provider in
                                { summary, url in provider(summary, url).flatMap { UIImage(data: $0) } }
                            },
                            // Push thẳng từ tab Chat: không nút Đóng của
                            // sheet, quay lại bằng nút của wrapper.
                            onCancel: nil
                        )
                        .tgNavigationBackButton(wrapperController: wrapperController)
                    }
                    .navigationViewStyle(.stack)
                }
            }
            .onChange(of: isLocked) { locked in
                if !locked { hasOpenedChat = true }
            }
        }
    }
}

/// Cổng khoá dùng chung cho trang chủ Business Suite và màn chat mở
/// thẳng từ tab Chat. Nội dung nhận trạng thái khoá hiện tại để tự
/// quyết định dựng sớm hay chờ mở khoá; cổng tự che + khoá chạm/
/// VoiceOver, tự xin xác thực khi mở và khi quay lại tiền cảnh quá
/// thời gian ân hạn, và tự mở khi người dùng tắt khoá trong cài đặt
/// quyền riêng tư (settings mới truyền vào qua `settings`).
struct SGBusinessLockGateView<Content: View>: View {
    let privacy: SGPrivacySummary
    let settings: SGPrivacySettings
    let onUnlock: (() async -> String?)?
    @ViewBuilder let content: (Bool) -> Content

    @Environment(\.scenePhase) private var scenePhase
    @State private var isLocked: Bool
    @State private var isUnlocking = false
    @State private var unlockError: String?
    @State private var backgroundedAt: Date?

    init(
        privacy: SGPrivacySummary,
        settings: SGPrivacySettings,
        onUnlock: (() async -> String?)?,
        @ViewBuilder content: @escaping (Bool) -> Content
    ) {
        self.privacy = privacy
        self.settings = settings
        self.onUnlock = onUnlock
        self.content = content
        _isLocked = State(initialValue: privacy.lockRequiredAtEntry)
    }

    private var shouldCover: Bool {
        let visibility: SGAppVisibility
        switch scenePhase {
        case .active: visibility = .active
        case .inactive: visibility = .inactive
        case .background: visibility = .background
        @unknown default: visibility = .inactive
        }
        return SGPrivacyPolicy.shouldCover(
            settings: settings, visibility: visibility, isLocked: isLocked)
    }

    var body: some View {
        ZStack {
            content(isLocked)
                // Đang khoá thì nội dung dưới không nhận chạm và không
                // đọc được bằng VoiceOver qua lớp khoá.
                .disabled(isLocked)
                .accessibilityHidden(isLocked)

            if isLocked {
                lockScreen
            }
            if shouldCover {
                SGPrivacyCoverView()
            }
        }
        .onAppear {
            if isLocked { unlock() }
        }
        .onChange(of: settings.appLockEnabled) { enabled in
            if !enabled {
                isLocked = false
                backgroundedAt = nil
            }
        }
        .onChange(of: scenePhase) { phase in
            switch phase {
            case .inactive, .background:
                if backgroundedAt == nil { backgroundedAt = Date() }
            case .active:
                relockIfNeeded()
            @unknown default:
                break
            }
        }
    }

    /// Quay lại tiền cảnh: rời quá thời gian ân hạn thì khoá lại.
    private func relockIfNeeded() {
        guard settings.appLockEnabled, !isLocked,
              let backgroundedAt else { return }
        if SGPrivacyPolicy.requiresUnlock(
            settings: settings,
            lastUnlockedAt: backgroundedAt,
            backgroundedAt: backgroundedAt,
            now: Date()) {
            isLocked = true
            unlock()
        } else {
            self.backgroundedAt = nil
        }
    }

    private func unlock() {
        guard !isUnlocking else { return }
        guard let onUnlock else {
            unlockError = "Chưa nối xác thực nên chưa mở khoá được. Cập nhật ứng dụng rồi thử lại."
            return
        }
        isUnlocking = true
        Task {
            let error = await onUnlock()
            isUnlocking = false
            if let error {
                unlockError = error
            } else {
                unlockError = nil
                backgroundedAt = nil
                isLocked = false
            }
        }
    }

    private var lockScreen: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 56))
                .foregroundColor(.secondary)
                .accessibilityHidden(true)
            Text("Business Suite đã khoá")
                .font(.headline)
            Text("Xác thực bằng \(privacy.authenticationLabel ?? "Face ID hoặc mật mã máy") để xem dữ liệu khách hàng.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            if let unlockError {
                SGErrorBanner(message: unlockError)
            }
            Button {
                unlock()
            } label: {
                if isUnlocking {
                    ProgressView()
                } else {
                    Text("Mở khoá")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(isUnlocking)
            .accessibilityLabel("Mở khoá Business Suite")
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground).ignoresSafeArea())
    }
}

/// Lớp che kín nội dung khi app ở màn hình đa nhiệm/không tiền cảnh.
struct SGPrivacyCoverView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 56))
                .foregroundColor(.secondary)
                .accessibilityHidden(true)
            Text("Business Suite")
                .font(.headline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground).ignoresSafeArea())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Nội dung đã được che để bảo vệ quyền riêng tư")
    }
}

// MARK: - CRM

public struct SGCRMView: View {
    @State private var customers: [SGCustomer]
    public let revenueTodayVND: Int
    public let accounts: [SGBusinessAccount]
    @State private var consentRecords: [SGConsentRecord]
    @State private var orders: [SGOrder]
    @State private var payments: [SGPaymentRecord]
    @State private var shipments: [SGShipment]
    @State private var appointments: [SGAppointment]
    @State private var catalog: SGShopCatalog
    @State private var bankAccount: SGBankAccountConfig
    @State private var connectors: [SGConnectorSummary]
    public var onUpsertCustomer: ((SGCustomer) -> Void)?
    public var onConsentChanged: ((SGConsentRecord) -> String?)?
    public var actions: SGBusinessUIActions
    @State private var searchText = ""
    @State private var editingCustomer: SGCustomerEditItem?
    @State private var showingAdd = false
    @State private var errorMessage: String?

    public init(
        customers: [SGCustomer], revenueTodayVND: Int = 0,
        accounts: [SGBusinessAccount] = [], consentRecords: [SGConsentRecord] = [],
        orders: [SGOrder] = [], payments: [SGPaymentRecord] = [],
        shipments: [SGShipment] = [], appointments: [SGAppointment] = [],
        catalog: SGShopCatalog = SGShopCatalog(),
        bankAccount: SGBankAccountConfig = SGBankAccountConfig(),
        connectors: [SGConnectorSummary] = [],
        onUpsertCustomer: ((SGCustomer) -> Void)? = nil,
        onConsentChanged: ((SGConsentRecord) -> String?)? = nil,
        actions: SGBusinessUIActions = SGBusinessUIActions()
    ) {
        _customers = State(initialValue: customers)
        self.revenueTodayVND = revenueTodayVND
        self.accounts = accounts
        _consentRecords = State(initialValue: consentRecords)
        _orders = State(initialValue: orders)
        _payments = State(initialValue: payments)
        _shipments = State(initialValue: shipments)
        _appointments = State(initialValue: appointments)
        _catalog = State(initialValue: catalog)
        _bankAccount = State(initialValue: bankAccount)
        _connectors = State(initialValue: connectors)
        self.onUpsertCustomer = onUpsertCustomer
        self.onConsentChanged = onConsentChanged
        self.actions = actions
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
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 8)], spacing: 8) {
                    SGStageTile(title: "Mới", count: count(.new))
                    SGStageTile(title: "Tiềm năng", count: count(.potential))
                    SGStageTile(title: "Đang chốt", count: count(.closing))
                    SGStageTile(title: "Đã mua", count: count(.purchased))
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
            }
            Section("Bán hàng & chăm sóc") {
                NavigationLink {
                    SGOrdersView(
                        orders: $orders, customers: customers, catalog: $catalog,
                        bankAccount: $bankAccount,
                        payments: $payments, shipments: $shipments,
                        onSaveOrder: actions.onSaveOrder,
                        onDeleteOrder: actions.onDeleteOrder,
                        onSaveBankAccount: actions.onSaveBankAccount,
                        onSavePayment: actions.onSavePayment,
                        onDeletePayment: actions.onDeletePayment,
                        onSaveShipment: actions.onSaveShipment,
                        onDeleteShipment: actions.onDeleteShipment,
                        connectors: $connectors,
                        onSaveConnector: actions.onSaveConnector,
                        onDeleteConnector: actions.onDeleteConnector,
                        onSyncConnector: actions.onSyncConnector,
                        onTestConnector: actions.onTestConnector)
                } label: {
                    SGMenuRow(
                        systemImage: "cart.fill", color: .orange, title: "Đơn hàng, đối soát & vận chuyển",
                        value: openOrderCount > 0 ? "\(openOrderCount) đơn đang xử lý" : nil)
                }
                NavigationLink {
                    SGAppointmentsView(
                        appointments: $appointments, customers: customers,
                        onSaveAppointment: actions.onSaveAppointment,
                        onDeleteAppointment: actions.onDeleteAppointment)
                } label: {
                    SGMenuRow(
                        systemImage: "calendar.badge.clock", color: .teal,
                        title: "Lịch hẹn & nhắc việc",
                        value: dueAppointmentCount > 0 ? "\(dueAppointmentCount) việc tới hạn" : nil)
                }
                NavigationLink {
                    SGCatalogView(catalog: $catalog, onSaveCatalog: actions.onSaveCatalog)
                } label: {
                    SGMenuRow(
                        systemImage: "tag.fill", color: .purple,
                        title: "Sản phẩm & kiến thức AI",
                        value: catalog.products.isEmpty ? "Chưa có sản phẩm" : "\(catalog.products.count) sản phẩm")
                }
                NavigationLink {
                    SGCustomerToolsView(
                        customers: $customers, orders: $orders,
                        appointments: $appointments,
                        onMergeCustomers: actions.onMergeCustomers,
                        onImportCustomers: actions.onImportCustomers)
                } label: {
                    SGMenuRow(
                        systemImage: "person.2.badge.gearshape.fill", color: .blue,
                        title: "Gộp & nhập khách", value: nil)
                }
                NavigationLink {
                    SGRevenueReportView(orders: orders, customers: customers)
                } label: {
                    SGMenuRow(
                        systemImage: "chart.bar.fill", color: .green,
                        title: "Báo cáo doanh thu", value: nil)
                }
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
                SGValueRow(title: "Doanh thu", value: SGMoneyFormat.vnd(currentRevenueTodayVND))
                SGValueRow(title: "Đơn chờ thanh toán", value: "\(orders.filter { $0.state == .awaitingPayment }.count)")
                SGValueRow(title: "Khách VIP", value: "\(count(.vip))")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("CRM khách hàng")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Tìm tên, số điện thoại, nhãn")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showingAdd = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Thêm khách hàng")
            }
        }
        .sheet(isPresented: $showingAdd) {
            SGCustomerFormView(customer: nil, accounts: accounts, consentRecords: consentRecords, onCancel: { showingAdd = false }) { customer, consents in
                save(customer, consents: consents)
            }
        }
        .sheet(item: $editingCustomer) { item in
            SGCustomerFormView(customer: item.customer, accounts: accounts, consentRecords: consentRecords, onCancel: { editingCustomer = nil }) { customer, consents in
                save(customer, consents: consents)
            }
        }
    }

    private var openOrderCount: Int { orders.filter { $0.state.isOpen }.count }

    private var dueAppointmentCount: Int {
        let endOfToday = Calendar.current.date(
            byAdding: .day, value: 1,
            to: Calendar.current.startOfDay(for: Date())) ?? Date()
        return appointments.filter { !$0.isDone && $0.dueAt < endOfToday }.count
    }

    private var currentRevenueTodayVND: Int {
        guard !orders.isEmpty else { return revenueTodayVND }
        return orders
            .filter {
                $0.state.countsAsRevenue
                    && Calendar.current.isDateInToday($0.revenueDate)
            }
            .reduce(0) { $0 + $1.totalVND }
    }

    /// Trả về lỗi để form giữ nguyên dữ liệu đang nhập thay vì đóng sheet
    /// rồi mới hiện lỗi ở danh sách phía sau.
    private func save(_ customer: SGCustomer, consents: [SGConsentRecord]) -> String? {
        guard let onUpsertCustomer else {
            errorMessage = "Chưa nối lưu trữ CRM nên chưa lưu được khách."
            return errorMessage
        }
        if !consents.isEmpty, onConsentChanged == nil {
            errorMessage = "Chưa nối lưu đồng ý nhận tin nên chưa lưu được thay đổi đồng ý."
            return errorMessage
        }
        errorMessage = nil
        if let index = customers.firstIndex(where: { $0.id == customer.id }) {
            customers[index] = customer
        } else {
            customers.append(customer)
        }
        onUpsertCustomer(customer)
        var firstProblem: String?
        for record in consents {
            if let problem = onConsentChanged?(record) {
                errorMessage = problem
                if firstProblem == nil { firstProblem = problem }
            } else {
                consentRecords.removeAll {
                    $0.customerID == record.customerID && $0.purpose == record.purpose
                        && $0.account == record.account && $0.platform == record.platform
                }
                consentRecords.append(record)
            }
        }
        return firstProblem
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
    let accounts: [SGBusinessAccount]
    var onCancel: (() -> Void)?
    let onSave: (SGCustomer, [SGConsentRecord]) -> String?
    @Environment(\.dismiss) private var dismiss
    private func close() { if let onCancel { onCancel() } else { dismiss() } }
    @State private var name: String
    @State private var phone: String
    @State private var tags: String
    @State private var stage: SGCrmStage
    @State private var optedOut: Bool
    /// Đồng ý campaign theo nick gửi, khoá là mô tả khoá tài khoản.
    @State private var campaignConsent: [String: Bool]
    private let initialConsent: [String: Bool]
    @State private var errorMessage: String?

    init(
        customer: SGCustomer?, accounts: [SGBusinessAccount] = [],
        consentRecords: [SGConsentRecord] = [],
        onCancel: (() -> Void)? = nil,
        onSave: @escaping (SGCustomer, [SGConsentRecord]) -> String?
    ) {
        self.customer = customer
        self.accounts = accounts
        self.onCancel = onCancel
        self.onSave = onSave
        _name = State(initialValue: customer?.displayName ?? "")
        _phone = State(initialValue: customer?.phone ?? "")
        _tags = State(initialValue: customer?.tags.joined(separator: ", ") ?? "")
        _stage = State(initialValue: customer?.stage ?? .new)
        _optedOut = State(initialValue: customer?.optedOut ?? false)
        let policy = SGConsentPolicy()
        var initial: [String: Bool] = [:]
        if let customer {
            for account in accounts {
                initial[account.key.description] = policy.effectiveRecord(
                    customerID: customer.id, purpose: .campaign,
                    records: consentRecords, account: account.key)?.granted ?? false
            }
        }
        initialConsent = initial
        _campaignConsent = State(initialValue: initial)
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
                Section("Đồng ý nhận tin chiến dịch") {
                    if accounts.isEmpty {
                        Text("Chưa có nick gửi. Kết nối tài khoản Zalo/Facebook trước khi ghi đồng ý.")
                            .font(.subheadline).foregroundColor(.secondary)
                    } else {
                        ForEach(accounts.indices, id: \.self) { index in
                            let account = accounts[index]
                            Toggle(isOn: consentBinding(account.key)) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(account.displayName) · \(platformTitle(account.key.platform))")
                                    if !hasIdentity(account.key) {
                                        Text("Khách chưa có danh tính trên nick này, chiến dịch vẫn chưa gửi được.")
                                            .font(.caption.weight(.semibold)).foregroundColor(.primary)
                                    }
                                }
                            }
                            .disabled(optedOut)
                        }
                        Text("Chỉ bật khi khách đã đồng ý rõ ràng. Đồng ý theo từng nick; tắt là thu hồi ngay cho nick đó.")
                            .font(.caption).foregroundColor(.secondary)
                        if optedOut {
                            Text("Khách đã từ chối nhận tin nên mọi đồng ý chiến dịch đều bị chặn.")
                                .font(.caption.weight(.semibold)).foregroundColor(.primary)
                        }
                    }
                }
            }
            .navigationTitle(customer == nil ? "Thêm khách" : "Sửa khách")
        .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Huỷ") { close() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") { save() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func platformTitle(_ platform: SGPlatform) -> String {
        switch platform {
        case .telegram: return "Telegram"
        case .zalo: return "Zalo"
        case .facebookPage: return "Fanpage"
        case .facebookPersonal: return "Facebook cá nhân"
        }
    }

    private func hasIdentity(_ account: SGAccountKey) -> Bool {
        customer?.identities.contains { $0.account == account } ?? false
    }

    private func consentBinding(_ account: SGAccountKey) -> Binding<Bool> {
        Binding(
            get: { campaignConsent[account.description] ?? false },
            set: { campaignConsent[account.description] = $0 }
        )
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
        // Chỉ ghi bản ghi cho nick có thay đổi; khách mới ghi mọi nick đã bật.
        let now = Date()
        var consents: [SGConsentRecord] = []
        for account in accounts {
            let granted = !optedOut && (campaignConsent[account.key.description] ?? false)
            let before = initialConsent[account.key.description] ?? false
            if customer == nil ? granted : granted != before {
                consents.append(SGConsentRecord(
                    customerID: value.id, purpose: .campaign, granted: granted,
                    updatedAt: now, account: account.key, source: "crm-ui"))
            }
        }
        if let problem = onSave(value, consents) {
            errorMessage = problem
            return
        }
        close()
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
        Form {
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
                        .textInputAutocapitalization(.never)
                    if let warning = SGAIHTTPRequestBuilder.endpointWarning(config: currentConfig()) {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.semibold)).foregroundColor(.primary)
                    }
                }
                SecureField("API key", text: $apiKey)
                    .textInputAutocapitalization(.never)
                if availableModels.isEmpty {
                    TextField("Model, để trống để tự nhận", text: $model)
                        .textInputAutocapitalization(.never)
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
        .onChange(of: provider) { _ in
            // Danh sách model và trạng thái kiểm tra thuộc nhà cung cấp cũ.
            availableModels = []
            model = ""
            aiStatus = nil
            aiError = nil
        }
        .onChange(of: apiKey) { _ in aiStatus = nil; aiError = nil }
        .onChange(of: endpoint) { _ in aiStatus = nil; aiError = nil }
        .listStyle(.insetGrouped)
        .navigationTitle("Tự động hoá & AI")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingAddRule) {
            SGKeywordRuleFormView(onCancel: { showingAddRule = false }) { rule in
                guard let onRulesChanged else {
                    aiError = "Chưa nối lưu luật trả lời nên luật chưa được lưu."
                    return aiError
                }
                rules.append(rule)
                onRulesChanged(rules)
                return nil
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
            guard let url, url.scheme == "https" || (url.scheme == "http" && isLocal), url.host != nil, url.user == nil, url.password == nil, url.fragment == nil else {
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
    var onCancel: (() -> Void)?
    let onSave: (SGKeywordRule) -> String?
    @Environment(\.dismiss) private var dismiss
    private func close() { if let onCancel { onCancel() } else { dismiss() } }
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
        .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { close() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        let words = keywords.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !words.isEmpty, !text.isEmpty else {
                            errorMessage = "Nhập từ khoá và nội dung trả lời."
                            return
                        }
                        if let problem = onSave(SGKeywordRule(id: UUID().uuidString, keywords: words, replyTemplate: text)) {
                            errorMessage = problem
                            return
                        }
                        close()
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
    @State private var sentTodayByAccount: [String: Int]
    public var onAccountEnabledChanged: ((SGBusinessAccount, Bool) -> Void)?
    @State private var proxies: [SGProxySummary]
    @State private var fanpageConnection: SGFanpageConnectionSummary
    public var actions: SGBusinessUIActions
    @State private var addingPlatform: SGPlatform = .zalo
    @State private var errorMessage: String?
    @State private var newZaloName = ""
    @State private var selectedProxyID: String?
    @State private var qrSummary: SGZaloConnectionSummary?
    @State private var isAddingZalo = false
    @State private var confirmLogout: SGBusinessAccount?
    @State private var confirmDelete: SGBusinessAccount?

    public init(accounts: [SGBusinessAccount], sentTodayByAccount: [String: Int] = [:], proxies: [SGProxySummary] = [], fanpageConnection: SGFanpageConnectionSummary = SGFanpageConnectionSummary(), onAccountEnabledChanged: ((SGBusinessAccount, Bool) -> Void)? = nil, actions: SGBusinessUIActions = SGBusinessUIActions()) {
        _accounts = State(initialValue: accounts)
        _sentTodayByAccount = State(initialValue: sentTodayByAccount)
        _proxies = State(initialValue: proxies)
        _fanpageConnection = State(initialValue: fanpageConnection)
        self.onAccountEnabledChanged = onAccountEnabledChanged
        self.actions = actions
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
            Section("Thêm tài khoản") {
                Picker("Nền tảng", selection: $addingPlatform) {
                    Text("Telegram").tag(SGPlatform.telegram)
                    Text("Zalo").tag(SGPlatform.zalo)
                    Text("Fanpage").tag(SGPlatform.facebookPage)
                }
                .pickerStyle(.segmented)
                if addingPlatform == .telegram {
                    Text("Nick Telegram đang đăng nhập trong app. Đồng bộ nick, danh bạ và tin nhắn Telegram vào CRM ở giai đoạn tiếp theo.")
                        .font(.subheadline).foregroundColor(.secondary)
                } else if addingPlatform == .facebookPage {
                    NavigationLink {
                        SGFanpageConnectionView(summary: fanpageConnection, onSave: actions.onSaveFanpageConnection, onConnect: actions.onConnectFanpage, onSelectPage: actions.onSelectFanpagePage, onDisconnect: actions.onDisconnectFanpage)
                    } label: {
                        SGMenuRow(systemImage: "f.square.fill", color: Color(red: 0.09, green: 0.47, blue: 0.95), title: "Đăng nhập Facebook, chọn Fanpage", value: fanpageConnection.state.title)
                    }
                }
            }
            if addingPlatform == .zalo {
            Section("Thêm nick Zalo") {
                TextField("Tên gợi nhớ của nick", text: $newZaloName)
                Picker("Proxy của nick", selection: $selectedProxyID) {
                    Text("Chọn proxy").tag(String?.none)
                    Text("Không dùng proxy (IP thật)").tag(String?.some("__none__"))
                    ForEach(proxies.filter { $0.kind != "MTPROTO" }) { proxy in
                        Text(proxy.isHealthy ? proxy.name : "\(proxy.name) (chưa kiểm tra/lỗi)").tag(String?.some(proxy.id))
                    }
                }
                Button(isAddingZalo ? "Đang lấy mã QR…" : "Quét QR đăng nhập Zalo") { beginZalo() }
                    .disabled(isAddingZalo)
                Text(selectedProxyID == "__none__"
                    ? "Cảnh báo: nick sẽ chạy bằng IP thật của máy. Nhiều nick cùng IP dễ bị Zalo chú ý/hạn chế hơn."
                    : "Khuyến nghị dùng proxy HTTP/SOCKS5 đang khoẻ. Proxy đã gắn mà lỗi thì nick dừng, không tự chuyển IP thật.")
                    .font(.caption).foregroundColor(.secondary)
            }
            }
            if accounts.isEmpty {
                Section("Tài khoản") {
                    SGEmptyState(systemImage: "person.crop.circle.badge.plus", title: "Chưa có tài khoản", message: "Thêm nick Telegram, Zalo hoặc Fanpage ở trên để quản lý tại đây.")
                }
            }
            ForEach([SGPlatform.telegram, .zalo, .facebookPage, .facebookPersonal], id: \.self) { platform in
                let platformAccounts = accounts.filter { $0.key.platform == platform }
                if !platformAccounts.isEmpty {
            Section(platformTitle(platform)) {
                    ForEach(platformAccounts, id: \.key) { account in
                        let index = accounts.firstIndex(where: { $0.key == account.key }) ?? 0
                        VStack(alignment: .leading, spacing: 8) {
                            SGAccountRow(
                                account: accounts[index],
                                sentToday: sentTodayByAccount[accounts[index].key.description] ?? 0
                            )
                            if accounts[index].key.platform == .zalo {
                                HStack {
                                    Button("Đăng xuất phiên") { confirmLogout = accounts[index] }
                                        .accessibilityLabel("Đăng xuất phiên \(accounts[index].displayName)")
                                    Spacer()
                                    Button("Xoá nick", role: .destructive) { confirmDelete = accounts[index] }
                                        .accessibilityLabel("Xoá nick \(accounts[index].displayName)")
                                }.font(.subheadline)
                            }
                            if accounts[index].state == .active || accounts[index].state == .paused {
                                Toggle("Cho nick hoạt động", isOn: accountBinding(index))
                            } else {
                                Text("Nick đang ở trạng thái cần xử lý nên chưa bật/tắt tại đây được.")
                                    .font(.caption.weight(.semibold)).foregroundColor(.primary)
                            }
                        }
                    }
            }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Tài khoản")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { refreshFromAdapter() }
        .sheet(item: $qrSummary, onDismiss: { refreshFromAdapter() }) { summary in
            NavigationView {
                SGZaloQRView(summary: summary, onPoll: actions.onPollZaloQR, onRestart: actions.onRestartZaloQR)
            }.navigationViewStyle(.stack)
        }
        .confirmationDialog("Đăng xuất phiên Zalo?", isPresented: Binding(get: { confirmLogout != nil }, set: { if !$0 { confirmLogout = nil } }), titleVisibility: .visible) {
            Button("Đăng xuất và xoá phiên", role: .destructive) {
                if let account = confirmLogout {
                    errorMessage = actions.onLogoutZalo?(account.key) ?? "Chưa nối đăng xuất Zalo."
                    if errorMessage == nil, let i = accounts.firstIndex(where: { $0.key == account.key }) { accounts[i].state = .needsLogin }
                }
                confirmLogout = nil
            }
            Button("Huỷ", role: .cancel) { confirmLogout = nil }
        } message: { Text("Cookie và khoá phiên trên máy sẽ bị xoá. Lịch sử CRM vẫn giữ.") }
        .confirmationDialog("Xoá nick Zalo?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }), titleVisibility: .visible) {
            Button("Xoá nick và phiên", role: .destructive) {
                if let account = confirmDelete {
                    errorMessage = actions.onDeleteZaloAccount?(account.key) ?? "Chưa nối xoá nick Zalo."
                    if errorMessage == nil { accounts.removeAll { $0.key == account.key } }
                }
                confirmDelete = nil
            }
            Button("Huỷ", role: .cancel) { confirmDelete = nil }
        } message: { Text("Nick, phiên đăng nhập và tác vụ đang chờ của nick sẽ bị xoá.") }
    }

    private func platformTitle(_ platform: SGPlatform) -> String {
        switch platform {
        case .telegram: return "Telegram"
        case .zalo: return "Zalo"
        case .facebookPage: return "Facebook Fanpage"
        case .facebookPersonal: return "Facebook cá nhân"
        }
    }

    private func beginZalo() {
        guard let onBeginZaloQR = actions.onBeginZaloQR else {
            errorMessage = "Chưa nối đăng nhập Zalo."
            return
        }
        guard selectedProxyID != nil else {
            errorMessage = "Chọn proxy cho nick, hoặc chọn Không dùng proxy, trước khi quét QR."
            return
        }
        // Chụp giá trị tại thời điểm bấm: người dùng đổi tên/proxy trong lúc
        // chờ không được làm lệch phiên QR sắp tạo.
        let name = newZaloName.trimmingCharacters(in: .whitespacesAndNewlines)
        let proxyID = selectedProxyID
        isAddingZalo = true
        errorMessage = nil
        Task {
            let noProxy = proxyID == "__none__"
            let (summary, error) = await onBeginZaloQR(name, noProxy ? nil : proxyID, noProxy)
            await MainActor.run {
                isAddingZalo = false
                errorMessage = error ?? (summary == nil ? "Chưa lấy được mã QR Zalo. Thử lại sau ít giây." : nil)
                qrSummary = summary
            }
        }
    }

    /// Nạp lại nick/proxy/Fanpage từ tầng app sau khi QR xong hoặc quay lại
    /// màn hình này; bản @State cũ không tự biết nick vừa đăng nhập.
    private func refreshFromAdapter() {
        guard let onRefreshData = actions.onRefreshData else { return }
        Task {
            guard let updated = await onRefreshData() else { return }
            await MainActor.run {
                accounts = updated.accounts
                proxies = updated.proxies
                sentTodayByAccount = updated.sentTodayByAccount
                fanpageConnection = updated.fanpageConnection
            }
        }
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
    public let accounts: [SGBusinessAccount]
    public var onCheckProxy: ((String) async -> SGProxySummary?)?
    public var onSaveProxy: ((SGProxyFormData) -> (SGProxySummary?, String?))?
    public var onDeleteProxy: ((String) -> String?)?
    public var onAssignProxy: ((String?, SGAccountKey) -> ([SGProxySummary]?, String?))?
    public var onResetProxyPin: ((String) -> (SGProxySummary?, String?))?
    @State private var checkingIDs: Set<String> = []
    @State private var errorMessage: String?
    @State private var showingAdd = false
    @State private var editingProxy: SGProxySummary?
    @State private var deletingProxy: SGProxySummary?
    @State private var resettingPinProxy: SGProxySummary?

    public init(
        proxies: [SGProxySummary], accounts: [SGBusinessAccount] = [],
        onCheckProxy: ((String) async -> SGProxySummary?)? = nil,
        onSaveProxy: ((SGProxyFormData) -> (SGProxySummary?, String?))? = nil,
        onDeleteProxy: ((String) -> String?)? = nil,
        onAssignProxy: ((String?, SGAccountKey) -> ([SGProxySummary]?, String?))? = nil,
        onResetProxyPin: ((String) -> (SGProxySummary?, String?))? = nil
    ) {
        _proxies = State(initialValue: proxies)
        self.accounts = accounts
        self.onCheckProxy = onCheckProxy
        self.onSaveProxy = onSaveProxy
        self.onDeleteProxy = onDeleteProxy
        self.onAssignProxy = onAssignProxy
        self.onResetProxyPin = onResetProxyPin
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
                    SGEmptyState(systemImage: "network", title: "Chưa có proxy", message: "Bấm dấu + để thêm proxy, rồi gắn cho từng nick trước khi chạy automation.")
                } else {
                    ForEach(proxies.indices, id: \.self) { index in
                        proxyRow(index)
                    }
                }
                Button {
                    showingAdd = true
                } label: {
                    Label("Thêm proxy", systemImage: "plus.circle.fill")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Proxy")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showingAdd = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Thêm proxy")
            }
        }
        .sheet(isPresented: $showingAdd) {
            SGProxyFormView(proxy: nil, onCancel: { showingAdd = false }) { save($0) }
        }
        .sheet(item: $editingProxy) { proxy in
            SGProxyFormView(proxy: proxy, onCancel: { editingProxy = nil }) { save($0) }
        }
        .confirmationDialog(
            "Xoá proxy này?",
            isPresented: Binding(get: { deletingProxy != nil }, set: { if !$0 { deletingProxy = nil } }),
            titleVisibility: .visible
        ) {
            Button("Xoá proxy", role: .destructive) {
                if let proxy = deletingProxy { delete(proxy) }
                deletingProxy = nil
            }
            Button("Huỷ", role: .cancel) { deletingProxy = nil }
        } message: {
            Text("Proxy đang gắn cho nick sẽ bị chặn xoá để nick không chạy bằng IP thật.")
        }
        .confirmationDialog(
            "Xoá ghim IP thoát?",
            isPresented: Binding(get: { resettingPinProxy != nil }, set: { if !$0 { resettingPinProxy = nil } }),
            titleVisibility: .visible
        ) {
            Button("Xoá ghim và kiểm tra lại", role: .destructive) {
                if let proxy = resettingPinProxy { resetPin(proxy) }
                resettingPinProxy = nil
            }
            Button("Huỷ", role: .cancel) { resettingPinProxy = nil }
        } message: {
            Text("Chỉ làm khi nhà cung cấp đã đổi IP hợp lệ. Nick tạm dừng tới khi kiểm tra proxy thành công và ghim IP mới.")
        }
    }

    @ViewBuilder
    private func proxyRow(_ index: Int) -> some View {
        let proxy = proxies[index]
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(proxy.name).font(.headline)
                Spacer()
                Text(proxy.isHealthy ? "Ổn định" : "Lỗi / chưa kiểm tra")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(proxy.isHealthy ? .green : .orange)
            }
            Text(detail(proxy))
                .font(.caption)
                .foregroundColor(.secondary)
            if let pinned = proxy.pinnedExitIP {
                Text("IP thoát đã ghim: \(pinned)")
                    .font(.caption).foregroundColor(.secondary)
            }
            if proxy.isShared {
                Label(
                    "Đang dùng chung cho \(proxy.assignedAccounts.count) nick: \(proxy.accountNames.joined(separator: ", ")). Dùng chung dễ liên kết các nick, nên tách mỗi nick một proxy.",
                    systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold)).foregroundColor(.primary)
            } else if !proxy.accountNames.isEmpty {
                Text("Đang dùng: \(proxy.accountNames.joined(separator: ", "))")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            HStack(spacing: 16) {
                Button {
                    check(index)
                } label: {
                    HStack(spacing: 4) {
                        if checkingIDs.contains(proxy.id) { ProgressView() }
                        Text(checkingIDs.contains(proxy.id) ? "Đang kiểm tra…" : "Kiểm tra")
                    }
                }
                .disabled(checkingIDs.contains(proxy.id))
                .accessibilityLabel("Kiểm tra proxy \(proxy.name)")
                Button("Sửa") { editingProxy = proxy }
                    .accessibilityLabel("Sửa proxy \(proxy.name)")
                if proxy.pinnedExitIP != nil {
                    Button("Xoá ghim IP") { resettingPinProxy = proxy }
                        .accessibilityLabel("Xoá ghim IP của proxy \(proxy.name)")
                }
                Button("Xoá", role: .destructive) { deletingProxy = proxy }
                    .accessibilityLabel("Xoá proxy \(proxy.name)")
            }
            .font(.subheadline)
            if !accounts.isEmpty {
                Menu {
                    ForEach(accounts.indices, id: \.self) { accountIndex in
                        let account = accounts[accountIndex]
                        let assigned = proxy.assignedAccounts.contains(account.key)
                        Button {
                            assign(profileID: assigned ? nil : proxy.id, account: account.key)
                        } label: {
                            Label(
                                assigned ? "Gỡ khỏi \(account.displayName)" : "Gắn cho \(account.displayName)",
                                systemImage: assigned ? "link.badge.minus" : "link")
                        }
                    }
                } label: {
                    Label("Gán cho nick", systemImage: "person.crop.circle.badge.checkmark")
                        .font(.subheadline)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func save(_ form: SGProxyFormData) -> String? {
        guard let onSaveProxy else {
            errorMessage = "Chưa nối lưu proxy nên chưa lưu được."
            return errorMessage
        }
        let (saved, problem) = onSaveProxy(form)
        if let problem {
            errorMessage = problem
            return problem
        }
        errorMessage = nil
        if let saved {
            if let index = proxies.firstIndex(where: { $0.id == saved.id }) {
                proxies[index] = saved
            } else {
                proxies.append(saved)
            }
        }
        return nil
    }

    private func delete(_ proxy: SGProxySummary) {
        guard let onDeleteProxy else {
            errorMessage = "Chưa nối xoá proxy nên chưa xoá được."
            return
        }
        if let problem = onDeleteProxy(proxy.id) {
            errorMessage = problem
            return
        }
        errorMessage = nil
        proxies.removeAll { $0.id == proxy.id }
    }

    private func assign(profileID: String?, account: SGAccountKey) {
        guard let onAssignProxy else {
            errorMessage = "Chưa nối gán proxy nên chưa gán được."
            return
        }
        let (updated, problem) = onAssignProxy(profileID, account)
        if let problem {
            errorMessage = problem
            return
        }
        errorMessage = nil
        if let updated { proxies = updated }
    }

    private func resetPin(_ proxy: SGProxySummary) {
        guard let onResetProxyPin else {
            errorMessage = "Chưa nối xoá ghim IP nên chưa thực hiện được."
            return
        }
        let (updated, problem) = onResetProxyPin(proxy.id)
        if let problem {
            errorMessage = problem
            return
        }
        errorMessage = nil
        if let updated, let index = proxies.firstIndex(where: { $0.id == updated.id }) {
            proxies[index] = updated
        }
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
        if !proxy.host.isEmpty { parts.append("\(proxy.host):\(proxy.port)") }
        if let country = proxy.countryCode, !country.isEmpty { parts.append(country) }
        if let latencyMs = proxy.latencyMs { parts.append("\(latencyMs) ms") }
        if let exitIP = proxy.exitIP { parts.append("IP \(exitIP)") }
        return parts.joined(separator: " · ")
    }
}

struct SGProxyFormView: View {
    let proxy: SGProxySummary?
    var onCancel: (() -> Void)?
    let onSave: (SGProxyFormData) -> String?
    @Environment(\.dismiss) private var dismiss
    private func close() { if let onCancel { onCancel() } else { dismiss() } }
    @State private var name: String
    @State private var kind: String
    @State private var host: String
    @State private var port: String
    @State private var username: String
    @State private var password = ""
    @State private var countryCode: String
    @State private var errorMessage: String?

    init(proxy: SGProxySummary?, onCancel: (() -> Void)? = nil, onSave: @escaping (SGProxyFormData) -> String?) {
        self.proxy = proxy
        self.onCancel = onCancel
        self.onSave = onSave
        _name = State(initialValue: proxy?.name ?? "")
        _kind = State(initialValue: proxy?.kind ?? "SOCKS5")
        _host = State(initialValue: proxy?.host ?? "")
        _port = State(initialValue: proxy.map { String($0.port) } ?? "")
        _username = State(initialValue: proxy?.username ?? "")
        _countryCode = State(initialValue: proxy?.countryCode ?? "")
    }

    var body: some View {
        NavigationView {
            Form {
                if let errorMessage { SGErrorBanner(message: errorMessage) }
                Section("Proxy") {
                    TextField("Tên gợi nhớ, ví dụ: Proxy nick shop", text: $name)
                    Picker("Loại", selection: $kind) {
                        Text("SOCKS5").tag("SOCKS5")
                        Text("HTTP").tag("HTTP")
                        Text("MTProto (chỉ Telegram)").tag("MTPROTO")
                    }
                    TextField("Máy chủ, ví dụ: 1.2.3.4", text: $host)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                    TextField("Cổng, ví dụ: 1080", text: $port)
                        .keyboardType(.numberPad)
                    TextField("Quốc gia, ví dụ: VN", text: $countryCode)
                        .textInputAutocapitalization(.characters)
                }
                Section("Đăng nhập proxy") {
                    TextField("Tên đăng nhập (nếu có)", text: $username)
                        .textInputAutocapitalization(.never)
                    SecureField(
                        proxy?.hasPassword == true ? "Mật khẩu mới, để trống để giữ cũ" : "Mật khẩu (nếu có)",
                        text: $password)
                        .textInputAutocapitalization(.never)
                    Text("Mật khẩu chỉ cất trong Keychain của máy, không lưu cùng hồ sơ proxy.")
                        .font(.caption).foregroundColor(.secondary)
                }
                if proxy != nil {
                    Section {
                        Text("Đổi máy chủ/cổng/tài khoản là đổi đường mạng: nick tạm dừng tới khi kiểm tra proxy thành công.")
                            .font(.caption.weight(.semibold)).foregroundColor(.primary)
                    }
                }
            }
            .navigationTitle(proxy == nil ? "Thêm proxy" : "Sửa proxy")
        .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { close() } }
                ToolbarItem(placement: .confirmationAction) { Button("Lưu") { save() } }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func save() {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            errorMessage = "Nhập tên gợi nhớ cho proxy."
            return
        }
        guard !cleanHost.isEmpty, !cleanHost.contains("://"), !cleanHost.contains(" "),
              !cleanHost.contains("/"), !cleanHost.contains("@"),
              !cleanHost.contains("?"), !cleanHost.contains("#") else {
            errorMessage = "Máy chủ chỉ nhập địa chỉ hoặc tên miền, không kèm http:// hay mật khẩu."
            return
        }
        let cleanCountry = countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard cleanCountry.isEmpty || (cleanCountry.count == 2 && cleanCountry.allSatisfy({ $0.isASCII && $0.isLetter })) else {
            errorMessage = "Quốc gia nhập mã 2 chữ cái, ví dụ VN, hoặc để trống."
            return
        }
        guard let portValue = Int(port.trimmingCharacters(in: .whitespaces)), (1...65535).contains(portValue) else {
            errorMessage = "Cổng phải là số từ 1 đến 65535."
            return
        }
        if let problem = onSave(SGProxyFormData(
            id: proxy?.id, name: cleanName, kind: kind, host: cleanHost, port: portValue,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password,
            countryCode: cleanCountry)) {
            errorMessage = problem
            return
        }
        close()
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
                            .accessibilityLabel(campaigns[index].isRunning
                                ? "Dừng chiến dịch \(campaigns[index].name)"
                                : "Chạy chiến dịch \(campaigns[index].name)")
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
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingCreate) {
            SGCampaignFormView(accountNames: accountNames, onCancel: { showingCreate = false }) { name, account, template in
                create(name: name, account: account, template: template)
            }
        }
    }

    private func create(name: String, account: String, template: String) -> String? {
        guard let onCreateCampaign else {
            errorMessage = "Chưa nối tạo chiến dịch thật nên chưa tạo được."
            return errorMessage
        }
        guard let created = onCreateCampaign(name, account, template) else {
            errorMessage = "Không tạo được chiến dịch. Kiểm tra nick và khách đã đồng ý nhận tin."
            return errorMessage
        }
        errorMessage = nil
        campaigns.insert(created, at: 0)
        return nil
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
    var onCancel: (() -> Void)?
    let onSave: (String, String, String) -> String?
    @Environment(\.dismiss) private var dismiss
    private func close() { if let onCancel { onCancel() } else { dismiss() } }
    @State private var name = ""
    @State private var account: String
    @State private var template = ""
    @State private var errorMessage: String?

    init(accountNames: [String], onCancel: (() -> Void)? = nil, onSave: @escaping (String, String, String) -> String?) {
        self.accountNames = accountNames
        self.onCancel = onCancel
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
        .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Huỷ") { close() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Tạo") {
                        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanTemplate = template.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleanName.isEmpty, !account.isEmpty, !cleanTemplate.isEmpty else {
                            errorMessage = "Nhập tên, chọn nick và nội dung chiến dịch."
                            return
                        }
                        if let problem = onSave(cleanName, account, cleanTemplate) {
                            errorMessage = problem
                            return
                        }
                        close()
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}


// MARK: - Thành phần dùng chung

struct SGMenuRow: View {
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 30
    let systemImage: String
    let color: Color
    let title: String
    var value: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: iconSize * 0.5, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: iconSize, height: iconSize)
                .background(color)
                .cornerRadius(8)
                .accessibilityHidden(true)
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let value {
                Text(value)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
                    .layoutPriority(-1)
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
                .multilineTextAlignment(.trailing)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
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
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color.secondary.opacity(0.12))
        .cornerRadius(14)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(count)")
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
                    .lineLimit(2)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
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
        var parts: [String] = []
        if let platform = customer.identities.first?.platform {
            switch platform {
            case .telegram: parts.append("Telegram")
            case .zalo: parts.append("Zalo")
            case .facebookPage: parts.append("Fanpage")
            case .facebookPersonal: parts.append("Facebook")
            }
        }
        parts.append(stageTitle)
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
                        .lineLimit(2)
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
    @ScaledMetric(relativeTo: .headline) private var size: CGFloat = 46
    let name: String
    var platform: SGPlatform?

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Circle()
                .fill(Color.secondary.opacity(0.25))
                .frame(width: size, height: size)
                .overlay(
                    Text(initials)
                        .font(.headline)
                        .foregroundColor(.primary)
                )
            if let platform {
                Circle()
                    .fill(platformColor(platform))
                    .frame(width: size * 0.3, height: size * 0.3)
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
