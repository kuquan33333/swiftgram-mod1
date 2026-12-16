import SwiftUI
import UIKit
import UniformTypeIdentifiers
import SGBusinessCore

// MARK: - Kiểu dữ liệu vận hành

public enum SGFanpageConnectionState: String, Sendable {
    case notConfigured
    case readyToConnect
    case connecting
    case choosingPage
    case connected
    case needsLogin
    case failed

    public var title: String {
        switch self {
        case .notConfigured: return "Chưa cấu hình"
        case .readyToConnect: return "Sẵn sàng kết nối"
        case .connecting: return "Đang kết nối"
        case .choosingPage: return "Chọn Fanpage"
        case .connected: return "Đã kết nối"
        case .needsLogin: return "Cần đăng nhập lại"
        case .failed: return "Kết nối lỗi"
        }
    }
}

/// Fanpage chờ người dùng chọn sau đăng nhập. KHÔNG chứa token Page:
/// token chỉ nằm trong bộ nhớ tầng app tới khi chọn xong rồi cất Keychain.
public struct SGFanpagePageOption: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var canMessage: Bool

    public init(id: String, name: String, canMessage: Bool = true) {
        self.id = id
        self.name = name
        self.canMessage = canMessage
    }
}

public struct SGFanpageConnectionSummary: Equatable, Sendable {
    public var relayURL: String
    public var appID: String
    public var hasRelayAPIKey: Bool
    public var state: SGFanpageConnectionState
    public var pageID: String?
    public var pageName: String?
    public var detail: String?
    public var pendingPages: [SGFanpagePageOption]

    public init(
        relayURL: String = "",
        appID: String = "",
        hasRelayAPIKey: Bool = false,
        state: SGFanpageConnectionState = .notConfigured,
        pageID: String? = nil,
        pageName: String? = nil,
        detail: String? = nil,
        pendingPages: [SGFanpagePageOption] = []
    ) {
        self.relayURL = relayURL
        self.appID = appID
        self.hasRelayAPIKey = hasRelayAPIKey
        self.state = state
        self.pageID = pageID
        self.pageName = pageName
        self.detail = detail
        self.pendingPages = pendingPages
    }
}

public enum SGJobManualResolution: String, Sendable {
    case markSent
    case markFailed
    case requeue
    case delete

    public var title: String {
        switch self {
        case .markSent: return "Đã kiểm tra: đã gửi"
        case .markFailed: return "Đã kiểm tra: chưa gửi"
        case .requeue: return "Xếp gửi lại"
        case .delete: return "Xoá tác vụ"
        }
    }
}

// MARK: - Sao lưu mã hoá

public struct SGEncryptedBackupView: View {
    public var onExport: ((String) async -> (Data?, String?))?
    public var onPreview: ((Data, String) async -> (SGEncryptedBackupPreview?, String?))?
    public var onRestore: ((SGBusinessBackup) -> String?)?

    @State private var exportPassword = ""
    @State private var exportConfirm = ""
    @State private var exportURL: URL?
    @State private var isWorking = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var showingImporter = false
    @State private var importData: Data?
    @State private var importFileName = ""
    @State private var importMetadata: SGEncryptedBackupMetadata?
    @State private var importPassword = ""
    @State private var preview: SGEncryptedBackupPreview?
    @State private var confirmingRestore = false
    @State private var showingShareSheet = false

    public init(
        onExport: ((String) async -> (Data?, String?))? = nil,
        onPreview: ((Data, String) async -> (SGEncryptedBackupPreview?, String?))? = nil,
        onRestore: ((SGBusinessBackup) -> String?)? = nil
    ) {
        self.onExport = onExport
        self.onPreview = onPreview
        self.onRestore = onRestore
    }

