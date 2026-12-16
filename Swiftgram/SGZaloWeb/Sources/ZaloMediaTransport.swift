import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SGBusinessCore

/// Transport gửi media/file Zalo Web theo bằng chứng zca-js 2.4.0
/// local: uploadAttachment.js (upload theo chunk multipart) +
/// sendMessage.js handleAttachment (gửi photo_original/send,
/// asyncfile/msg, gif + upthumb) + listen.js control file_done
/// (file/video chờ sự kiện WS mới có fileUrl).
///
/// Giới hạn thật:
/// - Giới hạn số file/dung lượng/chunk/đuôi cấm lấy từ
///   settings.features.sharefile của getServerInfo; chưa có
///   settings thì fail-closed notConnected, không tự đặt số.
/// - Ảnh/GIF cần width/height từ tầng UI (zca-js bắt buộc
///   imageMetadataGetter); thiếu thì rejected trước khi chạm mạng.
/// - Upload chunk chạy tuần tự (zca-js chạy song song); chunkId
///   tăng dần như bản gốc. Response chunk cuối được lấy làm kết
///   quả upload — chưa kiểm chứng request thật trên iPhone.
/// - File/video: upload xong phải chờ control file_done qua
///   listener; hết hạn chờ = ambiguous (file có thể đã lên
///   server), không tự gửi lại.

/// settings.features.sharefile (context.d.ts ShareFileSettings,
/// chỉ các trường uploadAttachment.js/sendMessage.js dùng).
public struct SGZaloShareFileSettings: Codable, Sendable, Equatable {
    public var maxFile: Int
    public var maxSizeShareFileV3MB: Int
    public var chunkSizeFile: Int
    public var restrictedExtFile: [String]

    public init(maxFile: Int, maxSizeShareFileV3MB: Int, chunkSizeFile: Int,
                restrictedExtFile: [String]) {
        self.maxFile = maxFile
        self.maxSizeShareFileV3MB = maxSizeShareFileV3MB
        self.chunkSizeFile = chunkSizeFile
        self.restrictedExtFile = restrictedExtFile
    }

    static func parse(_ settings: [String: Any]) -> SGZaloShareFileSettings? {
        let features = settings["features"] as? [String: Any] ?? [:]
        guard let sharefile = features["sharefile"] as? [String: Any],
              let maxFile = SGZaloWebTransport.intValue(sharefile["max_file"]),
              let maxSizeMB = SGZaloWebTransport.intValue(sharefile["max_size_share_file_v3"]),
              let chunkSize = SGZaloWebTransport.intValue(sharefile["chunk_size_file"]),
              maxFile > 0, maxSizeMB > 0, chunkSize > 0 else { return nil }
        let restricted = (sharefile["restricted_ext_file"] as? [Any] ?? [])
            .compactMap { SGZaloWebTransport.stringValue($0)?.lowercased() }
        return SGZaloShareFileSettings(
            maxFile: maxFile, maxSizeShareFileV3MB: maxSizeMB,
            chunkSizeFile: chunkSize, restrictedExtFile: restricted)
    }
}

/// Một file đính kèm từ tầng UI. data giữ trong RAM như bản
/// Buffer của zca-js; file rất lớn cần tầng trên cân nhắc bộ nhớ.
public struct SGZaloMediaAttachment: Sendable {
    public var fileName: String
    public var data: Data
    /// Bắt buộc cho ảnh (jpg/jpeg/png/webp) và GIF.
    public var imageWidth: Int?
    public var imageHeight: Int?

    public init(fileName: String, data: Data,
                imageWidth: Int? = nil, imageHeight: Int? = nil) {
        self.fileName = fileName; self.data = data
        self.imageWidth = imageWidth; self.imageHeight = imageHeight
    }

    var fileExtension: String {
        (fileName as NSString).pathExtension.lowercased()
    }
}

/// Đăng ký chờ control file_done theo fileId (ctx.uploadCallbacks
/// trong zca-js). Khác bản gốc: kết quả đến sớm được giữ lại có
/// giới hạn, để sự kiện WS về trước response upload không bị mất.
public final class SGZaloUploadCompletionRegistry: @unchecked Sendable {
    private var waiters: [String: CheckedContinuation<String, Error>] = [:]
    private var completed: [String: String] = [:]
    private var completedOrder: [String] = []
    private let lock = NSLock()
    private let timeoutSeconds: TimeInterval

