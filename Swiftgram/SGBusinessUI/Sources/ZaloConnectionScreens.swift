import SwiftUI
import SGBusinessCore
#if canImport(UIKit)
import UIKit
#endif

/// Trạng thái phiên Zalo cho giao diện. Không chứa cookie/secret.
public struct SGZaloConnectionSummary: Identifiable, Equatable, Sendable {
    public var id: String { accountKey.description }
    public var accountKey: SGAccountKey
    public var displayName: String
    public var state: String
    public var qrImageBase64: String?
    public var qrExpiresAt: Date?
    public var detail: String?

    public init(accountKey: SGAccountKey, displayName: String, state: String,
                qrImageBase64: String? = nil, qrExpiresAt: Date? = nil, detail: String? = nil) {
        self.accountKey = accountKey
        self.displayName = displayName
        self.state = state
        self.qrImageBase64 = qrImageBase64
        self.qrExpiresAt = qrExpiresAt
        self.detail = detail
    }

    public var stateTitle: String {
        switch state {
        case "waitingScan": return "Chờ quét mã"
        case "scanned": return "Đã quét, chờ xác nhận"
        case "authorized": return "Đã đăng nhập"
        case "listening": return "Đang nghe tin"
        case "expired": return "Mã QR đã hết hạn"
        case "failed": return "Đăng nhập lỗi"
        case "needsLogin": return "Cần đăng nhập lại"
        default: return "Chưa đăng nhập"
        }
    }

    public var isTerminal: Bool {
        ["authorized", "listening", "expired", "failed"].contains(state)
    }
}

public struct SGZaloQRView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var summary: SGZaloConnectionSummary
    @State private var errorMessage: String?
    @State private var isWorking = false
    @State private var secondsLeft: Int
    /// Poll sau khi lấy mã mới chạy ngoài `.task` nên phải tự huỷ khi đóng sheet,
    /// nếu không nó vẫn gọi onPoll sau khi màn hình đã biến mất.
    @State private var restartTask: Task<Void, Never>?
    public var onPoll: ((SGAccountKey) async -> (SGZaloConnectionSummary?, String?))?
    public var onRestart: ((SGAccountKey) async -> (SGZaloConnectionSummary?, String?))?

    public init(summary: SGZaloConnectionSummary,
                onPoll: ((SGAccountKey) async -> (SGZaloConnectionSummary?, String?))? = nil,
                onRestart: ((SGAccountKey) async -> (SGZaloConnectionSummary?, String?))? = nil) {
        _summary = State(initialValue: summary)
        _secondsLeft = State(initialValue: max(0, Int((summary.qrExpiresAt ?? Date()).timeIntervalSinceNow)))
        self.onPoll = onPoll
        self.onRestart = onRestart
    }

    public var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    qrImage
                    Text(summary.stateTitle).font(.headline)
                    if summary.state == "waitingScan" {
                        Text("Mở Zalo trên điện thoại, quét mã và xác nhận đăng nhập. Mã còn \(secondsLeft) giây.")
                            .font(.subheadline).foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    } else if summary.state == "scanned" {
                        Text("Đã quét. Bấm xác nhận đăng nhập trong app Zalo.")
                            .font(.subheadline).foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    if isWorking { ProgressView("Đang chờ Zalo…") }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            if let detail = summary.detail {
                Section { Text(detail).font(.subheadline).foregroundColor(.secondary) }
            }
            if let errorMessage {
                Section { SGErrorBanner(message: errorMessage) }
            }
            if summary.state == "expired" || summary.state == "failed" {
                Section {
                    Button("Lấy mã QR mới") { restart() }
                        .disabled(isWorking)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Đăng nhập Zalo")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // Sheet này trước đây chỉ đóng được bằng vuốt xuống: VoiceOver và
            // trạng thái đã đăng nhập/hết hạn cần nút đóng rõ ràng.
            ToolbarItem(placement: .cancellationAction) {
                Button(summary.isTerminal ? "Đóng" : "Huỷ") { dismiss() }
            }
        }
        .task { await pollLoop() }
        .onDisappear { restartTask?.cancel() }
    }

    @ViewBuilder private var qrImage: some View {
        #if canImport(UIKit)
        if let base64 = summary.qrImageBase64,
           let data = Data(base64Encoded: base64),
           let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable().interpolation(.none)
                .frame(maxWidth: 240).aspectRatio(1, contentMode: .fit)
                .background(Color.white)
                .cornerRadius(12)
                .accessibilityLabel("Mã QR đăng nhập Zalo")
        } else {
            Image(systemName: "qrcode")
                .font(.system(size: 96)).foregroundColor(.secondary)
                .frame(maxWidth: 240).aspectRatio(1, contentMode: .fit)
                .accessibilityLabel("Chưa có mã QR")
        }
        #else
        Image(systemName: "qrcode").font(.system(size: 96)).foregroundColor(.secondary)
            .frame(maxWidth: 240).aspectRatio(1, contentMode: .fit)
            .accessibilityLabel("Chưa có mã QR")
        #endif
    }

    private func pollLoop() async {
        // Giữ trạng thái chờ suốt vòng poll thay vì tắt/bật mỗi lượt khiến
        // ProgressView nhấp nháy mỗi 1,5 giây.
        isWorking = true
        defer { isWorking = false }
        while !summary.isTerminal && !Task.isCancelled {
            if let expiresAt = summary.qrExpiresAt {
                secondsLeft = max(0, Int(expiresAt.timeIntervalSinceNow))
                if secondsLeft == 0 && summary.state == "waitingScan" {
                    summary.state = "expired"
                    return
                }
            }
            guard let onPoll else {
                errorMessage = "Chưa nối đăng nhập Zalo nên chưa kiểm tra được mã QR."
                return
            }
            let (next, error) = await onPoll(summary.accountKey)
            if Task.isCancelled { return }
            if let next {
                summary = next
                secondsLeft = max(0, Int((next.qrExpiresAt ?? Date()).timeIntervalSinceNow))
            }
            if let error {
                // Lỗi mạng tạm thời không giết luồng QR: hiện lỗi và poll tiếp
                // tới khi hết hạn/terminal.
                errorMessage = error
            } else if next == nil {
                // Adapter trả (nil, nil) không được thành im lặng vô hạn.
                errorMessage = "Chưa nhận được trạng thái mã QR từ Zalo. Đang thử lại…"
            } else {
                errorMessage = nil
            }
            if summary.isTerminal { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }
    }

    private func restart() {
        guard !isWorking else { return }
        guard let onRestart else {
            errorMessage = "Chưa nối đăng nhập Zalo nên chưa lấy được mã mới."
            return
        }
        isWorking = true
        errorMessage = nil
        let accountKey = summary.accountKey
        restartTask?.cancel()
        restartTask = Task {
            let (next, error) = await onRestart(accountKey)
            if Task.isCancelled { return }
            if let next {
                summary = next
                secondsLeft = max(0, Int((next.qrExpiresAt ?? Date()).timeIntervalSinceNow))
                // Gán lỗi của lượt lấy mã TRƯỚC khi poll: gán sau pollLoop sẽ
                // xoá mất lỗi poll vừa hiện (error ở đây thường là nil).
                errorMessage = error
                await pollLoop()
            } else {
                isWorking = false
                errorMessage = error ?? "Chưa lấy được mã QR mới. Thử lại sau ít giây."
            }
        }
    }
}
