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
    @State private var summary: SGZaloConnectionSummary
    @State private var errorMessage: String?
    @State private var isWorking = false
    @State private var secondsLeft: Int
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
        .task { await pollLoop() }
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
        }
        #else
        Image(systemName: "qrcode").font(.system(size: 96)).foregroundColor(.secondary)
            .frame(maxWidth: 240).aspectRatio(1, contentMode: .fit)
        #endif
    }

    private func pollLoop() async {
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
            isWorking = true
            let (next, error) = await onPoll(summary.accountKey)
            isWorking = false
            if let next { summary = next }
            if let error {
                // Lỗi mạng tạm thời không giết luồng QR: hiện lỗi và poll tiếp
                // tới khi hết hạn/terminal.
                errorMessage = error
            } else {
                errorMessage = nil
            }
            if summary.isTerminal { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }
    }

    private func restart() {
        guard let onRestart else {
            errorMessage = "Chưa nối đăng nhập Zalo nên chưa lấy được mã mới."
            return
        }
        isWorking = true
        errorMessage = nil
        Task {
            let (next, error) = await onRestart(summary.accountKey)
            isWorking = false
            if let next {
                summary = next
                secondsLeft = max(0, Int((next.qrExpiresAt ?? Date()).timeIntervalSinceNow))
                await pollLoop()
            }
            errorMessage = error
        }
    }
}