    public init(timeoutSeconds: TimeInterval = 120) {
        self.timeoutSeconds = timeoutSeconds
    }

    /// Gọi từ đường listener khi nhận control payload (cmd 601):
    /// controls[].content.act_type == "file_done" với
    /// content.fileId + content.data.url (listen.js).
    public func handleControlPayload(_ payload: Data) {
        guard let object = SGZaloWebTransport.jsonObject(payload),
              let controls = object["controls"] as? [[String: Any]] else { return }
        for control in controls {
            guard let content = control["content"] as? [String: Any],
                  (content["act_type"] as? String) == "file_done",
                  let fileID = SGZaloWebTransport.stringValue(content["fileId"]),
                  let data = content["data"] as? [String: Any],
                  let fileURL = SGZaloWebTransport.stringValue(data["url"]),
                  !fileID.isEmpty, !fileURL.isEmpty else { continue }
            complete(fileID: fileID, fileURL: fileURL)
        }
    }

    func complete(fileID: String, fileURL: String) {
        lock.lock()
        let waiter = waiters.removeValue(forKey: fileID)
        if waiter == nil {
            if completed[fileID] == nil { completedOrder.append(fileID) }
            completed[fileID] = fileURL
            while completedOrder.count > 64 {
                completed.removeValue(forKey: completedOrder.removeFirst())
            }
        }
        lock.unlock()
        waiter?.resume(returning: fileURL)
    }

    // NSLock không dùng trực tiếp trong ngữ cảnh async (Swift 6):
    // mọi thao tác khoá đi qua helper đồng bộ dưới đây.
    private func takeCompleted(fileID: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        let cached = completed.removeValue(forKey: fileID)
        if cached != nil { completedOrder.removeAll { $0 == fileID } }
        return cached
    }

    /// Đăng ký chờ: trả URL nếu đã xong trước, false nếu đã có người
    /// chờ cùng fileID (ghi đè continuation cũ sẽ làm nó treo vĩnh viễn).
    private func registerWaiter(
        fileID: String, continuation: CheckedContinuation<String, Error>
    ) -> String?? {
        lock.lock(); defer { lock.unlock() }
        if let cached = completed.removeValue(forKey: fileID) {
            completedOrder.removeAll { $0 == fileID }
            return cached
        }
        guard waiters[fileID] == nil else { return nil }
        waiters[fileID] = continuation
        return .some(nil)
    }

    private func takeWaiter(fileID: String) -> CheckedContinuation<String, Error>? {
        lock.lock(); defer { lock.unlock() }
        return waiters.removeValue(forKey: fileID)
    }

    public func waitForFileURL(fileID: String) async throws -> String {
        if let cached = takeCompleted(fileID: fileID) { return cached }
        let timeout = timeoutSeconds
        return try await withCheckedThrowingContinuation { continuation in
            switch registerWaiter(fileID: fileID, continuation: continuation) {
            case .some(.some(let cached)):
                continuation.resume(returning: cached)
            case .none:
                continuation.resume(throwing: SGZaloTransportError.ambiguous(
                    "upload-file-done-duplicate-waiter"))
            case .some(.none):
                Task { [weak self] in
                    try? await Task.sleep(
                        nanoseconds: UInt64(max(0, timeout) * 1_000_000_000))
                    guard let self else { return }
                    self.takeWaiter(fileID: fileID)?.resume(
                        throwing: SGZaloTransportError.ambiguous(
                            "upload-file-done-timeout"))
                }
            }
        }
    }
}

public struct SGZaloMediaTransport: Sendable {
    public typealias Performer = @Sendable (URLRequest) async throws -> SGZaloHTTPResponse
    public typealias TextSender = @Sendable (
        _ conversationID: String, _ isGroup: Bool, _ text: String
    ) async throws -> String

    private let api: SGZaloEncryptedAPI
    private let shareFileSettingsProvider: @Sendable () -> SGZaloShareFileSettings?
    private let uploadRegistry: SGZaloUploadCompletionRegistry
    private let textSender: TextSender?
    private let nowProvider: @Sendable () -> Date

