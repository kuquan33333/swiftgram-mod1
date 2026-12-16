import SwiftUI
import SGBusinessCore

// MARK: - Kết nối API ngân hàng & vận chuyển (cấu hình được)
//
// App chưa nối sẵn ngân hàng/hãng vận chuyển cụ thể nào. Người bán tự
// cấu hình địa chỉ máy chủ (relay/dịch vụ trung gian của họ, hoặc API
// hãng cấp theo hợp đồng generic), khoá cất trong Keychain. Tiền kéo
// về vào hộp chờ đối soát, không tự gán đơn; trạng thái vận đơn áp
// theo luật chuyển trạng thái hiện có.

struct SGConnectorsView: View {
    @Binding var connectors: [SGConnectorSummary]
    @Binding var payments: [SGPaymentRecord]
    @Binding var shipments: [SGShipment]
    var onSaveConnector: ((SGExternalConnectorConfig, String, String)
        -> (String?, [SGConnectorSummary]))?
    var onDeleteConnector: ((UUID) -> (String?, [SGConnectorSummary]))?
    var onSyncConnector: ((UUID) async
        -> (SGConnectorSyncSummary, [SGPaymentRecord], [SGShipment],
            [SGConnectorSummary]))?
    var onTestConnector: ((UUID, String) async -> SGConnectorSyncSummary)?

