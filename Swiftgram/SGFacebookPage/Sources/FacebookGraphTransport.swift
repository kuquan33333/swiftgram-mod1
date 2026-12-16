import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SGBusinessCore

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

    /// Request gửi một đính kèm qua Send API dạng multipart:
    /// `recipient[id]`, `messaging_type=RESPONSE`,
    /// `message[attachment][type]`, `filedata` là file thật.
    /// Tên file đã qua sanitized ở picker/Core; ở đây chặn lại
    /// dấu ngoặc kép/xuống dòng để không phá multipart header.
    public static func makeSendAttachmentRequest(
        graphVersion: String,
        pageID: String,
        recipientPSID: String,
        attachment: SGMediaAttachmentDraft,
        pageAccessToken: String,
        timeout: TimeInterval = 120
    ) throws -> URLRequest {
        guard !pageAccessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SGFBTransportError.tokenExpired
        }
        let versionOK = graphVersion.range(
            of: #"^v[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil
        let pageOK = !pageID.isEmpty && pageID.allSatisfy {
            $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-"
        }
        let recipientOK = !recipientPSID.isEmpty
            && !recipientPSID.contains(where: { $0.isWhitespace })
        let name = attachment.fileName
        let nameOK = !name.isEmpty && !name.contains("\"")
            && !name.contains("\r") && !name.contains("\n")
            && !attachment.data.isEmpty
            && attachment.data.count
                <= SGMediaAttachmentDraft.facebookMaxFileBytes
        guard versionOK, pageOK, recipientOK, nameOK,
              let url = URL(string: "https://graph.facebook.com/\(graphVersion)/\(pageID)/messages")
        else {
            throw SGFBTransportError.rejected("invalid-graph-attachment-request")
        }
        let boundary = "----SGFBAttachmentBoundary"
            + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        var body = Data()
        func field(_ fieldName: String, _ value: String) {
            body.append(Data(
                "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(fieldName)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("recipient[id]", recipientPSID)
        field("messaging_type", "RESPONSE")
        field("message[attachment][type]", attachment.facebookAttachmentType)
        body.append(Data(
            "--\(boundary)\r\nContent-Disposition: form-data; name=\"filedata\"; filename=\"\(name)\"\r\nContent-Type: \(mimeType(fileExtension: attachment.fileExtension))\r\n\r\n".utf8))
        body.append(attachment.data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue(
            "multipart/form-data; boundary=\(boundary)",
            forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(pageAccessToken)", forHTTPHeaderField: "Authorization")
        request.httpBody = body
        return request
    }

    static func mimeType(fileExtension ext: String) -> String {
        switch ext {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "mp4": return "video/mp4"
        case "mov": return "video/quicktime"
        case "m4v": return "video/x-m4v"
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        case "wav": return "audio/wav"
        case "ogg": return "audio/ogg"
        case "pdf": return "application/pdf"
        default: return "application/octet-stream"
        }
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

/// Chặn redirect Graph sang host khác hoặc hạ https xuống http, tránh
/// Authorization token bị chuyển tới đích lạ.
final class SGFacebookRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard request.url?.scheme == "https",
              request.url?.host == "graph.facebook.com" else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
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
        session: URLSession? = nil,
        tokenProvider: @escaping TokenProvider
    ) {
        self.graphVersion = graphVersion
        self.timeout = timeout
        self.session = session ?? Self.makeSecureSession(timeout: timeout)
        self.tokenProvider = tokenProvider
    }

    public init(pageAccessToken: String, graphVersion: String = "v21.0", timeout: TimeInterval = 30, session: URLSession? = nil) {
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

    /// Gửi chú thích (tin chữ riêng, Messenger không gắn chữ vào
    /// tin attachment) rồi từng đính kèm một tin. Đã gửi được một
    /// phần mà phần sau lỗi thì `ambiguous`: job sang unknown,
    /// không tự gửi lại cả lô gây trùng cho khách. Lỗi phần đầu
    /// tiên giữ nguyên loại (rejected/transient/tokenExpired) để
    /// hàng đợi xử lý đúng.
    public func sendMedia(
        pageID: String, recipientPSID: String, caption: String,
        attachments: [SGMediaAttachmentDraft]
    ) async throws -> [String] {
        guard !attachments.isEmpty else {
            throw SGFBTransportError.rejected("empty-media-send")
        }
        if SGMediaAttachmentDraft.facebookBatchValidationError(
            attachments) != nil {
            throw SGFBTransportError.rejected("bad-attachment")
        }
        var messageIDs: [String] = []
        do {
            let cleanCaption = caption.trimmingCharacters(
                in: .whitespacesAndNewlines)
            if !cleanCaption.isEmpty {
                messageIDs.append(try await sendMessage(
                    pageID: pageID, recipientPSID: recipientPSID,
                    text: cleanCaption))
            }
            for attachment in attachments {
                let token = try await requireToken(pageID: pageID)
                let request = try SGFacebookGraphRequestBuilder
                    .makeSendAttachmentRequest(
                        graphVersion: graphVersion, pageID: pageID,
                        recipientPSID: recipientPSID,
                        attachment: attachment, pageAccessToken: token,
                        timeout: max(timeout, 120))
                messageIDs.append(try await perform(request))
            }
            return messageIDs
        } catch let error as SGFBTransportError {
            if messageIDs.isEmpty { throw error }
            throw SGFBTransportError.ambiguous(
                "media-partial-\(messageIDs.count)")
        } catch {
            if messageIDs.isEmpty {
                throw SGFBTransportError.ambiguous(String(describing: error))
            }
            throw SGFBTransportError.ambiguous(
                "media-partial-\(messageIDs.count)")
        }
    }

    private func requireToken(pageID: String) async throws -> String {
        guard let token = await tokenProvider(pageID), !token.isEmpty else {
            throw SGFBTransportError.tokenExpired
        }
        return token
    }

    private static func makeSecureSession(timeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = max(1, timeout)
        configuration.timeoutIntervalForResource = max(120, timeout)
        return URLSession(
            configuration: configuration,
            delegate: SGFacebookRedirectDelegate(),
            delegateQueue: nil)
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
        guard data.count <= 2 * 1024 * 1024 else {
            throw SGFBTransportError.ambiguous("graph-response-too-large")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return try SGFacebookGraphRequestBuilder.parseResponse(data: data, statusCode: status)
    }
}
