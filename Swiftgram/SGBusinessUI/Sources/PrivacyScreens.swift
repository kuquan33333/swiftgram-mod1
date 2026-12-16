import SwiftUI
import UIKit
import SGBusinessCore

/// Màn hình Quyền riêng tư & dữ liệu: khoá Face ID/mật mã, che màn
/// hình đa nhiệm, trần cache avatar/media, thời gian giữ lịch sử,
/// xoá toàn bộ dữ liệu Business. Mọi thao tác đi qua actions của tầng
/// app; callback nil thì báo lỗi rõ, không giả vờ đã lưu/đã xoá.
public struct SGPrivacySettingsView: View {
    @State private var summary: SGPrivacySummary
    public let actions: SGBusinessUIActions
    public var onSummaryChanged: ((SGPrivacySummary) -> Void)?

    @State private var errorMessage: String?
    @State private var noticeMessage: String?
    @State private var isChangingLock = false
    @State private var confirmingClearCache = false
    @State private var showingWipe = false

    public init(
        summary: SGPrivacySummary,
        actions: SGBusinessUIActions,
        onSummaryChanged: ((SGPrivacySummary) -> Void)? = nil
    ) {
        _summary = State(initialValue: summary)
        self.actions = actions
        self.onSummaryChanged = onSummaryChanged
    }

    private var settings: SGPrivacySettings { summary.settings }