    @State private var editing: SGConnectorEditItem?
    @State private var pendingDelete: SGConnectorSummary?
    @State private var busyID: UUID?
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    var body: some View {
        List {
            if let statusMessage {
                Section { SGCRMStatusBanner(message: statusMessage) }
            }
            if let errorMessage {
                Section { SGErrorBanner(message: errorMessage) }
            }
            Section {
                Text("App chưa nối sẵn ngân hàng hay hãng vận chuyển cụ thể nào. Kết nối ở đây gọi máy chủ anh tự cấu hình (relay/dịch vụ trung gian của shop, hoặc API hãng cấp cho tài khoản của anh) theo dạng JSON chung của app. Khoá API/mật khẩu cất trong Keychain của máy, không lưu cùng cấu hình.")
                    .font(.subheadline).foregroundColor(.secondary)
                Text("Tiền ngân hàng kéo về nằm trong hộp chờ đối soát để anh xác nhận gán đơn như ghi tay. Trạng thái vận đơn chỉ cập nhật khi chuyển trạng thái hợp lệ.")
                    .font(.subheadline).foregroundColor(.secondary)
            }
            if connectors.isEmpty {
                Section {
                    SGEmptyState(
                        systemImage: "link.circle",
                        title: "Chưa có kết nối nào",
                        message: "Bấm dấu + để thêm kết nối ngân hàng hoặc vận chuyển khi đã có địa chỉ máy chủ và khoá API.")
                }
            }
            ForEach(connectors) { summary in
                Section(summary.config.displayName) {
                    connectorRows(summary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Kết nối ngân hàng & vận chuyển")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        editing = SGConnectorEditItem(
                            summary: nil, kind: .bank)
                    } label: {
                        Label("Thêm kết nối ngân hàng", systemImage: "building.columns")
                    }
                    Button {
                        editing = SGConnectorEditItem(
                            summary: nil, kind: .carrier)
                    } label: {
                        Label("Thêm kết nối vận chuyển", systemImage: "shippingbox")
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Thêm kết nối")
            }
        }
        .sheet(item: $editing) { item in
            SGConnectorFormView(
                summary: item.summary, kind: item.kind,
                onSave: { config, secret, webhookSecret in
                    save(config, secret: secret, webhookSecret: webhookSecret)
                },
                onTest: onTestConnector)
        }
        .confirmationDialog(
            "Xoá kết nối này?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Xoá kết nối và khoá", role: .destructive) {
                if let pendingDelete { delete(pendingDelete) }
                pendingDelete = nil
            }
            Button("Huỷ", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("Cấu hình và khoá trong Keychain sẽ bị xoá. Tiền và vận đơn đã đồng bộ trước đó vẫn giữ trong đối soát.")
        }
    }

    @ViewBuilder
    private func connectorRows(_ summary: SGConnectorSummary) -> some View {
        let config = summary.config
        SGValueRow(title: "Loại", value: config.kind.title)
        SGValueRow(title: "Cách nhận dữ liệu", value: config.mode.title)
        SGValueRow(
            title: "Máy chủ",
            value: config.baseURL?.host ?? config.baseURLString)
        if config.kind == .carrier, let carrier = config.carrier {
            SGValueRow(title: "Hãng áp dụng", value: carrier.title)
        }
        SGValueRow(
            title: "Khoá xác thực",
            value: !config.authScheme.needsSecret
                ? "Không dùng"
                : (summary.hasSecret ? "Đã cất trong Keychain" : "Chưa nhập"))
        if let readiness = summary.readinessMessage {
            Text(readiness)
                .font(.subheadline).foregroundColor(.orange)
        }
        if let lastSyncAt = config.lastSyncAt {
            SGValueRow(
                title: "Đồng bộ gần nhất",
                value: SGCRMDateText.short(lastSyncAt))
        }
        if let message = config.lastSyncMessage, !message.isEmpty {
            Text(message)
                .font(.caption).foregroundColor(.secondary)
        }
        Button {
            sync(summary)
        } label: {
            HStack {
                if busyID == summary.id { ProgressView() }
                Label(
                    busyID == summary.id ? "Đang đồng bộ…" : "Đồng bộ ngay",
                    systemImage: "arrow.triangle.2.circlepath")
            }
        }
        .disabled(busyID != nil || summary.readinessMessage != nil)
        Button {
            editing = SGConnectorEditItem(summary: summary, kind: config.kind)
        } label: {
            Label("Sửa cấu hình & khoá", systemImage: "slider.horizontal.3")
        }
        .disabled(busyID != nil)
        Button(role: .destructive) {
            pendingDelete = summary
        } label: {
            Label("Xoá kết nối", systemImage: "trash")
        }
        .disabled(busyID != nil)
    }

    private func save(
        _ config: SGExternalConnectorConfig, secret: String,
        webhookSecret: String
    ) -> String? {
        guard let onSaveConnector else {
            return "Chưa nối lưu cấu hình kết nối nên chưa lưu được."
        }
        let (error, refreshed) = onSaveConnector(config, secret, webhookSecret)
        if let error { return error }
        connectors = refreshed
        statusMessage = "Đã lưu kết nối “\(config.displayName)”. Bấm Đồng bộ ngay để kéo dữ liệu."
        errorMessage = nil
        return nil
    }

    private func delete(_ summary: SGConnectorSummary) {
        guard let onDeleteConnector else {
            errorMessage = "Chưa nối xoá kết nối."
            return
        }
        let (error, refreshed) = onDeleteConnector(summary.id)
        if let error {
            errorMessage = error
            statusMessage = nil
            return
        }
        connectors = refreshed
        statusMessage = "Đã xoá kết nối “\(summary.config.displayName)” và khoá của nó."
        errorMessage = nil
    }

    private func sync(_ summary: SGConnectorSummary) {
        guard let onSyncConnector else {
            errorMessage = "Chưa nối đồng bộ kết nối."
            return
        }
        busyID = summary.id
        statusMessage = nil
        errorMessage = nil
        Task { @MainActor in
            let (result, newPayments, newShipments, refreshed) =
                await onSyncConnector(summary.id)
            payments = newPayments
            shipments = newShipments
            connectors = refreshed
            busyID = nil
            if result.isError {
                errorMessage = result.message
            } else {
                statusMessage = result.message
            }
        }
    }
}

struct SGConnectorEditItem: Identifiable {
    let summary: SGConnectorSummary?
    let kind: SGConnectorKind
    var id: String { summary?.id.uuidString ?? "new-\(kind.rawValue)" }
}

// MARK: - Form cấu hình một kết nối

struct SGConnectorFormView: View {
    let summary: SGConnectorSummary?
    var onSave: (SGExternalConnectorConfig, String, String) -> String?
    var onTest: ((UUID, String) async -> SGConnectorSyncSummary)?
    @Environment(\.dismiss) private var dismiss

