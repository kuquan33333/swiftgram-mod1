import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CFNetwork)
import CFNetwork
#endif

public enum SGProxyProbeError: Error, Equatable, Sendable {
    case invalidProfile
    case unsupportedKind(SGProxyKind)
    case httpStatus(Int)
    case malformedExitIPResponse
    case network(String)
}

/// Dựng connectionProxyDictionary + parse IP thoát thuần, test được không cần mạng.
public enum SGProxyProbeBuilder {
    public static func proxyDictionary(profile: SGProxyProfile, password: String?) throws -> [String: Any] {
        guard profile.isValid else { throw SGProxyProbeError.invalidProfile }
        switch profile.kind {
        case .http:
            var dict: [String: Any] = [
                "HTTPEnable": true,
                "HTTPProxy": profile.host,
                "HTTPPort": profile.port,
                "HTTPSEnable": true,
                "HTTPSProxy": profile.host,
                "HTTPSPort": profile.port,
            ]
            if let username = profile.username { dict["HTTPProxyUsername"] = username }
            if let password { dict["HTTPProxyPassword"] = password }
            return dict
        case .socks5:
            var dict: [String: Any] = [
                "SOCKSEnable": true,
                "SOCKSProxy": profile.host,
                "SOCKSPort": profile.port,
            ]
            if let username = profile.username { dict["SOCKSUser"] = username }
            if let password { dict["SOCKSPassword"] = password }
            return dict
        case .mtproto:
            // MTProto do lõi Telegram xử lý, không probe bằng URLSession.
            throw SGProxyProbeError.unsupportedKind(.mtproto)
        }
    }

    /// Nhận JSON {"ip":"1.2.3.4"} hoặc text thuần chứa IP.
    public static func parseExitIP(data: Data) throws -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let raw = (json["ip"] as? String) ?? (json["query"] as? String) ?? (json["origin"] as? String) {
            let ip = raw.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            if isPlausibleIP(ip) { return ip }
        }
        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // ipify dạng text, hoặc httpbin origin có thể chứa nhiều IP cách nhau dấu phẩy.
        let first = text.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        guard isPlausibleIP(first) else { throw SGProxyProbeError.malformedExitIPResponse }
        return first
    }

    public static func isPlausibleIP(_ value: String) -> Bool {
        let v4 = value.split(separator: ".")
        if v4.count == 4, v4.allSatisfy({ Int($0).map { (0...255).contains($0) } ?? false }) {
            return true
        }
        return value.contains(":") && value.allSatisfy { $0.isHexDigit || $0 == ":" || $0 == "." }
    }
}

/// Probe proxy thật: URLSession riêng gắn connectionProxyDictionary,
/// gọi endpoint IP thoát cấu hình được, đo latency. Mật khẩu lấy lúc chạy
/// qua closure (Keychain ở tầng app), không lưu trong module.
/// Lưu ý: connectionProxyDictionary chỉ có tác dụng trên Darwin;
/// trên Linux file này typecheck được nhưng probe không đi qua proxy thật.
public struct SGProxyURLSessionProbe: SGProxyTransport {
    public typealias PasswordProvider = @Sendable (SGProxyProfile) async -> String?

    public var exitIPURL: URL
    public var timeout: TimeInterval
    private let passwordProvider: PasswordProvider

    public init(
        exitIPURL: URL = URL(string: "https://api.ipify.org?format=json")!,
        timeout: TimeInterval = 15,
        passwordProvider: @escaping PasswordProvider = { _ in nil }
    ) {
        self.exitIPURL = exitIPURL
        self.timeout = timeout
        self.passwordProvider = passwordProvider
    }

    public func probe(profile: SGProxyProfile) async throws -> SGProxyProbeResult {
        let password = await passwordProvider(profile)
        let dictionary = try SGProxyProbeBuilder.proxyDictionary(profile: profile, password: password)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = dictionary
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: exitIPURL, timeoutInterval: timeout)
        request.setValue("SwiftgramMuse/1.0", forHTTPHeaderField: "User-Agent")
        let start = Date()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw SGProxyProbeError.network(String(describing: error))
        }
        let latencyMs = Int(Date().timeIntervalSince(start) * 1000)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw SGProxyProbeError.httpStatus(status) }
        let exitIP = try SGProxyProbeBuilder.parseExitIP(data: data)
        return SGProxyProbeResult(exitIP: exitIP, latencyMs: latencyMs)
    }
}