    public var body: some View {
        List {
            if let errorMessage {
                Section { SGErrorBanner(message: errorMessage) }
            }
            if let noticeMessage {
                Section {
                    Label(noticeMessage, systemImage: "checkmark.circle.fill")
                        .foregroundColor(.green)
                }
            }

            Section("Khoá Business Suite") {
                Toggle(
                    "Khoá bằng \(summary.authenticationLabel ?? "Face ID/mật mã")",
                    isOn: Binding(
                        get: { settings.appLockEnabled },
                        set: { setAppLock($0) }))
                    .disabled(isChangingLock || summary.authenticationLabel == nil)
                if summary.authenticationLabel == nil {
                    Text("Máy chưa đặt mật mã nên chưa bật khoá được. Hãy đặt mật mã (và bật Face ID/Touch ID nếu có) trong Cài đặt của máy trước.")
                        .font(.caption).foregroundColor(.secondary)
                } else {
                    Text("Mở Business Suite sẽ phải xác thực bằng \(summary.authenticationLabel ?? "Face ID/mật mã"). Bật hoặc tắt khoá cũng phải xác thực.")
                        .font(.caption).foregroundColor(.secondary)
                }
                Picker("Khoá lại sau khi rời ứng dụng", selection: Binding(
                    get: { settings.lockDelay },
                    set: { delay in
                        var updated = settings
                        updated.lockDelay = delay
                        save(updated)
                    })) {
                    ForEach(SGAppLockDelay.allCases, id: \.self) { delay in
                        Text(delay.title).tag(delay)
                    }
                }
                .disabled(!settings.appLockEnabled)
            }

            Section("Màn hình đa nhiệm") {
                Toggle("Che nội dung khi chuyển ứng dụng", isOn: Binding(
                    get: { settings.hideInAppSwitcher },
                    set: { hide in
                        var updated = settings
                        updated.hideInAppSwitcher = hide
                        save(updated)
                    }))
                Text("Khi vuốt xem các ứng dụng đang mở, nội dung bị che kín để người cầm máy không thấy khách hàng và tin nhắn. Bật khoá ở trên thì luôn che, kể cả khi tắt mục này.")
                    .font(.caption).foregroundColor(.secondary)
            }

            Section("Bộ nhớ đệm ảnh") {
                SGValueRow(
                    title: "Đang dùng",
                    value: "\(summary.cacheUsage.megabytesText) · \(summary.cacheUsage.fileCount) tệp")
                Picker("Giới hạn tối đa", selection: Binding(
                    get: { settings.mediaCacheLimitMB },
                    set: { limit in
                        var updated = settings
                        updated.mediaCacheLimitMB = limit
                        save(updated)
                    })) {
                    Text("100 MB").tag(100)
                    Text("150 MB").tag(150)
                    Text("200 MB").tag(200)
                }
                Text("Ảnh đại diện và ảnh khách gửi được giữ trên máy tối đa theo giới hạn này; vượt giới hạn, ảnh lâu không xem nhất tự bị xoá trước.")
                    .font(.caption).foregroundColor(.secondary)
                Button(role: .destructive) {
                    confirmingClearCache = true
                } label: {
                    Text("Xoá bộ nhớ đệm ảnh")
                }
                .disabled(summary.cacheUsage.fileCount == 0)
            }

            Section("Giữ lịch sử") {
                Picker("Giữ lịch sử trong", selection: Binding(
                    get: { settings.historyRetention },
                    set: { retention in
                        var updated = settings
                        updated.historyRetention = retention
                        save(updated)
                    })) {
                    ForEach(SGHistoryRetention.allCases, id: \.self) { retention in
                        Text(retention.title).tag(retention)
                    }
                }
                Text("Chỉ xoá tóm tắt hội thoại cũ, nội dung tác vụ đã xong và nhật ký vận hành quá thời gian chọn. Hồ sơ khách, đơn hàng, lịch hẹn và đồng ý nhận tin vẫn giữ. Hội thoại đã ghim cũng giữ.")
                    .font(.caption).foregroundColor(.secondary)
                if settings.historyRetention != .unlimited {
                    Button {
                        applyRetentionNow()
                    } label: {
                        Text("Dọn lịch sử ngay")
                    }
                }
            }

            Section("Xoá dữ liệu") {
                Button(role: .destructive) {
                    showingWipe = true
                } label: {
                    Label("Xoá toàn bộ dữ liệu Business", systemImage: "trash.fill")
                }
                Text("Xoá khách hàng, hội thoại, đơn hàng, lịch hẹn, tài khoản Zalo/Fanpage đã kết nối, proxy, cấu hình AI và mọi khoá đăng nhập Business trên máy này. Không xoá tài khoản Telegram và dữ liệu trên Zalo/Facebook.")
                    .font(.caption).foregroundColor(.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Quyền riêng tư & dữ liệu")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Xoá bộ nhớ đệm ảnh?",
            isPresented: $confirmingClearCache,
            titleVisibility: .visible
        ) {
            Button("Xoá bộ nhớ đệm", role: .destructive) { clearCache() }
            Button("Huỷ", role: .cancel) {}
        } message: {
            Text("Ảnh đại diện sẽ tải lại khi cần. Dữ liệu khách hàng không bị ảnh hưởng.")
        }
        .sheet(isPresented: $showingWipe) {
            SGWipeBusinessDataView(actions: actions) { wipedSummary in
                summary = wipedSummary
                onSummaryChanged?(wipedSummary)
                noticeMessage = "Đã xoá toàn bộ dữ liệu Business trên máy này."
                errorMessage = nil
            }
        }
    }

    private func save(_ updated: SGPrivacySettings) {
        guard let onChanged = actions.onPrivacySettingsChanged else {
            errorMessage = "Chưa nối lưu cấu hình nên lựa chọn chưa được lưu."
            return
        }
        guard let saved = onChanged(updated) else {
            errorMessage = "Chưa lưu được lựa chọn. Thử lại."
            return
        }
        summary = saved
        errorMessage = nil
        onSummaryChanged?(saved)
    }

    private func setAppLock(_ enabled: Bool) {
        guard let onSetLock = actions.onSetAppLockEnabled else {
            errorMessage = "Chưa nối xác thực nên chưa đổi được khoá."
            return
        }
        isChangingLock = true
        Task {
            let error = await onSetLock(enabled)
            isChangingLock = false
            if let error {
                errorMessage = error
                return
            }
            var updated = summary
            updated.settings.appLockEnabled = enabled
            updated.lockRequiredAtEntry = false
            summary = updated
            errorMessage = nil
            noticeMessage = enabled
                ? "Đã bật khoá Business Suite."
                : "Đã tắt khoá Business Suite."
            onSummaryChanged?(updated)
        }
    }

    private func clearCache() {
        guard let onClear = actions.onClearMediaCache,
              let saved = onClear() else {
            errorMessage = "Chưa xoá được bộ nhớ đệm ảnh. Thử lại."
            return
        }
        summary = saved
        errorMessage = nil
        noticeMessage = "Đã xoá bộ nhớ đệm ảnh."
        onSummaryChanged?(saved)
    }

    private func applyRetentionNow() {
        guard let onApply = actions.onApplyHistoryRetention,
              let result = onApply() else {
            errorMessage = "Chưa dọn được lịch sử. Thử lại."
            return
        }
        errorMessage = nil
        noticeMessage = result.total == 0
            ? "Không có lịch sử nào quá thời gian đã chọn."
            : "Đã xoá \(result.conversations) hội thoại cũ, nội dung \(result.jobs) tác vụ đã xong, \(result.auditEntries) dòng nhật ký."
    }
}

/// Xác nhận xoá toàn bộ: phải gõ đúng cụm từ, một lần chạm nhầm không
/// xoá được. Liệt kê rõ xoá gì và không xoá gì trước khi bấm.
struct SGWipeBusinessDataView: View {
    public let actions: SGBusinessUIActions
    public var onWiped: (SGPrivacySummary) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var confirmation = ""
    @State private var errorMessage: String?
    @State private var isWiping = false

    private var canWipe: Bool {
        SGBusinessDataWipe.isConfirmationValid(confirmation) && !isWiping
    }

    var body: some View {
        NavigationView {
            List {
                if let errorMessage {
                    Section { SGErrorBanner(message: errorMessage) }
                }
                Section("Sẽ bị xoá trên máy này") {
                    Label("Khách hàng, hội thoại, đơn hàng, lịch hẹn, chiến dịch", systemImage: "person.2.fill")
                    Label("Phiên đăng nhập Zalo, token Fanpage, khoá relay", systemImage: "key.fill")
                    Label("Proxy, cấu hình AI, luật trả lời tự động", systemImage: "gearshape.fill")
                    Label("Bộ nhớ đệm ảnh và cài đặt Business Suite", systemImage: "photo.fill")
                }
                Section("Không bị xoá") {
                    Label("Tài khoản và tin nhắn Telegram gốc", systemImage: "paperplane.fill")
                    Label("Dữ liệu trên Zalo, Facebook và máy chủ relay", systemImage: "cloud.fill")
                    Label("Tệp sao lưu bạn đã tự lưu ở nơi khác", systemImage: "doc.fill")
                }
                Section {
                    Text("Gõ \(SGBusinessDataWipe.confirmationPhrase) để xác nhận. Xoá xong không khôi phục được nếu chưa có tệp sao lưu mã hoá.")
                        .font(.subheadline)
                    TextField(SGBusinessDataWipe.confirmationPhrase, text: $confirmation)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled(true)
                        .accessibilityLabel("Gõ \(SGBusinessDataWipe.confirmationPhrase) để xác nhận xoá")
                    Button(role: .destructive) {
                        wipe()
                    } label: {
                        if isWiping {
                            ProgressView()
                        } else {
                            Text("Xoá toàn bộ dữ liệu Business")
                        }
                    }
                    .disabled(!canWipe)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Xoá toàn bộ dữ liệu")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Huỷ") { dismiss() }
                        .disabled(isWiping)
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func wipe() {
        guard let onWipe = actions.onWipeAllBusinessData else {
            errorMessage = "Chưa nối xoá dữ liệu nên chưa xoá được gì."
            return
        }
        isWiping = true
        // Xoá SQLite + VACUUM có thể mất một lúc với dữ liệu lớn: chạy
        // ngoài luồng giao diện, xong mới đóng màn hình và báo kết quả.
        // Detached chỉ bắt giá trị Sendable (onWipe đã @Sendable, chuỗi
        // xác nhận copy ra local), không bắt cả View/@State/dismiss.
        let confirmationText = confirmation
        Task {
            let error = await Task.detached(priority: .userInitiated) {
                onWipe(confirmationText)
            }.value
            isWiping = false
            if let error {
                errorMessage = error
            } else {
                onWiped(SGPrivacySummary())
                dismiss()
            }
        }
    }
}