    public init(
        sessionProvider: @escaping @Sendable () -> SGZaloWebSession,
        secretKeyProvider: @escaping @Sendable () -> String?,
        perform: @escaping Performer,
        shareFileSettingsProvider: @escaping @Sendable () -> SGZaloShareFileSettings?,
        uploadRegistry: SGZaloUploadCompletionRegistry,
        textSender: TextSender? = nil,
        crypto: any SGZaloCrypto = SGZaloWebCrypto(),
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.api = SGZaloEncryptedAPI(
            sessionProvider: sessionProvider, secretKeyProvider: secretKeyProvider,
            perform: perform, crypto: crypto)
        self.shareFileSettingsProvider = shareFileSettingsProvider
        self.uploadRegistry = uploadRegistry
        self.textSender = textSender
        self.nowProvider = nowProvider
    }

    private enum Kind { case image, gif, video, file }

    private struct Uploaded {
        var kind: Kind
        var attachment: SGZaloMediaAttachment
        var photoID: Any?
        var fileID: Any?
        var clientFileID: Any?
        var normalURL: String?
        var hdURL: String?
        var thumbURL: String?
        var fileURL: String?
    }

    /// Gửi media/file tới một hội thoại, trả mã tin từng đính kèm.
    /// Caption: chỉ một ảnh duy nhất mới gắn desc vào ảnh; còn lại
    /// gửi text riêng trước như sendMessage.js (cần textSender,
    /// thiếu thì rejected trước khi upload bất cứ thứ gì).
    /// Lỗi giữa chừng sau khi đã gửi một phần = ambiguous, tầng
    /// trên không tự gửi lại cả lô.
    public func sendMedia(
        conversationID: String, isGroup: Bool, caption: String = "",
        attachments: [SGZaloMediaAttachment]
    ) async throws -> [String] {
        let cleanID = conversationID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty, !attachments.isEmpty else {
            throw SGZaloTransportError.rejected("empty-media-send")
        }
        guard let settings = shareFileSettingsProvider() else {
            throw SGZaloTransportError.notConnected
        }
        try api.requireReady(serviceKey: "file")
        guard attachments.count <= settings.maxFile else {
            throw SGZaloTransportError.rejected("exceed-max-file-\(settings.maxFile)")
        }
        let kinds = try attachments.map { try Self.validate($0, settings: settings) }
        let captionText = caption
        let singleImage = attachments.count == 1 && kinds[0] == .image
        // Caption đã gửi thành tin riêng thì mọi lỗi sau đó đều không
        // còn "chắc chắn chưa gửi gì": job retry sẽ gửi trùng caption.
        // Vì vậy lỗi sau bước này phải là ambiguous, kể cả notConnected
        // (cổng proxy rớt giữa caption và upload).
        var captionSentSeparately = false
        if !captionText.isEmpty, !singleImage {
            guard let textSender else {
                throw SGZaloTransportError.rejected("caption-needs-text-sender")
            }
            _ = try await textSender(cleanID, isGroup, captionText)
            captionSentSeparately = true
        }
        var messageIDs: [String] = []
        var clientID = Int64(nowProvider().timeIntervalSince1970 * 1000)
        let groupLayoutID = String(clientID)
        let imageCount = kinds.filter { $0 == .image }.count
        var indexInGroup = 0
        for (attachment, kind) in zip(attachments, kinds) {
            do {
                let messageID: String
                switch kind {
                case .gif:
                    // Caption đã gửi text riêng ở trên (GIF không
                    // gắn desc như ảnh đơn): msg trong gif để rỗng
                    // như sendMessage.js sau khi tách text.
                    messageID = try await sendGIF(
                        attachment, conversationID: cleanID, isGroup: isGroup,
                        caption: "")
                case .image, .video, .file:
                    let uploaded = try await upload(
                        attachment, kind: kind, conversationID: cleanID,
                        isGroup: isGroup, settings: settings, clientID: clientID)
                    clientID += 1
                    let isMultiImage = kind == .image && imageCount > 1
                    messageID = try await sendUploaded(
                        uploaded, conversationID: cleanID, isGroup: isGroup,
                        caption: singleImage ? captionText : "",
                        clientID: clientID,
                        groupLayoutID: isMultiImage ? groupLayoutID : nil,
                        indexInGroup: isMultiImage ? indexInGroup : nil,
                        totalInGroup: isMultiImage ? imageCount : nil)
                    clientID += 1
                    if isMultiImage { indexInGroup += 1 }
                }
                messageIDs.append(messageID)
            } catch let error as SGZaloServerError {
                // Đã gửi được một phần (kể cả caption riêng) thì không
                // còn là rejected sạch.
                if messageIDs.isEmpty, !captionSentSeparately {
                    throw sgZaloMapServerError(error)
                }
                throw SGZaloTransportError.ambiguous(
                    "media-partial-\(messageIDs.count)-of-\(attachments.count)")
            } catch let error as SGZaloTransportError {
                if messageIDs.isEmpty, !captionSentSeparately { throw error }
                throw SGZaloTransportError.ambiguous(
                    "media-partial-\(messageIDs.count)-of-\(attachments.count)")
            }
        }
        return messageIDs
    }