    @State private var configID: UUID
    @State private var kind: SGConnectorKind
    @State private var mode: SGConnectorMode
    @State private var displayName: String
    @State private var baseURLString: String
    @State private var authScheme: SGConnectorAuthScheme
    @State private var authHeaderName: String
    @State private var username: String
    @State private var carrierRaw: String
    @State private var transactionsPath: String
    @State private var trackingPath: String
    @State private var eventsPath: String
    @State private var isEnabled: Bool
    @State private var secret = ""
    @State private var webhookSecret = ""
    @State private var sampleTrackingCode = ""
    // Ánh xạ trường (nâng cao)
    @State private var itemsPath: String
    @State private var itemPath: String
    @State private var transactionIDPath: String
    @State private var amountPath: String
    @State private var contentPath: String
    @State private var datePath: String
    @State private var trackingCodePath: String
    @State private var statusPath: String
    @State private var codAmountPath: String
    @State private var carrierFeePath: String
    @State private var statusMappingText: String
    @State private var showingAdvanced = false
    @State private var isTesting = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    init(
        summary: SGConnectorSummary?, kind: SGConnectorKind,
        onSave: @escaping (SGExternalConnectorConfig, String, String) -> String?,
        onTest: ((UUID, String) async -> SGConnectorSyncSummary)? = nil
    ) {
        self.summary = summary
        self.onSave = onSave
        self.onTest = onTest
        let config = summary?.config ?? SGExternalConnectorConfig(kind: kind)
        _configID = State(initialValue: config.id)
        _kind = State(initialValue: config.kind)
        _mode = State(initialValue: config.mode)
        _displayName = State(initialValue: config.displayName)
        _baseURLString = State(initialValue: config.baseURLString)
        _authScheme = State(initialValue: config.authScheme)
        _authHeaderName = State(initialValue: config.authHeaderName)
        _username = State(initialValue: config.username)
        _carrierRaw = State(initialValue: config.carrier?.rawValue ?? "")
        _transactionsPath = State(initialValue: config.transactionsPath)
        _trackingPath = State(initialValue: config.trackingPath)
        _eventsPath = State(initialValue: config.eventsPath)
        _isEnabled = State(initialValue: config.isEnabled)
        _itemsPath = State(initialValue: config.fieldMapping.itemsPath)
        _itemPath = State(initialValue: config.fieldMapping.itemPath)
        _transactionIDPath = State(
            initialValue: config.fieldMapping.transactionIDPath)
        _amountPath = State(initialValue: config.fieldMapping.amountPath)
        _contentPath = State(initialValue: config.fieldMapping.contentPath)
        _datePath = State(initialValue: config.fieldMapping.datePath)
        _trackingCodePath = State(
            initialValue: config.fieldMapping.trackingCodePath)
        _statusPath = State(initialValue: config.fieldMapping.statusPath)
        _codAmountPath = State(initialValue: config.fieldMapping.codAmountPath)
        _carrierFeePath = State(
            initialValue: config.fieldMapping.carrierFeePath)
        _statusMappingText = State(initialValue: config.statusMappingText)
    }

    private func currentConfig() -> SGExternalConnectorConfig {
        let parsed = SGExternalConnectorConfig.parseStatusMappingText(
            statusMappingText)
        return SGExternalConnectorConfig(
            id: configID, kind: kind, mode: mode,
            displayName: displayName, baseURLString: baseURLString,
            authScheme: authScheme, authHeaderName: authHeaderName,
            username: username,
            carrier: SGCarrier(rawValue: carrierRaw),
            transactionsPath: transactionsPath,
            trackingPath: trackingPath, eventsPath: eventsPath,
            fieldMapping: SGConnectorFieldMapping(
                itemsPath: itemsPath, itemPath: itemPath,
                transactionIDPath: transactionIDPath,
                amountPath: amountPath, contentPath: contentPath,
                datePath: datePath, trackingCodePath: trackingCodePath,
                statusPath: statusPath, codAmountPath: codAmountPath,
                carrierFeePath: carrierFeePath),
            statusMapping: kind == .carrier
                ? parsed.mapping
                : (summary?.config.statusMapping
                    ?? SGExternalConnectorConfig.defaultStatusMapping),
            isEnabled: isEnabled,
            createdAt: summary?.config.createdAt ?? Date())
    }