    public var body: some View {
        Form {
            Section {
                Label("Sao lưu chứa tài khoản, khách hàng, đơn hàng, lịch hẹn, sản phẩm, tài khoản nhận VietQR và cấu hình. Không chứa token, cookie, API key hay mật khẩu proxy.", systemImage: "lock.shield.fill")
                    .font(.subheadline)
                Text("Quên mật khẩu sao lưu thì không khôi phục được. Hãy cất mật khẩu ở nơi an toàn riêng.")
                    .font(.caption)
                    .foregroundColor(.orange)
            }
            if let statusMessage {
                Section { Label(statusMessage, systemImage: "checkmark.circle.fill").foregroundColor(.green) }
            }
            if let errorMessage {
                Section { SGErrorBanner(message: errorMessage) }
            }

            Section("Xuất sao lưu") {
                SecureField("Mật khẩu sao lưu, ít nhất 8 ký tự", text: $exportPassword)
                SecureField("Nhập lại mật khẩu", text: $exportConfirm)
                Button {
                    exportBackup()
                } label: {
                    HStack {
                        if isWorking { ProgressView() }
                        Text(isWorking ? "Đang mã hoá…" : "Tạo file sao lưu mã hoá")
                    }
                }
                .disabled(isWorking)
                if let exportURL {
                    if #available(iOS 16.0, *) {
                        ShareLink(item: exportURL) {
                            Label("Chia sẻ / lưu file sao lưu", systemImage: "square.and.arrow.up")
                        }
                    } else {
                        Button {
                            showingShareSheet = true
                        } label: {
                            Label("Chia sẻ / lưu file sao lưu", systemImage: "square.and.arrow.up")
                        }
                        .sheet(isPresented: $showingShareSheet) {
                            SGShareSheet(items: [exportURL])
                        }
                    }
                    Text(exportURL.lastPathComponent)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Section("Nhập và khôi phục") {
                Button {
                    showingImporter = true
                } label: {
                    Label(importFileName.isEmpty ? "Chọn file sao lưu" : importFileName, systemImage: "doc.badge.plus")
                }
                // Đang giải mã mà chọn file khác thì kết quả cũ hoàn thành sau
                // sẽ ghi đè preview của file mới: khôi phục nhầm bản cũ.
                .disabled(isWorking)
                if let importMetadata {
                    SGValueRow(title: "Ngày tạo file", value: Self.dateText(importMetadata.createdAt))
                    SGValueRow(title: "Dung lượng mã hoá", value: ByteCountFormatter.string(fromByteCount: Int64(importMetadata.encryptedByteCount), countStyle: .file))
                    SGValueRow(title: "Mã hoá", value: importMetadata.cipherAlgorithm)
                }
                if importData != nil {
                    SecureField("Mật khẩu sao lưu", text: $importPassword)
                    Button {
                        previewBackup()
                    } label: {
                        HStack {
                            if isWorking { ProgressView() }
                            Text(isWorking ? "Đang giải mã…" : "Giải mã và xem trước")
                        }
                    }
                    .disabled(isWorking)
                }
                if let preview {
                    SGValueRow(title: "Ngày xuất dữ liệu", value: Self.dateText(preview.exportedAt))
                    SGValueRow(title: "Tài khoản", value: "\(preview.accountCount)")
                    SGValueRow(title: "Khách hàng", value: "\(preview.customerCount)")
                    SGValueRow(title: "Khách đã từ chối nhận tin", value: "\(preview.optedOutCustomerCount)")
                    SGValueRow(title: "Đơn hàng", value: "\(preview.orderCount)")
                    SGValueRow(title: "Bản ghi đối soát thanh toán", value: "\(preview.paymentCount)")
                    SGValueRow(title: "Vận đơn", value: "\(preview.shipmentCount)")
                    SGValueRow(title: "Lịch hẹn", value: "\(preview.appointmentCount)")
                    SGValueRow(title: "Sản phẩm trong catalog", value: "\(preview.productCount)")
                    SGValueRow(title: "Tài khoản nhận VietQR", value: preview.hasBankAccount ? "Có trong bản sao lưu" : "Không có")
                    SGValueRow(title: "Tự động hoá trong bản sao lưu", value: preview.automationEnabled ? "Đang bật" : "Đang tắt")
                    SGValueRow(title: "Dừng khẩn cấp", value: preview.killSwitchEnabled ? "Đang bật" : "Đang tắt")
                    ForEach(platformRows(preview), id: \.0) { row in
                        SGValueRow(title: row.0, value: "\(row.1)")
                    }
                    Text("Khôi phục bổ sung dữ liệu máy này chưa có. Đơn đã thu tiền, tài khoản nhận tiền và cấu hình đang dùng trên máy này được giữ nguyên khi trùng mã. Token và phiên đăng nhập hiện tại không bị thay thế.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Button("Khôi phục bản sao lưu này", role: .destructive) {
                        confirmingRestore = true
                    }
                    .disabled(isWorking)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Sao lưu mã hoá")
        .navigationBarTitleDisplayMode(.inline)
        // Đổi mật khẩu sau khi đã tạo file: file cũ mã hoá bằng mật khẩu cũ,
        // không được để nút chia sẻ trỏ tới nó như thể khớp mật khẩu đang nhập.
        .onChange(of: exportPassword) { _ in exportURL = nil; statusMessage = nil }
        .onChange(of: exportConfirm) { _ in exportURL = nil; statusMessage = nil }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.data, .json],
            allowsMultipleSelection: false
        ) { result in
            importFile(result)
        }
        .confirmationDialog(
            "Khôi phục sao lưu?",
            isPresented: $confirmingRestore,
            titleVisibility: .visible
        ) {
            Button("Khôi phục", role: .destructive) { restoreBackup() }
            Button("Huỷ", role: .cancel) {}
        } message: {
            Text("Dữ liệu trùng mã sẽ bị ghi đè bằng bản sao lưu đã xem trước.")
        }
    }

    private func exportBackup() {
        guard exportPassword.count >= SGBusinessBackup.minimumBackupPasswordLength else {
            errorMessage = "Mật khẩu sao lưu cần ít nhất \(SGBusinessBackup.minimumBackupPasswordLength) ký tự."
            return
        }
        guard exportPassword == exportConfirm else {
            errorMessage = "Hai lần nhập mật khẩu chưa khớp."
            return
        }
        guard let onExport else {
            errorMessage = "Chưa nối xuất sao lưu thật nên chưa tạo file được."
            return
        }
        isWorking = true
        statusMessage = nil
        errorMessage = nil
        exportURL = nil
        let password = exportPassword
        Task {
            let result = await onExport(password)
            await MainActor.run {
                isWorking = false
                if let data = result.0 {
                    do {
                        let name = "swiftgram-business-backup-\(Self.fileDateText(Date())).sgbackup"
                        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                        try data.write(to: url, options: [.atomic])
                        exportURL = url
                        statusMessage = "Đã tạo file sao lưu mã hoá. Bấm chia sẻ để lưu ra ngoài app."
                    } catch {
                        errorMessage = "Không ghi được file sao lưu tạm: \(error.localizedDescription)"
                    }
                } else {
                    errorMessage = result.1 ?? "Không xuất được sao lưu."
                }
            }
        }
    }

    private func importFile(_ result: Result<[URL], Error>) {
        let urls: [URL]
        switch result {
        case .success(let picked):
            urls = picked
        case .failure(let error):
            // Huỷ chọn file không phải lỗi và không được xoá preview/mật khẩu
            // của file đang xem trước.
            if (error as? CocoaError)?.code == .userCancelled { return }
            preview = nil
            importData = nil
            importMetadata = nil
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Không đọc được file sao lưu: \(error.localizedDescription)"
            return
        }
        guard let url = urls.first else { return }
        preview = nil
        importPassword = ""
        statusMessage = nil
        do {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            importData = data
            importFileName = url.lastPathComponent
            importMetadata = try SGBusinessBackup.inspectEncrypted(data)
            errorMessage = nil
        } catch {
            importData = nil
            importFileName = ""
            importMetadata = nil
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "Không đọc được file sao lưu: \(error.localizedDescription)"
        }
    }

    private func previewBackup() {
        guard let importData else { return }
        guard !importPassword.isEmpty else {
            errorMessage = "Nhập mật khẩu sao lưu để xem trước."
            return
        }
        guard let onPreview else {
            errorMessage = "Chưa nối giải mã sao lưu thật nên chưa xem trước được."
            return
        }
        isWorking = true
        statusMessage = nil
        errorMessage = nil
        let password = importPassword
        Task {
            let result = await onPreview(importData, password)
            await MainActor.run {
                isWorking = false
                preview = result.0
                errorMessage = result.1
                if result.0 != nil {
                    statusMessage = "Đã giải mã. Kiểm tra bản xem trước trước khi khôi phục."
                }
            }
        }
    }

    private func restoreBackup() {
        guard let preview else { return }
        guard let onRestore else {
            errorMessage = "Chưa nối khôi phục thật nên dữ liệu chưa thay đổi."
            return
        }
        if let message = onRestore(preview.backup) {
            errorMessage = message
            statusMessage = nil
        } else {
            errorMessage = nil
            statusMessage = "Đã khôi phục \(preview.accountCount) tài khoản, \(preview.customerCount) khách hàng, \(preview.orderCount) đơn hàng và \(preview.appointmentCount) lịch hẹn."
            self.preview = nil
            importPassword = ""
        }
    }

    private func platformRows(_ preview: SGEncryptedBackupPreview) -> [(String, Int)] {
        preview.accountCountByPlatform
            .map { (platformTitle($0.key), $0.value) }
            .sorted { $0.0 < $1.0 }
    }

    private func platformTitle(_ platform: SGPlatform) -> String {
        switch platform {
        case .telegram: return "Telegram"
        case .zalo: return "Zalo"
        case .facebookPage: return "Facebook Fanpage"
        case .facebookPersonal: return "Facebook cá nhân"
        }
    }

    private static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "vi_VN")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    private static func fileDateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        // Có giây để hai lần xuất trong cùng một phút không ghi đè file trước.
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }
}