    // MARK: - Kiểm tra đầu vào (uploadAttachment.js)

    private static func validate(
        _ attachment: SGZaloMediaAttachment, settings: SGZaloShareFileSettings
    ) throws -> Kind {
        let name = attachment.fileName
        guard !name.isEmpty, !name.contains("\""), !name.contains("\r"),
              !name.contains("\n"), !attachment.data.isEmpty else {
            throw SGZaloTransportError.rejected("bad-attachment")
        }
        let ext = attachment.fileExtension
        guard !ext.isEmpty, !settings.restrictedExtFile.contains(ext) else {
            throw SGZaloTransportError.rejected("restricted-extension-\(ext)")
        }
        guard attachment.data.count <= settings.maxSizeShareFileV3MB * 1024 * 1024 else {
            throw SGZaloTransportError.rejected(
                "exceed-max-size-\(settings.maxSizeShareFileV3MB)mb")
        }
        switch ext {
        case "jpg", "jpeg", "png", "webp":
            guard let width = attachment.imageWidth, width > 0,
                  let height = attachment.imageHeight, height > 0 else {
                throw SGZaloTransportError.rejected("image-metadata-missing")
            }
            return .image
        case "gif":
            guard let width = attachment.imageWidth, width > 0,
                  let height = attachment.imageHeight, height > 0 else {
                throw SGZaloTransportError.rejected("image-metadata-missing")
            }
            return .gif
        case "mp4":
            return .video
        default:
            return .file
        }
    }

    // MARK: - Upload theo chunk (uploadAttachment.js)

    private func upload(
        _ attachment: SGZaloMediaAttachment, kind: Kind,
        conversationID: String, isGroup: Bool,
        settings: SGZaloShareFileSettings, clientID: Int64
    ) async throws -> Uploaded {
        let totalSize = attachment.data.count
        let totalChunk = max(1, Int(ceil(Double(totalSize) / Double(settings.chunkSizeFile))))
        // urlType: image photo_original/upload, video/others asyncfile/upload.
        let path = "/api/\(isGroup ? "group" : "message")/"
            + (kind == .image ? "photo_original/upload" : "asyncfile/upload")
        var lastData: [String: Any] = [:]
        for chunkIndex in 0..<totalChunk {
            var params: [String: Any] = [
                "totalChunk": totalChunk,
                "fileName": attachment.fileName,
                "clientId": clientID,
                "totalSize": totalSize,
                "imei": api.session.imei,
                "isE2EE": 0,
                "jxl": 0,
                "chunkId": chunkIndex + 1,
            ]
            if isGroup { params["grid"] = conversationID } else { params["toid"] = conversationID }
            let encrypted = try encryptParams(params)
            let url = try api.serviceURL(
                key: "file", path: path,
                extra: ["type": isGroup ? "11" : "2", "params": encrypted])
            let start = chunkIndex * settings.chunkSizeFile
            let end = min(start + settings.chunkSizeFile, totalSize)
            let (body, contentType) = Self.multipart(
                field: "chunkContent", fileName: attachment.fileName,
                data: attachment.data.subdata(in: start..<end))
            let data = try await api.rawPOST(url: url, body: body, contentType: contentType)
            guard let dict = data as? [String: Any] else {
                throw SGZaloTransportError.ambiguous("upload-no-data")
            }
            lastData = dict
        }
        // zca-js bỏ qua response fileId/photoId == "-1" (promise
        // treo); bản Swift báo ambiguous rõ ràng.
        if SGZaloWebTransport.stringValue(lastData["fileId"]) == "-1"
            || SGZaloWebTransport.stringValue(lastData["photoId"]) == "-1" {
            throw SGZaloTransportError.ambiguous("upload-rejected-minus-one")
        }
        var uploaded = Uploaded(kind: kind, attachment: attachment)
        uploaded.clientFileID = lastData["clientFileId"]
        if kind == .image {
            guard lastData["photoId"] != nil,
                  let normalURL = SGZaloWebTransport.stringValue(lastData["normalUrl"]),
                  !normalURL.isEmpty else {
                throw SGZaloTransportError.ambiguous("upload-image-no-photo")
            }
            uploaded.photoID = lastData["photoId"]
            uploaded.normalURL = normalURL
            uploaded.hdURL = SGZaloWebTransport.stringValue(lastData["hdUrl"])
            uploaded.thumbURL = SGZaloWebTransport.stringValue(lastData["thumbUrl"])
            return uploaded
        }
        guard let fileID = SGZaloWebTransport.stringValue(lastData["fileId"]),
              !fileID.isEmpty else {
            throw SGZaloTransportError.ambiguous("upload-no-file-id")
        }
        uploaded.fileID = lastData["fileId"]
        // File/video chỉ gửi được sau control file_done (fileUrl).
        uploaded.fileURL = try await uploadRegistry.waitForFileURL(fileID: fileID)
        return uploaded
    }

