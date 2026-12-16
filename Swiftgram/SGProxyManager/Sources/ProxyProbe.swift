import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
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
            if let username = profile.username, !username.isEmpty {
                dict["HTTPProxyUsername"] = username
                // Thiếu cặp HTTPS: request https (endpoint IP thoát)
                // không gửi được auth, probe fail hoặc đi không auth.
                dict["HTTPSProxyUsername"] = username
            }
            if let password, !password.isEmpty {
                dict["HTTPProxyPassword"] = password
                dict["HTTPSProxyPassword"] = password
            }
            return dict
        case .socks5:
            var dict: [String: Any] = [
                "SOCKSEnable": true,
                "SOCKSProxy": profile.host,
                "SOCKSPort": profile.port,
            ]
            if let username = profile.username, !username.isEmpty { dict["SOCKSUser"] = username }
            if let password, !password.isEmpty { dict["SOCKSPassword"] = password }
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
        if value.contains(":") {
            return isPlausibleIPv6(value)
        }
        let v4 = value.split(separator: ".", omittingEmptySubsequences: false)
        guard v4.count == 4 else { return false }
        return v4.allSatisfy { part in
            // Chỉ chữ số, không dấu +/khoảng trắng/số 0 dẫn đầu
            // (01 bị một số resolver hiểu bát phân).
            !part.isEmpty && part.count <= 3
                && part.allSatisfy(\.isNumber)
                && (part.count == 1 || !part.hasPrefix("0"))
                && (Int(part).map { (0...255).contains($0) } ?? false)
        }
    }

    private static func isPlausibleIPv6(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 45 else { return false }
        let doubleColon = value.components(separatedBy: "::").count - 1
        guard doubleColon <= 1 else { return false }
        if value.hasPrefix(":") && !value.hasPrefix("::") { return false }
        if value.hasSuffix(":") && !value.hasSuffix("::") { return false }
        let groups = value.split(separator: ":", omittingEmptySubsequences: false)
            .filter { !$0.isEmpty }
        guard !groups.isEmpty, groups.count <= 8 else { return false }
        if doubleColon == 0, groups.count != 8,
           !(groups.count == 7 && groups.last?.contains(".") == true) {
            return false
        }
        for (index, group) in groups.enumerated() {
            if group.contains(".") {
                // IPv4 nhúng chỉ ở nhóm cuối.
                guard index == groups.count - 1, isPlausibleIP(String(group)) else {
                    return false
                }
            } else {
                guard group.count <= 4, group.allSatisfy(\.isHexDigit) else {
                    return false
                }
            }
        }
        return true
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
        // Endpoint IP thoát phải https (http thường bị proxy/MITM trả
        // IP giả để qua mặt pin), trừ localhost khi test.
        let exitHost = exitIPURL.host?.lowercased() ?? ""
        guard exitIPURL.scheme == "https"
            || (exitIPURL.scheme == "http" && (exitHost == "localhost" || exitHost == "127.0.0.1")),
              exitIPURL.user == nil, exitIPURL.password == nil else {
            throw SGProxyProbeError.invalidProfile
        }
        let password = await passwordProvider(profile)
        if profile.secretRef != nil,
           password?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            // Profile có mật khẩu trong Keychain mà lấy không được:
            // probe không auth có thể "healthy" nhờ whitelist IP và
            // che mất việc nick thật sẽ fail auth. Fail-closed.
            throw SGProxyProbeError.invalidProfile
        }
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