// MARK: - Kết nối Fanpage

public struct SGFanpageConnectionView: View {
    @State private var summary: SGFanpageConnectionSummary
    @State private var relayURL: String
    @State private var appID: String
    @State private var relayAPIKey = ""
    @State private var isConnecting = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    public var onSave: ((String, String, String) -> String?)?
    public var onConnect: (() async -> (SGFanpageConnectionSummary?, String?))?
    public var onSelectPage: ((String) async -> (SGFanpageConnectionSummary?, String?))?
    public var onDisconnect: (() -> (SGFanpageConnectionSummary?, String?))?
    @State private var selectingPageID: String?
    @State private var confirmingDisconnect = false

    public init(
        summary: SGFanpageConnectionSummary = SGFanpageConnectionSummary(),
        onSave: ((String, String, String) -> String?)? = nil,
        onConnect: (() async -> (SGFanpageConnectionSummary?, String?))? = nil,
        onSelectPage: ((String) async -> (SGFanpageConnectionSummary?, String?))? = nil,
        onDisconnect: (() -> (SGFanpageConnectionSummary?, String?))? = nil
    ) {
        _summary = State(initialValue: summary)
        _relayURL = State(initialValue: summary.relayURL)
        _appID = State(initialValue: summary.appID)
        self.onSave = onSave
        self.onConnect = onConnect
        self.onSelectPage = onSelectPage
        self.onDisconnect = onDisconnect
    }

