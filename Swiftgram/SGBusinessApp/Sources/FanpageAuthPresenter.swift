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
extension SGFanpageAuthPresenter: ASWebAuthenticationPresentationContextProviding {
    // nonisolated để conformance không cắt qua MainActor isolation của
    // class (warning thành lỗi với -warnings-as-errors); hệ thống gọi
    // presentationAnchor trên main thread khi trình bày phiên đăng nhập.
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            for scene in scenes {
                if let window = scene.windows.first(where: \.isKeyWindow) {
                    return window
                }
            }
            if let window = scenes.first?.windows.first {
                return window
            }
            return ASPresentationAnchor()
        }
    }
}
#endif