    // MARK: - Gửi sau upload (sendMessage.js handleAttachment)

    private func sendUploaded(
        _ uploaded: Uploaded, conversationID: String, isGroup: Bool,
        caption: String, clientID: Int64, groupLayoutID: String?,
        indexInGroup: Int?, totalInGroup: Int?
    ) async throws -> String {
        let attachment = uploaded.attachment
        var params: [String: Any]
        let path: String
        switch uploaded.kind {
        case .image:
            path = "/api/\(isGroup ? "group" : "message")/photo_original/send"
            params = [
                "photoId": uploaded.photoID ?? "",
                "clientId": String(clientID),
                "desc": caption,
                "width": attachment.imageWidth ?? 0,
                "height": attachment.imageHeight ?? 0,
                "rawUrl": uploaded.normalURL ?? "",
                "hdUrl": uploaded.hdURL ?? "",
                "thumbUrl": uploaded.thumbURL ?? "",
                "hdSize": String(attachment.data.count),
                "zsource": -1,
                "ttl": 0,
                "jcp": "{\"convertible\":\"jxl\"}",
            ]
            if isGroup {
                params["grid"] = conversationID
                params["oriUrl"] = uploaded.normalURL ?? ""
            } else {
                params["toid"] = conversationID
                params["normalUrl"] = uploaded.normalURL ?? ""
            }
            if let groupLayoutID, let indexInGroup, let totalInGroup {
                params["groupLayoutId"] = groupLayoutID
                params["isGroupLayout"] = 1
                params["idInGroup"] = indexInGroup
                params["totalItemInGroup"] = totalInGroup
                params["extMsgProp"] =
                    "{\"groupMediaMsg\":{\"groupLayoutId\":\"\(groupLayoutID)\"}}"
            }
        case .video, .file:
            path = "/api/\(isGroup ? "group" : "message")/asyncfile/msg"
            params = [
                "fileId": uploaded.fileID ?? "",
                "checksum": SGZaloMD5.hash(attachment.data)
                    .map { String(format: "%02x", $0) }.joined(),
                "checksumSha": "",
                // Đúng chính tả "extention" trong sendMessage.js.
                "extention": attachment.fileExtension,
                "totalSize": attachment.data.count,
                "fileName": attachment.fileName,
                "clientId": uploaded.clientFileID ?? String(clientID),
                "fType": 1,
                "fileCount": 0,
                "fdata": "{}",
                "fileUrl": uploaded.fileURL ?? "",
                "zsource": -1,
                "ttl": 0,
            ]
            if isGroup { params["grid"] = conversationID } else { params["toid"] = conversationID }
        case .gif:
            throw SGZaloTransportError.rejected("gif-wrong-path")
        }
        let data = try await api.encryptedPOST(
            key: "file", path: path, params: params, extraQuery: ["nretry": "0"])
        return try Self.messageID(from: data)
    }

