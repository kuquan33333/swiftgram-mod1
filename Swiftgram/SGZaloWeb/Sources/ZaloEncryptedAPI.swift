import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SGBusinessCore

/// Lỗi error_code phía Zalo, giữ mã số để tầng trên xử lý riêng
/// (vd findUser 216 = không tìm thấy, getSentFriendRequest 112 =
/// chưa có lời mời nào) trước khi đổi thành SGZaloTransportError.
struct SGZaloServerError: Error, Equatable {
    var code: Int
    var message: String
}

/// Nền request/response mã hoá dùng chung cho transport xã hội
/// (danh bạ/kết bạn/typing/seen) và media. Cùng hợp đồng với
/// ZaloGroupTransport: params AES bằng secretKey, response giải mã
/// theo utils.js handleZaloResponse (error_code ngoài -> giải mã
/// data -> error_code trong -> data trong), URL gắn zpw_ver/zpw_type
/// như makeURL, base service map chỉ nhận https qua apiURL sẵn có.
/// Mọi request đi qua performer của SGZaloWebTransport (cổng proxy
/// fail-closed + cookie jar của nick); file này không tự mở mạng.
struct SGZaloEncryptedAPI {
    typealias Performer = @Sendable (URLRequest) async throws -> SGZaloHTTPResponse

    let sessionProvider: @Sendable () -> SGZaloWebSession
    let secretKeyProvider: @Sendable () -> String?
    let perform: Performer
    let crypto: any SGZaloCrypto

    var session: SGZaloWebSession { sessionProvider() }

    /// Kiểm tra đủ điều kiện chạy trước khi chạm mạng (để media
    /// không upload dở rồi mới biết thiếu phiên/service map).
    func requireReady(serviceKey: String) throws {
        guard let key = secretKeyProvider(), !key.isEmpty else {
            throw SGZaloTransportError.notConnected
        }
        guard session.serviceMap[serviceKey]?.first?.isEmpty == false else {
            throw SGZaloTransportError.notConnected
        }
    }

    func serviceURL(key: String, path: String, extra: [String: String] = [:]) throws -> URL {
        let currentSession = session
        guard let base = currentSession.serviceMap[key]?.first, !base.isEmpty else {
            throw SGZaloTransportError.notConnected
        }
        guard let url = SGZaloWebEndpoint.apiURL(
            base + path, apiType: currentSession.apiType, apiVersion: currentSession.apiVersion,
            extra: extra) else {
            throw SGZaloTransportError.rejected("bad-url")
        }
        return url
    }

    private func encryptedParams(_ params: [String: Any]) throws -> String {
        guard let key = secretKeyProvider(), !key.isEmpty else {
            throw SGZaloTransportError.notConnected
        }
        let json = try JSONSerialization.data(withJSONObject: params)
        do {
            return try crypto.encryptParams(json, secretKeyBase64: key)
        } catch {
            throw SGZaloTransportError.ambiguous("encrypt-params-failed")
        }
    }

    private func request(url: URL, method: String, body: Data? = nil,
                         contentType: String = "application/x-www-form-urlencoded",
                         timeout: TimeInterval = 30) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("https://chat.zalo.me", forHTTPHeaderField: "Origin")
        request.setValue("https://chat.zalo.me/", forHTTPHeaderField: "Referer")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        return request
    }

    /// GET với params mã hoá trên query (getAllFriends/findUser/
    /// getSentFriendRequest trong zca-js).
    func encryptedGET(key: String, path: String, params: [String: Any]) async throws -> Any? {
        let encrypted = try encryptedParams(params)
        let url = try serviceURL(key: key, path: path, extra: ["params": encrypted])
        return try await performDecoded(request(url: url, method: "GET"))
    }

    /// POST form `params=<mã hoá>` (sendFriendRequest/typing/seen...).
    func encryptedPOST(
        key: String, path: String, params: [String: Any],
        extraQuery: [String: String] = [:]
    ) async throws -> Any? {
        let url = try serviceURL(key: key, path: path, extra: extraQuery)
        let encrypted = try encryptedParams(params)
        let body = Data(SGZaloWebTransport.formEncode([("params", encrypted)]).utf8)
        return try await performDecoded(request(url: url, method: "POST", body: body))
    }

    /// POST body thô (multipart upload media) tới URL đã dựng sẵn;
    /// response vẫn giải mã như handleZaloResponse.
    func rawPOST(url: URL, body: Data, contentType: String,
                 timeout: TimeInterval = 120) async throws -> Any? {
        try await performDecoded(request(
            url: url, method: "POST", body: body, contentType: contentType, timeout: timeout))
    }

    /// Trả `data` trong cùng (có thể là dict/mảng/chuỗi/nil tuỳ API).
    /// HTTP lỗi/mạng lỗi = ambiguous, trừ notConnected của cổng
    /// proxy giữ nguyên để biết chắc chưa chạy.
    private func performDecoded(_ request: URLRequest) async throws -> Any? {
        guard let key = secretKeyProvider(), !key.isEmpty else {
            throw SGZaloTransportError.notConnected
        }
        let response: SGZaloHTTPResponse
        do {
            response = try await perform(request)
        } catch let error as SGZaloTransportError {
            throw error
        } catch {
            throw SGZaloTransportError.ambiguous("network:\(type(of: error))")
        }
        guard (200..<300).contains(response.statusCode) else {
            throw SGZaloTransportError.ambiguous("http-\(response.statusCode)")
        }
        guard let json = SGZaloWebTransport.jsonObject(response.data) else {
            throw SGZaloTransportError.ambiguous("bad-json")
        }
        if let errorCode = SGZaloWebTransport.intValue(json["error_code"]), errorCode != 0 {
            throw SGZaloServerError(
                code: errorCode,
                message: SGZaloWebTransport.stringValue(json["error_message"]) ?? "")
        }
        guard let dataString = SGZaloWebTransport.stringValue(json["data"]) else {
            throw SGZaloTransportError.ambiguous("no-data")
        }
        let decrypted: Data
        do {
            decrypted = try crypto.decryptResponse(dataString, secretKeyBase64: key)
        } catch {
            throw SGZaloTransportError.ambiguous("decrypt-failed")
        }
        guard let inner = SGZaloWebTransport.jsonObject(decrypted) else {
            throw SGZaloTransportError.ambiguous("inner-bad-json")
        }
        if let errorCode = SGZaloWebTransport.intValue(inner["error_code"]), errorCode != 0 {
            throw SGZaloServerError(
                code: errorCode,
                message: SGZaloWebTransport.stringValue(inner["error_message"]) ?? "")
        }
        return inner["data"]
    }
}

/// Đổi lỗi server thành lỗi transport công khai, trừ mã được tầng
/// trên bắt riêng trước khi gọi hàm này.
func sgZaloMapServerError(_ error: Error) -> Error {
    if let server = error as? SGZaloServerError {
        return SGZaloTransportError.rejected("zalo-\(server.code):\(server.message)")
    }
    return error
}
