import Foundation
import SGBusinessStorage
import SGFacebookPage
#if canImport(AuthenticationServices) && canImport(UIKit)
import AuthenticationServices
import UIKit
#endif

/// Adapter Keychain cho `SGFBSecretStore`: token Page chỉ nằm trong Keychain,
/// model/tóm tắt giao diện chỉ giữ tokenRef.
struct SGKeychainSecretStore: SGFBSecretStore {
    let keychain = SGBusinessKeychain()

    func setSecret(_ value: String, ref: String) throws {
        try keychain.set(Data(value.utf8), account: ref)
    }

    func secret(ref: String) throws -> String? {
        guard let data = try keychain.get(account: ref) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func deleteSecret(ref: String) {
        keychain.delete(account: ref)
    }
}

enum SGFanpageAuthError: Error {
    case cancelled
    case unavailable(String)
    case failed(String)

    var message: String {
        switch self {
        case .cancelled:
            return "Đã huỷ đăng nhập Facebook. Fanpage chưa thay đổi."
        case .unavailable(let detail), .failed(let detail):
            return detail
        }
    }
}

/// Mở đăng nhập Facebook bằng ASWebAuthenticationSession: hệ thống giữ phiên
/// trình duyệt riêng, app chỉ nhận callback `swiftgram-business://facebook-oauth`
/// do relay chuyển tiếp code/state về. Không nhúng WebView tự chế.
/// Nền tảng không có AuthenticationServices/UIKit thì báo rõ, không giả vờ.
@MainActor
final class SGFanpageAuthPresenter: NSObject {
    #if canImport(AuthenticationServices) && canImport(UIKit)
    private var session: ASWebAuthenticationSession?
    /// Cửa sổ neo phiên đăng nhập, chụp trên MainActor lúc authenticate.
    /// `presentationAnchor` là nonisolated nên không chạm UIApplication
    /// ở đó; cũng không dùng `MainActor.assumeIsolated` (chỉ iOS 17+,
    /// deployment target là iOS 15).
    private nonisolated let anchorBox = SGFanpageAnchorBox()
    #endif

    func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        #if canImport(AuthenticationServices) && canImport(UIKit)
        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: callbackScheme
            ) { [weak self] callbackURL, error in
                self?.session = nil
                if let callbackURL {
                    continuation.resume(returning: callbackURL)
                    return
                }
                if let authError = error as? ASWebAuthenticationSessionError,
                   authError.code == .canceledLogin {
                    continuation.resume(throwing: SGFanpageAuthError.cancelled)
                    return
                }
                continuation.resume(throwing: SGFanpageAuthError.failed(
                    "Không mở được đăng nhập Facebook: \(error?.localizedDescription ?? "lỗi không rõ")"))
            }
            anchorBox.window = Self.currentKeyWindow()
            session.presentationContextProvider = self
            // Dùng phiên Safari hệ thống để người dùng không phải nhập lại
            // mật khẩu Facebook nếu đã đăng nhập; app không thấy mật khẩu.
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            if !session.start() {
                self.session = nil
                continuation.resume(throwing: SGFanpageAuthError.unavailable(
                    "Không mở được màn đăng nhập Facebook trên máy này. Thử lại sau khi mở lại ứng dụng."))
            }
        }
        #else
        throw SGFanpageAuthError.unavailable(
            "Đăng nhập Facebook chỉ mở được trong ứng dụng iOS.")
        #endif
    }
}

#if canImport(AuthenticationServices) && canImport(UIKit)
/// Hộp giữ yếu cửa sổ neo, khoá bằng NSLock để đọc/ghi an toàn từ
/// MainActor (lúc authenticate) và nonisolated presentationAnchor.
private final class SGFanpageAnchorBox: @unchecked Sendable {
    private let lock = NSLock()
    private weak var storedWindow: UIWindow?

    var window: UIWindow? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedWindow
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            storedWindow = newValue
        }
    }
}

extension SGFanpageAuthPresenter {
    /// Chỉ gọi trên MainActor (class đã @MainActor).
    static func currentKeyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            if let window = scene.windows.first(where: \.isKeyWindow) {
                return window
            }
        }
        return scenes.first?.windows.first
    }
}

extension SGFanpageAuthPresenter: ASWebAuthenticationPresentationContextProviding {
    // nonisolated để conformance không cắt qua MainActor isolation của
    // class (warning thành lỗi với -warnings-as-errors). Không dùng
    // MainActor.assumeIsolated: API đó chỉ có từ iOS 17, target iOS 15.
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        anchorBox.window ?? ASPresentationAnchor()
    }
}
#endif