    public var body: some View {
        Form {
            Section("Trạng thái") {
                HStack {
                    Image(systemName: stateIcon)
                        .foregroundColor(stateColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(summary.state.title).font(.headline)
                        if let pageName = summary.pageName, !pageName.isEmpty {
                            Text(pageName).font(.subheadline).foregroundColor(.secondary)
                        }
                        if let detail = summary.detail, !detail.isEmpty {
                            Text(detail).font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
                .frame(minHeight: 44)
            }
            if let statusMessage {
                Section { Label(statusMessage, systemImage: "checkmark.circle.fill").foregroundColor(.green) }
            }
            if let errorMessage {
                Section { SGErrorBanner(message: errorMessage) }
            }
            Section("Kết nối") {
                Button {
                    connect()
                } label: {
                    HStack {
                        if isConnecting { ProgressView() }
                        Text(isConnecting ? "Đang mở đăng nhập Facebook…" : "Đăng nhập Facebook và chọn Fanpage")
                    }
                }
                .disabled(isBusy)
                Text("Sau đăng nhập, chọn Fanpage có quyền nhắn tin. Token Page được cất trong Keychain, không hiện trên màn hình.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            if !summary.pendingPages.isEmpty {
                Section("Chọn Fanpage để kết nối") {
                    ForEach(summary.pendingPages) { page in
                        Button {
                            select(page)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(page.name).foregroundColor(.primary)
                                    Text(page.canMessage
                                         ? "Có quyền nhắn tin"
                                         : "Chưa có quyền nhắn tin cho ứng dụng")
                                        .font(.caption)
                                        .foregroundColor(page.canMessage ? .secondary : .orange)
                                }
                                Spacer()
                                if selectingPageID == page.id {
                                    ProgressView()
                                } else {
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(.secondary)
                                }
                            }
                            .frame(minHeight: 44)
                        }
                        .disabled(!page.canMessage || selectingPageID != nil || isConnecting)
                    }
                    Text("Danh sách chờ chọn hết hạn sau ít phút vì lý do an toàn. Hết hạn thì đăng nhập lại.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            if summary.state == .connected || summary.state == .needsLogin {
                Section {
                    Button(role: .destructive) {
                        confirmingDisconnect = true
                    } label: {
                        Label("Ngắt kết nối Fanpage", systemImage: "link.badge.plus")
                    }
                    .disabled(isBusy)
                    Text("Ngắt kết nối sẽ xoá token Page khỏi Keychain và tạm dừng nick Fanpage. Lịch sử CRM vẫn giữ.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            Section {
                DisclosureGroup("Cài đặt nâng cao") {
                    TextField("Địa chỉ relay https://…", text: $relayURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                    TextField("Meta App ID", text: $appID)
                        .keyboardType(.numberPad)
                        .textInputAutocapitalization(.never)
                    SecureField(summary.hasRelayAPIKey ? "Khoá relay đã lưu — nhập để đổi" : "Khoá relay (RELAY_API_KEY)", text: $relayAPIKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                    Text("Relay giữ App Secret, nhận webhook Meta và gửi thông báo về máy. Khoá relay bắt buộc từ 32 ký tự, cất trong Keychain; thiếu khoá relay sẽ từ chối mọi yêu cầu của app.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Button("Lưu cấu hình Fanpage") { save() }
                        .disabled(isBusy)
            
                    Text("Chỉ quản trị viên mới cần sửa phần này. Người dùng thường chỉ đăng nhập Facebook và chọn Fanpage ở trên.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Kết nối Fanpage")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Ngắt kết nối Fanpage?",
            isPresented: $confirmingDisconnect,
            titleVisibility: .visible
        ) {
            Button("Ngắt kết nối", role: .destructive) { disconnect() }
            Button("Huỷ", role: .cancel) {}
        } message: {
            Text("Token Page sẽ bị xoá khỏi máy. Muốn dùng lại phải đăng nhập và chọn Fanpage lại.")
        }
    }

    /// Đang đăng nhập hoặc đang chọn Fanpage: các thao tác còn lại phải chờ,
    /// nếu không hai tác vụ bất đồng bộ sẽ ghi đè trạng thái của nhau.
    private var isBusy: Bool { isConnecting || selectingPageID != nil }

    private var stateIcon: String {
        switch summary.state {
        case .connected: return "checkmark.circle.fill"
        case .connecting, .choosingPage: return "arrow.triangle.2.circlepath.circle.fill"
        case .needsLogin, .failed: return "exclamationmark.triangle.fill"
        case .notConfigured, .readyToConnect: return "person.crop.circle.badge.plus"
        }
    }

    private var stateColor: Color {
        switch summary.state {
        case .connected: return .green
        case .needsLogin, .failed: return .orange
        case .connecting, .choosingPage, .readyToConnect: return .blue
        case .notConfigured: return .secondary
        }
    }

    private func save() {
        let relay = relayURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let app = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: relay), url.scheme == "https",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else {
            errorMessage = "Địa chỉ relay phải là https:// hợp lệ, không chứa tài khoản/mật khẩu hay dấu ?/#."
            return
        }
        guard !app.isEmpty, app.count <= 32, app.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            errorMessage = "Meta App ID chỉ gồm chữ số."
            return
        }
        let key = relayAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard summary.hasRelayAPIKey || key.count >= 32 else {
            errorMessage = "Nhập khoá relay từ 32 ký tự, đúng RELAY_API_KEY đã đặt trên relay."
            return
        }
        guard key.isEmpty || key.count >= 32 else {
            errorMessage = "Khoá relay phải từ 32 ký tự."
            return
        }
        guard let onSave else {
            errorMessage = "Chưa nối lưu cấu hình Fanpage nên chưa lưu được."
            return
        }
        if let message = onSave(relay, app, key) {
            errorMessage = message
            statusMessage = nil
        } else {
            let configChanged = summary.relayURL != relay || summary.appID != app
            summary.relayURL = relay
            summary.appID = app
            if !key.isEmpty { summary.hasRelayAPIKey = true }
            relayAPIKey = ""
            if configChanged {
                // Khớp tầng app: đổi relay/App ID thì không giữ "đã kết nối" cũ.
                summary.pendingPages = []
                summary.state = summary.pageID == nil ? .readyToConnect : .needsLogin
                if summary.pageID != nil {
                    summary.detail = "Cấu hình relay/App ID đã đổi. Đăng nhập lại để kết nối đúng Fanpage."
                }
            } else if summary.state == .notConfigured {
                summary.state = .readyToConnect
            }
            errorMessage = nil
            statusMessage = "Đã lưu cấu hình relay và Meta App ID."
        }
    }

    private func select(_ page: SGFanpagePageOption) {
        guard !isBusy else { return }
        guard page.canMessage else {
            errorMessage = "Fanpage này chưa cấp quyền nhắn tin cho ứng dụng."
            return
        }
        guard let onSelectPage else {
            errorMessage = "Chưa nối chọn Fanpage thật nên chưa kết nối được."
            return
        }
        selectingPageID = page.id
        statusMessage = nil
        errorMessage = nil
        Task {
            let result = await onSelectPage(page.id)
            await MainActor.run {
                selectingPageID = nil
                if let updated = result.0 {
                    summary = updated
                    relayURL = updated.relayURL
                    appID = updated.appID
                }
                errorMessage = result.1 ?? (result.0 == nil ? "Chưa kết nối được Fanpage. Thử đăng nhập lại." : nil)
                if result.0?.state == .connected {
                    statusMessage = "Đã kết nối Fanpage \(page.name)."
                }
            }
        }
    }

    private func disconnect() {
        guard !isBusy else { return }
        guard let onDisconnect else {
            errorMessage = "Chưa nối ngắt kết nối thật nên token chưa bị xoá."
            return
        }
        let result = onDisconnect()
        if let updated = result.0 {
            summary = updated
            relayURL = updated.relayURL
            appID = updated.appID
        }
        errorMessage = result.1
        if result.1 == nil {
            statusMessage = "Đã ngắt kết nối và xoá token Fanpage khỏi máy."
        }
    }

    private func connect() {
        guard !isBusy else { return }
        save()
        guard errorMessage == nil else { return }
        guard let onConnect else {
            errorMessage = "Chưa nối đăng nhập Facebook thật nên chưa kết nối được."
            return
        }
        isConnecting = true
        summary.state = .connecting
        statusMessage = nil
        errorMessage = nil
        Task {
            let result = await onConnect()
            await MainActor.run {
                isConnecting = false
                if let updated = result.0 {
                    summary = updated
                    relayURL = updated.relayURL
                    appID = updated.appID
                } else if summary.state == .connecting {
                    summary.state = .failed
                }
                errorMessage = result.1 ?? (result.0 == nil ? "Chưa kết nối được Facebook. Thử lại sau ít giây." : nil)
                if result.0?.state == .connected {
                    statusMessage = "Đã kết nối Fanpage."
                } else if result.0?.state == .choosingPage {
                    statusMessage = "Đăng nhập xong. Chọn Fanpage ở danh sách bên dưới."
                }
            }
        }
    }
}

// MARK: - Tác vụ cần xử lý tay

public struct SGJobIssuesView: View {
    @State private var jobs: [SGJob]
    public var onResolve: ((UUID, SGJobManualResolution) -> String?)?
    @State private var pending: PendingResolution?
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private struct PendingResolution: Identifiable {
        let job: SGJob
        let resolution: SGJobManualResolution
        var id: String { "\(job.id.uuidString)-\(resolution.rawValue)" }
    }

    public init(jobs: [SGJob] = [], onResolve: ((UUID, SGJobManualResolution) -> String?)? = nil) {
        _jobs = State(initialValue: jobs.filter { $0.state == .unknown || $0.state == .deadLetter })
        self.onResolve = onResolve
    }

    public var body: some View {
        List {
            Section {
                Text("Tác vụ chưa rõ kết quả có thể đã gửi thật. Kiểm tra trên Zalo/Facebook trước khi đánh dấu hoặc xếp gửi lại để tránh gửi trùng cho khách.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            if let statusMessage {
                Section { Label(statusMessage, systemImage: "checkmark.circle.fill").foregroundColor(.green) }
            }
            if let errorMessage {
                Section { SGErrorBanner(message: errorMessage) }
            }
            Section("Cần xử lý") {
                if jobs.isEmpty {
                    SGEmptyState(systemImage: "checkmark.circle", title: "Không có tác vụ lỗi", message: "Mọi tác vụ chưa rõ kết quả hoặc hết lượt thử sẽ hiện tại đây.")
                } else {
                    ForEach(jobs, id: \.id) { job in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label(stateTitle(job.state), systemImage: job.state == .unknown ? "questionmark.circle.fill" : "exclamationmark.octagon.fill")
                                    .font(.headline)
                                    .foregroundColor(job.state == .unknown ? .orange : .red)
                                Spacer()
                                Text("Lần thử \(job.attempts)/\(job.maxAttempts)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Text(detail(job))
                                .font(.caption)
                                .foregroundColor(.secondary)
                            if let text = job.payload?.text, !text.isEmpty {
                                Text(text)
                                    .font(.subheadline)
                                    .lineLimit(4)
                            }
                            if let lastError = job.lastError, !lastError.isEmpty {
                                Text("Lỗi: \(lastError)")
                                    .font(.caption)
                                    .foregroundColor(.orange)
                            }
                            Menu {
                                if job.state == .unknown {
                                    Button(SGJobManualResolution.markSent.title) { pending = PendingResolution(job: job, resolution: .markSent) }
                                    Button(SGJobManualResolution.markFailed.title) { pending = PendingResolution(job: job, resolution: .markFailed) }
                                }
                                Button(SGJobManualResolution.requeue.title) { pending = PendingResolution(job: job, resolution: .requeue) }
                                Button(SGJobManualResolution.delete.title, role: .destructive) { pending = PendingResolution(job: job, resolution: .delete) }
                            } label: {
                                Label("Xử lý tác vụ", systemImage: "wrench.and.screwdriver.fill")
                            }
                            .frame(minHeight: 44)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Tác vụ cần xử lý")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            pending?.resolution.title ?? "Xử lý tác vụ",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible
        ) {
            if let pending {
                Button(pending.resolution.title, role: pending.resolution == .delete ? .destructive : nil) {
                    resolve(pending)
                }
            }
            Button("Huỷ", role: .cancel) { pending = nil }
        } message: {
            Text(confirmationText)
        }
    }

    private var confirmationText: String {
        guard let pending else { return "" }
        switch pending.resolution {
        case .markSent:
            return "Chỉ chọn khi đã kiểm tra và chắc chắn tin đã tới khách. Tác vụ sẽ đóng, không gửi lại."
        case .markFailed:
            return "Chỉ chọn khi đã kiểm tra và chắc chắn tin chưa được gửi. Tác vụ sẽ đóng ở trạng thái lỗi."
        case .requeue:
            return "Hệ thống tạo tác vụ gửi mới. Nếu tin cũ thực ra đã gửi, khách có thể nhận trùng."
        case .delete:
            return "Xoá hẳn tác vụ khỏi hàng đợi. Nội dung đang chờ sẽ không được gửi."
        }
    }

    private func resolve(_ item: PendingResolution) {
        pending = nil
        guard let onResolve else {
            errorMessage = "Chưa nối xử lý tác vụ thật nên chưa thay đổi được."
            return
        }
        if let message = onResolve(item.job.id, item.resolution) {
            errorMessage = message
            statusMessage = nil
        } else {
            jobs.removeAll { $0.id == item.job.id }
            errorMessage = nil
            statusMessage = "Đã xử lý tác vụ: \(item.resolution.title)."
        }
    }

    private func stateTitle(_ state: SGJobState) -> String {
        switch state {
        case .unknown: return "Chưa rõ đã gửi hay chưa"
        case .deadLetter: return "Hết lượt thử tự động"
        default: return state.rawValue
        }
    }

    private func detail(_ job: SGJob) -> String {
        var parts = [platformTitle(job.account.platform), job.account.localAccountID]
        if let payload = job.payload {
            parts.append(channelTitle(payload.channel))
            if !payload.recipientID.isEmpty { parts.append("Tới \(payload.recipientID)") }
        }
        parts.append(Self.dateText(job.updatedAt))
        return parts.joined(separator: " · ")
    }

    private func platformTitle(_ platform: SGPlatform) -> String {
        switch platform {
        case .telegram: return "Telegram"
        case .zalo: return "Zalo"
        case .facebookPage: return "Facebook Fanpage"
        case .facebookPersonal: return "Facebook cá nhân"
        }
    }

    private func channelTitle(_ channel: SGJobChannel) -> String {
        switch channel {
        case .zaloText: return "Tin Zalo"
        case .zaloMedia: return "Ảnh/file Zalo"
        case .facebookMessage: return "Tin Fanpage"
        case .facebookMedia: return "Ảnh/file Fanpage"
        case .facebookPrivateReply: return "Trả lời bình luận"
        case .telegramMessage: return "Tin Telegram"
        case .generic: return "Tác vụ gửi"
        }
    }

    private static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "vi_VN")
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}


/// Fallback chia sẻ cho iOS 15 (ShareLink chỉ có từ iOS 16).
struct SGShareSheet: UIViewControllerRepresentable {
    let items: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