    /// GIF: upthumb (luôn qua đường message như sendMessage.js)
    /// rồi POST {file}/api/{message|group}/gif?nretry=0&type=1
    /// multipart chunkContent + params mã hoá trên query.
    private func sendGIF(
        _ attachment: SGZaloMediaAttachment, conversationID: String,
        isGroup: Bool, caption: String
    ) async throws -> String {
        let thumbParams: [String: Any] = [
            "clientId": Int64(nowProvider().timeIntervalSince1970 * 1000),
            "imei": api.session.imei,
        ]
        let thumbURL = try api.serviceURL(
            key: "file", path: "/api/message/upthumb",
            extra: ["params": try encryptParams(thumbParams)])
        let (thumbBody, thumbType) = Self.multipart(
            field: "fileContent", fileName: "blob", data: attachment.data,
            partContentType: "image/png")
        let thumbData = try await api.rawPOST(
            url: thumbURL, body: thumbBody, contentType: thumbType)
        guard let thumbDict = thumbData as? [String: Any],
              let thumb = SGZaloWebTransport.stringValue(thumbDict["url"]),
              !thumb.isEmpty else {
            throw SGZaloTransportError.ambiguous("gif-upthumb-no-url")
        }
        var params: [String: Any] = [
            "clientId": String(Int64(nowProvider().timeIntervalSince1970 * 1000)),
            "fileName": attachment.fileName,
            "totalSize": attachment.data.count,
            "width": attachment.imageWidth ?? 0,
            "height": attachment.imageHeight ?? 0,
            "msg": caption,
            "type": 1,
            "ttl": 0,
            "thumb": thumb,
            "checksum": SGZaloMD5.hash(attachment.data)
                .map { String(format: "%02x", $0) }.joined(),
            "totalChunk": 1,
            "chunkId": 1,
        ]
        if isGroup {
            params["grid"] = conversationID
            params["visibility"] = 0
        } else {
            params["toid"] = conversationID
        }
        let url = try api.serviceURL(
            key: "file", path: "/api/\(isGroup ? "group" : "message")/gif",
            extra: ["nretry": "0", "type": "1", "params": try encryptParams(params)])
        let (body, contentType) = Self.multipart(
            field: "chunkContent", fileName: attachment.fileName, data: attachment.data)
        let data = try await api.rawPOST(url: url, body: body, contentType: contentType)
        return try Self.messageID(from: data)
    }

    // MARK: - Nền

    private func encryptParams(_ params: [String: Any]) throws -> String {
        // Đi qua cùng đường mã hoá với encryptedPOST nhưng cần
        // chuỗi mã hoá để gắn query multipart.
        guard let key = api.secretKeyProvider(), !key.isEmpty else {
            throw SGZaloTransportError.notConnected
        }
        let json = try JSONSerialization.data(withJSONObject: params)
        do {
            return try api.crypto.encryptParams(json, secretKeyBase64: key)
        } catch {
            throw SGZaloTransportError.ambiguous("encrypt-params-failed")
        }
    }

    private static func messageID(from data: Any?) throws -> String {
        guard let dict = data as? [String: Any],
              let msgID = SGZaloWebTransport.stringValue(dict["msgId"])
                ?? SGZaloWebTransport.stringValue(dict["id"])
                ?? SGZaloWebTransport.stringValue(dict["messageId"]),
              !msgID.isEmpty else {
            // Không có msgId thì không chứng minh được đã gửi.
            throw SGZaloTransportError.ambiguous("media-send-no-msg-id")
        }
        return msgID
    }

    static func multipart(
        field: String, fileName: String, data: Data,
        partContentType: String = "application/octet-stream"
    ) -> (body: Data, contentType: String) {
        let boundary = "----SGZaloBoundary"
            + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        var body = Data()
        body.append(Data(
            "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field)\"; filename=\"\(fileName)\"\r\nContent-Type: \(partContentType)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return (body, "multipart/form-data; boundary=\(boundary)")
    }
}

public extension SGZaloWebTransport {
    /// Transport media của chính nick này: dùng chung phiên,
    /// secretKey, cookie jar, cổng proxy fail-closed, settings
    /// sharefile và registry file_done của listener.
    func mediaTransport() -> SGZaloMediaTransport {
        SGZaloMediaTransport(
            sessionProvider: { [weak self] in
                self?.session ?? SGZaloWebSession(
                    account: SGAccountKey(platform: .zalo, localAccountID: ""),
                    imei: "", userAgent: "", cookieRef: "")
            },
            secretKeyProvider: { [weak self] in self?.groupSecretKey },
            perform: { [weak self] request in
                guard let self else { throw SGZaloTransportError.notConnected }
                return try await self.groupPerform(request)
            },
            shareFileSettingsProvider: { [weak self] in self?.shareFileSettings },
            uploadRegistry: uploadRegistry,
            textSender: { [weak self] conversationID, isGroup, text in
                guard let self else { throw SGZaloTransportError.notConnected }
                return try await self.sendText(
                    conversationID: conversationID, isGroup: isGroup, text: text)
            },
            crypto: groupCrypto)
    }
}