    var body: some View {
        NavigationView {
            Form {
                if let statusMessage {
                    Section { SGCRMStatusBanner(message: statusMessage) }
                }
                if let errorMessage {
                    Section { SGErrorBanner(message: errorMessage) }
                }
                Section("Kết nối") {
                    Picker("Loại", selection: $kind) {
                        ForEach(SGConnectorKind.allCases, id: \.rawValue) {
                            Text($0.title).tag($0)
                        }
                    }
                    .disabled(summary != nil)
                    TextField(
                        kind == .bank
                            ? "Tên kết nối, vd Relay ngân hàng của shop"
                            : "Tên kết nối, vd Relay vận chuyển của shop",
                        text: $displayName)
                    Picker("Cách nhận dữ liệu", selection: $mode) {
                        ForEach(SGConnectorMode.allCases, id: \.rawValue) {
                            Text($0.title).tag($0)
                        }
                    }
                    TextField("Địa chỉ máy chủ https://…", text: $baseURLString)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                    if kind == .carrier {
                        Picker("Hãng áp dụng", selection: $carrierRaw) {
                            Text("Mọi hãng có mã vận đơn").tag("")
                            ForEach(SGCarrier.allCases, id: \.rawValue) {
                                Text($0.title).tag($0.rawValue)
                            }
                        }
                    }
                    Toggle("Bật kết nối", isOn: $isEnabled)
                }
                Section("Đường dẫn trên máy chủ") {
                    if mode == .webhookInbox {
                        TextField("Hộp thư sự kiện, vd events", text: $eventsPath)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                        Text("Relay của anh nhận webhook từ hãng, xếp hàng sự kiện và ký HMAC-SHA256 từng sự kiện. App iOS không nhận webhook trực tiếp được vì không có địa chỉ công khai.")
                            .font(.caption).foregroundColor(.secondary)
                    } else if kind == .bank {
                        TextField(
                            "Danh sách giao dịch, vd transactions",
                            text: $transactionsPath)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                    } else {
                        TextField(
                            "Tra vận đơn, vd shipments/{trackingCode}",
                            text: $trackingPath)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                    }
                }
                Section("Xác thực") {
                    Picker("Cách xác thực", selection: $authScheme) {
                        ForEach(SGConnectorAuthScheme.allCases, id: \.rawValue) {
                            Text($0.title).tag($0)
                        }
                    }
                    if authScheme == .apiKeyHeader {
                        TextField("Tên header, vd X-Api-Key", text: $authHeaderName)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                    }
                    if authScheme == .basic {
                        TextField("Tên đăng nhập", text: $username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                    }
                    if authScheme.needsSecret {
                        SecureField(
                            summary?.hasSecret == true
                                ? "Khoá đã lưu trong Keychain — nhập để đổi"
                                : (authScheme == .basic
                                    ? "Mật khẩu" : "API key / token"),
                            text: $secret)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                    }
                    if mode == .webhookInbox {
                        SecureField(
                            summary?.hasWebhookSecret == true
                                ? "Khoá webhook đã lưu — nhập để đổi"
                                : "Khoá kiểm chữ ký webhook của relay",
                            text: $webhookSecret)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                    }
                    Text("Khoá chỉ cất trong Keychain của máy này, không gửi đi đâu ngoài máy chủ anh cấu hình ở trên. Không nhập mật khẩu đăng nhập ngân hàng hay mã OTP vào đây — chỉ dùng API key/token hãng hoặc dịch vụ trung gian cấp cho việc này.")
                        .font(.caption).foregroundColor(.secondary)
                }
                Section {
                    DisclosureGroup(
                        "Ánh xạ trường JSON (nâng cao)",
                        isExpanded: $showingAdvanced
                    ) {
                        Text("Chỉ sửa khi máy chủ trả tên trường khác mặc định của app. Đường dẫn chấm, vd data.items hoặc transaction.amount.")
                            .font(.caption).foregroundColor(.secondary)
                        if kind == .bank || mode == .webhookInbox {
                            mappingField("Mảng dữ liệu", $itemsPath)
                        }
                        if kind == .carrier {
                            mappingField("Object vận đơn", $itemPath)
                            mappingField("Mã vận đơn", $trackingCodePath)
                            mappingField("Trạng thái", $statusPath)
                            mappingField("Tiền COD", $codAmountPath)
                            mappingField("Phí trả hãng", $carrierFeePath)
                        }
                        if kind == .bank {
                            mappingField("Mã giao dịch", $transactionIDPath)
                            mappingField("Số tiền (âm là tiền ra)", $amountPath)
                            mappingField("Nội dung chuyển khoản", $contentPath)
                            mappingField("Ngày giao dịch", $datePath)
                        }
                        if kind == .carrier {
                            Text("Ánh xạ trạng thái, mỗi dòng một cặp mã_máy_chủ=trạng_thái_app. Trạng thái app: preparing, handedOver, inTransit, outForDelivery, delivered, deliveryFailed, returned, cancelled.")
                                .font(.caption).foregroundColor(.secondary)
                            TextEditor(text: $statusMappingText)
                                .frame(minHeight: 140)
                                .font(.system(.footnote, design: .monospaced))
                                .autocorrectionDisabled(true)
                        }
                    }
                }
                if summary != nil, onTest != nil {
                    Section("Kiểm tra kết nối") {
                        if kind == .carrier, mode == .restPoll {
                            TextField(
                                "Mã vận đơn thật để tra thử",
                                text: $sampleTrackingCode)
                                .textInputAutocapitalization(.characters)
                                .autocorrectionDisabled(true)
                        }
                        Button {
                            test()
                        } label: {
                            HStack {
                                if isTesting { ProgressView() }
                                Text(isTesting
                                    ? "Đang kiểm tra…"
                                    : "Kiểm tra kết nối (không ghi dữ liệu)")
                            }
                        }
                        .disabled(isTesting)
                        Text("Kiểm tra dùng cấu hình đã lưu. Sửa địa chỉ/khoá thì bấm Lưu trước rồi kiểm tra lại.")
                            .font(.caption).foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle(summary == nil ? "Thêm kết nối" : "Sửa kết nối")
            .navigationBarTitleDisplayMode(.inline)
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

    private func mappingField(
        _ title: String, _ text: Binding<String>
    ) -> some View {
        HStack {
            Text(title).font(.subheadline)
            Spacer()
            TextField(title, text: text)
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
        }
    }

    private func save() {
        let config = currentConfig()
        if kind == .carrier {
            let parsed = SGExternalConnectorConfig.parseStatusMappingText(
                statusMappingText)
            if parsed.skippedLines > 0 {
                errorMessage = "Có \(parsed.skippedLines) dòng ánh xạ trạng thái chưa đúng dạng mã_máy_chủ=trạng_thái_app nên chưa lưu. Sửa các dòng đó rồi lưu lại."
                statusMessage = nil
                return
            }
        }
        if let error = config.validationError {
            errorMessage = error
            statusMessage = nil
            return
        }
        if let error = onSave(config, secret, webhookSecret) {
            errorMessage = error
            statusMessage = nil
            return
        }
        dismiss()
    }

    private func test() {
        guard let onTest, let summary else { return }
        isTesting = true
        statusMessage = nil
        errorMessage = nil
        Task { @MainActor in
            let result = await onTest(summary.id, sampleTrackingCode)
            isTesting = false
            if result.isError {
                errorMessage = result.message
            } else {
                statusMessage = result.message
            }
        }
    }
}
