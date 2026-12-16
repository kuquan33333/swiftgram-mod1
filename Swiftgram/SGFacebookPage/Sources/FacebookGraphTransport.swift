import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Dựng request + parse response Graph API thuần, test Linux không cần mạng.
public enum SGFacebookGraphRequestBuilder {
    public static func makeSendMessageRequest(
        graphVersion: String,
        pageID: String,
        recipientPSID: String,
        text: String,
        pageAccessToken: String,
        timeout: TimeInterval = 30
    ) throws -> URLRequest {
        try makeRequest(
            graphVersion: graphVersion,
            pageID: pageID,
            recipient: ["id": recipientPSID],
            text: text,
            pageAccessToken: pageAccessToken,
            timeout: timeout
        )
    }

    public static func makePrivateReplyRequest(
        graphVersion: String,
        pageID: String,
        commentID: String,
        text: String,
        pageAccessToken: String,
        timeout: TimeInterval = 30
    ) throws -> URLRequest {
        try makeRequest(
            graphVersion: graphVersion,
            pageID: pageID,
            recipient: ["comment_id": commentID],
            text: text,
            pageAccessToken: pageAccessToken,
            timeout: timeout
        )
    }

    private static func makeRequest(
        graphVersion: String,
        pageID: String,
        recipient: [String: String],
        text: String,
        pageAccessToken: String,
        timeout: TimeInterval
    ) throws -> URLRequest {
        guard !pageAccessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SGFBTransportError.tokenExpired
        }
        // pageID/graphVersion/recipient đi thẳng vào path: chặn ký tự
        // lạ ("/", "..", "?") để không lệch endpoint Graph.
        let versionOK = graphVersion.range(
            of: #"^v[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil
        let pageOK = !pageID.isEmpty && pageID.allSatisfy {
            $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-"
        }
        let recipientOK = recipient.values.allSatisfy {
            !$0.isEmpty && !$0.contains(where: { $0.isWhitespace })
        }
        guard versionOK, pageOK, recipientOK,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SGFBTransportError.rejected("invalid-graph-request")
        }
        guard let url = URL(string: "https://graph.facebook.com/\(graphVersion)/\(pageID)/messages") else {
            throw SGFBTransportError.rejected("invalid-graph-url")
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Token trong header, không để lộ trong URL/log.
        request.setValue("Bearer \(pageAccessToken)", forHTTPHeaderField: "Authorization")
        let body: [String: Any] = [
            "recipient": recipient,
            "messaging_type": "RESPONSE",
            "message": ["text": text],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// Trả message_id khi thành công. Lỗi Meta mã 190 = token hết hạn.
    /// 2xx thiếu message_id là ambiguous: Meta có thể đã nhận tin, tuyệt
    /// đối không coi là rejected để tránh gửi trùng (nhất là private reply).
    /// 429/mã rate-limit (613/4/17/32) là transient: chắc chắn chưa gửi,
    /// hàng đợi retry có backoff.
    public static func parseResponse(data: Data, statusCode: Int) throws -> String {
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        // Graph có thể trả 2xx kèm object error: phải đọc error trước,
        // nếu không token hết hạn (190) bị coi là ambiguous và các lần
        // gửi sau vẫn đốt vào token chết thay vì dừng chờ kết nối lại.
        if (200..<300).contains(statusCode), json?["error"] == nil {
            if let messageID = json?["message_id"] as? String, !messageID.isEmpty {
                return messageID
            }
            throw SGFBTransportError.ambiguous("missing-message-id")
        }
        if let error = json?["error"] as? [String: Any] {
            let code = (error["code"] as? NSNumber)?.intValue
                ?? Int(error["code"] as? String ?? "") ?? 0
            let message = String((error["message"] as? String ?? "graph-error").prefix(300))
            if code == 190 || statusCode == 401 {
                throw SGFBTransportError.tokenExpired
            }
            if statusCode == 429 || [613, 4, 17, 32].contains(code) {
                throw SGFBTransportError.transient(message)
            }
            // Lỗi tạm thời phía Meta: kết quả không chắc chắn, không tự gửi lại.
            if code == 1 || code == 2 || statusCode >= 500 {
                throw SGFBTransportError.ambiguous(message)
            }
            throw SGFBTransportError.rejected(message)
        }
        if statusCode == 401 {
            throw SGFBTransportError.tokenExpired
        }
        if statusCode == 429 {
            throw SGFBTransportError.transient("http-429")
        }
        if statusCode >= 500 {
            throw SGFBTransportError.ambiguous("http-\(statusCode)")
        }
        throw SGFBTransportError.rejected("http-\(statusCode)")
    }
}

/// Transport Graph API thật qua URLSession. Token Page lấy lúc chạy qua closure
/// (Keychain ở tầng app), module không lưu token.
public struct SGFacebookGraphTransport: SGFacebookPageTransport {
    public typealias TokenProvider = @Sendable (String) async -> String?

    public var graphVersion: String
    public var timeout: TimeInterval
    private let session: URLSession
    private let tokenProvider: TokenProvider

    public init(
        graphVersion: String = "v21.0",
        timeout: TimeInterval = 30,
        session: URLSession = .shared,
        tokenProvider: @escaping TokenProvider
    ) {
        self.graphVersion = graphVersion
        self.timeout = timeout
        self.session = session
        self.tokenProvider = tokenProvider
    }

    public init(pageAccessToken: String, graphVersion: String = "v21.0", timeout: TimeInterval = 30, session: URLSession = .shared) {
        self.init(graphVersion: graphVersion, timeout: timeout, session: session) { _ in pageAccessToken }
    }

    public func sendMessage(pageID: String, recipientPSID: String, text: String) async throws -> String {
        let token = try await requireToken(pageID: pageID)
        let request = try SGFacebookGraphRequestBuilder.makeSendMessageRequest(
            graphVersion: graphVersion, pageID: pageID, recipientPSID: recipientPSID,
            text: text, pageAccessToken: token, timeout: timeout
        )
        return try await perform(request)
    }

    public func sendPrivateReply(pageID: String, commentID: String, text: String) async throws -> String {
        let token = try await requireToken(pageID: pageID)
        let request = try SGFacebookGraphRequestBuilder.makePrivateReplyRequest(
            graphVersion: graphVersion, pageID: pageID, commentID: commentID,
            text: text, pageAccessToken: token, timeout: timeout
        )
        return try await perform(request)
    }

    private func requireToken(pageID: String) async throws -> String {
        guard let token = await tokenProvider(pageID), !token.isEmpty else {
            throw SGFBTransportError.tokenExpired
        }
        return token
    }

    private func perform(_ request: URLRequest) async throws -> String {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            // Mất mạng giữa chừng: tin có thể đã tới Meta, không tự gửi lại.
            throw SGFBTransportError.ambiguous(String(describing: error))
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return try SGFacebookGraphRequestBuilder.parseResponse(data: data, statusCode: status)
    }
}
