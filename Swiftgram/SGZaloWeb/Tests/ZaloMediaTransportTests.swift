import XCTest
import SGBusinessCore
@testable import SGZaloWeb
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Mock upload/send media theo uploadAttachment.js + sendMessage.js
/// (zca-js 2.4.0): response mã hoá như handleZaloResponse, file/video
/// chờ control file_done qua registry.
final class ZaloMediaTransportTests: XCTestCase {
    private let secretKey = Data(repeating: 7, count: 32).base64EncodedString()

    private final class Recorder: @unchecked Sendable {
        private(set) var requests: [URLRequest] = []
        private let lock = NSLock()
        func record(_ request: URLRequest) {
            lock.lock(); requests.append(request); lock.unlock()
        }
        var urls: [String] { requests.compactMap { $0.url?.absoluteString } }
    }

    private func makeSession() -> SGZaloWebSession {
        SGZaloWebSession(
            account: SGAccountKey(platform: .zalo, localAccountID: "shop1"),
            imei: "imei-1", userAgent: "UA", apiType: 30, apiVersion: 695,
            cookieRef: "cookies", secretKeyRef: "secret",
            serviceMap: ["file": ["https://file.example"]])
    }

    private func makeSettings(chunkSize: Int = 4) -> SGZaloShareFileSettings {
        SGZaloShareFileSettings(
            maxFile: 10, maxSizeShareFileV3MB: 1, chunkSizeFile: chunkSize,
            restrictedExtFile: ["exe"])
    }

    private static func encryptedResponse(_ data: Any, secretKey: String) throws -> SGZaloHTTPResponse {
        let crypto = SGZaloWebCrypto()
        let inner = try JSONSerialization.data(
            withJSONObject: ["error_code": 0, "data": data])
        let encrypted = try crypto.encryptParams(inner, secretKeyBase64: secretKey)
        let outer = try JSONSerialization.data(
            withJSONObject: ["error_code": 0, "data": encrypted])
        return SGZaloHTTPResponse(data: outer, statusCode: 200)
    }

    private func decryptedParams(_ request: URLRequest) throws -> [String: Any] {
        let raw: String
        if let body = request.httpBody, !body.isEmpty,
           String(decoding: body, as: UTF8.self).hasPrefix("params=") {
            raw = String(decoding: body, as: UTF8.self)
        } else {
            raw = request.url?.query ?? ""
        }
        let pair = raw.split(separator: "&").first { $0.hasPrefix("params=") }
        let encoded = String(pair?.dropFirst("params=".count) ?? "")
        let encrypted = encoded.removingPercentEncoding ?? encoded
        let decrypted = try SGZaloWebCrypto().decryptResponse(
            encrypted, secretKeyBase64: secretKey)
        return try XCTUnwrap(SGZaloWebTransport.jsonObject(decrypted))
    }

    private func makeTransport(
        recorder: Recorder,
        settings: SGZaloShareFileSettings?,
        registry: SGZaloUploadCompletionRegistry = SGZaloUploadCompletionRegistry(timeoutSeconds: 2),
        textSender: SGZaloMediaTransport.TextSender? = nil,
        handler: @escaping @Sendable (URLRequest) throws -> SGZaloHTTPResponse
    ) -> SGZaloMediaTransport {
        let session = makeSession()
        let key = secretKey
        return SGZaloMediaTransport(
            sessionProvider: { session },
            secretKeyProvider: { key },
            perform: { request in
                recorder.record(request)
                return try handler(request)
            },
            shareFileSettingsProvider: { settings },
            uploadRegistry: registry,
            textSender: textSender,
            nowProvider: { Date(timeIntervalSince1970: 1_700_000_000) })
    }

    func testSendSingleImageWithCaptionDesc() async throws {
        let recorder = Recorder()
        let transport = makeTransport(recorder: recorder, settings: makeSettings()) { [secretKey] request in
            let url = request.url?.absoluteString ?? ""
            if url.contains("/api/message/photo_original/upload") {
                XCTAssertTrue(url.contains("type=2"))
                XCTAssertTrue(
                    request.value(forHTTPHeaderField: "Content-Type")?
                        .hasPrefix("multipart/form-data; boundary=") ?? false)
                let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                XCTAssertTrue(body.contains("name=\"chunkContent\"; filename=\"anh.jpg\""))
                return try Self.encryptedResponse([
                    "photoId": "p1", "normalUrl": "https://cdn/n.jpg",
                    "hdUrl": "https://cdn/hd.jpg", "thumbUrl": "https://cdn/t.jpg",
                    "finished": 1, "chunkId": 2, "clientFileId": "cf1",
                ], secretKey: secretKey)
            }
            if url.contains("/api/message/photo_original/send") {
                XCTAssertTrue(url.contains("nretry=0"))
                return try Self.encryptedResponse(["msgId": "m-img"], secretKey: secretKey)
            }
            throw SGZaloTransportError.rejected("unexpected-url")
        }
        // 6 byte, chunk 4 -> 2 chunk upload + 1 send.
        let ids = try await transport.sendMedia(
            conversationID: "u1", isGroup: false, caption: "Ảnh sản phẩm",
            attachments: [SGZaloMediaAttachment(
                fileName: "anh.jpg", data: Data(repeating: 1, count: 6),
                imageWidth: 800, imageHeight: 600)])
        XCTAssertEqual(ids, ["m-img"])
        XCTAssertEqual(recorder.requests.count, 3)
        let uploadParams = try decryptedParams(recorder.requests[0])
        XCTAssertEqual(uploadParams["toid"] as? String, "u1")
        XCTAssertEqual(uploadParams["totalChunk"] as? Int, 2)
        XCTAssertEqual(uploadParams["chunkId"] as? Int, 1)
        XCTAssertEqual(uploadParams["isE2EE"] as? Int, 0)
        let secondChunk = try decryptedParams(recorder.requests[1])
        XCTAssertEqual(secondChunk["chunkId"] as? Int, 2)
        let sendParams = try decryptedParams(recorder.requests[2])
        XCTAssertEqual(sendParams["photoId"] as? String, "p1")
        XCTAssertEqual(sendParams["desc"] as? String, "Ảnh sản phẩm")
        XCTAssertEqual(sendParams["width"] as? Int, 800)
        XCTAssertEqual(sendParams["normalUrl"] as? String, "https://cdn/n.jpg")
        XCTAssertEqual(sendParams["hdSize"] as? String, "6")
        XCTAssertNil(sendParams["groupLayoutId"])
    }

    func testSendFileWaitsFileDoneAndChecksum() async throws {
        let recorder = Recorder()
        let registry = SGZaloUploadCompletionRegistry(timeoutSeconds: 2)
        // file_done về trước khi đăng ký chờ (WS nhanh hơn HTTP):
        // registry phải giữ lại, không treo.
        let payload = try JSONSerialization.data(withJSONObject: [
            "controls": [[
                "content": [
                    "act_type": "file_done", "fileId": "f1",
                    "data": ["url": "https://cdn/bao-gia.pdf"],
                ],
            ]],
        ])
        registry.handleControlPayload(payload)
        let transport = makeTransport(
            recorder: recorder, settings: makeSettings(chunkSize: 1024),
            registry: registry) { [secretKey] request in
            let url = request.url?.absoluteString ?? ""
            if url.contains("/api/group/asyncfile/upload") {
                XCTAssertTrue(url.contains("type=11"))
                return try Self.encryptedResponse(
                    ["fileId": "f1", "clientFileId": "cf9"], secretKey: secretKey)
            }
            if url.contains("/api/group/asyncfile/msg") {
                return try Self.encryptedResponse(["msgId": "m-file"], secretKey: secretKey)
            }
            throw SGZaloTransportError.rejected("unexpected-url")
        }
        let data = Data("hello".utf8)
        let ids = try await transport.sendMedia(
            conversationID: "g1", isGroup: true,
            attachments: [SGZaloMediaAttachment(fileName: "bao-gia.pdf", data: data)])
        XCTAssertEqual(ids, ["m-file"])
        let sendParams = try decryptedParams(recorder.requests[1])
        XCTAssertEqual(sendParams["grid"] as? String, "g1")
        XCTAssertEqual(sendParams["fileId"] as? String, "f1")
        XCTAssertEqual(sendParams["fileUrl"] as? String, "https://cdn/bao-gia.pdf")
        XCTAssertEqual(sendParams["extention"] as? String, "pdf")
        XCTAssertEqual(sendParams["clientId"] as? String, "cf9")
        // MD5("hello") vector chuẩn.
        XCTAssertEqual(sendParams["checksum"] as? String,
                       "5d41402abc4b2a76b9719d911017c592")
    }

    func testSendGIFUpthumbThenGif() async throws {
        let recorder = Recorder()
        let transport = makeTransport(
            recorder: recorder, settings: makeSettings(chunkSize: 1024)) { [secretKey] request in
            let url = request.url?.absoluteString ?? ""
            if url.contains("/api/message/upthumb") {
                return try Self.encryptedResponse(
                    ["url": "https://cdn/thumb.gif"], secretKey: secretKey)
            }
            if url.contains("/api/group/gif") {
                XCTAssertTrue(url.contains("type=1"))
                return try Self.encryptedResponse(["msgId": "m-gif"], secretKey: secretKey)
            }
            throw SGZaloTransportError.rejected("unexpected-url")
        }
        let ids = try await transport.sendMedia(
            conversationID: "g1", isGroup: true,
            attachments: [SGZaloMediaAttachment(
                fileName: "vui.gif", data: Data(repeating: 2, count: 10),
                imageWidth: 320, imageHeight: 240)])
        XCTAssertEqual(ids, ["m-gif"])
        let gifParams = try decryptedParams(recorder.requests[1])
        XCTAssertEqual(gifParams["grid"] as? String, "g1")
        XCTAssertEqual(gifParams["visibility"] as? Int, 0)
        XCTAssertEqual(gifParams["thumb"] as? String, "https://cdn/thumb.gif")
        XCTAssertEqual(gifParams["totalChunk"] as? Int, 1)
    }

    func testCaptionWithFileSendsTextFirst() async throws {
        let recorder = Recorder()
        let registry = SGZaloUploadCompletionRegistry(timeoutSeconds: 2)
        registry.complete(fileID: "f1", fileURL: "https://cdn/a.pdf")
        final class Sent: @unchecked Sendable {
            var texts: [String] = []
            let lock = NSLock()
            func add(_ text: String) { lock.lock(); texts.append(text); lock.unlock() }
        }
        let sent = Sent()
        let transport = makeTransport(
            recorder: recorder, settings: makeSettings(chunkSize: 1024),
            registry: registry,
            textSender: { _, _, text in sent.add(text); return "m-text" }
        ) { [secretKey] request in
            let url = request.url?.absoluteString ?? ""
            if url.contains("asyncfile/upload") {
                return try Self.encryptedResponse(
                    ["fileId": "f1", "clientFileId": "cf1"], secretKey: secretKey)
            }
            return try Self.encryptedResponse(["msgId": "m-file"], secretKey: secretKey)
        }
        let ids = try await transport.sendMedia(
            conversationID: "u1", isGroup: false, caption: "Báo giá đây ạ",
            attachments: [SGZaloMediaAttachment(
                fileName: "a.pdf", data: Data("x".utf8))])
        XCTAssertEqual(sent.texts, ["Báo giá đây ạ"])
        XCTAssertEqual(ids, ["m-file"])
    }

    func testValidationFailsBeforeNetwork() async {
        let recorder = Recorder()
        let transport = makeTransport(recorder: recorder, settings: makeSettings()) { _ in
            throw SGZaloTransportError.rejected("must-not-call")
        }
        // Thiếu width/height ảnh.
        do {
            _ = try await transport.sendMedia(
                conversationID: "u1", isGroup: false,
                attachments: [SGZaloMediaAttachment(
                    fileName: "anh.jpg", data: Data([1]))])
            XCTFail("ảnh thiếu metadata phải bị loại")
        } catch let error as SGZaloTransportError {
            XCTAssertEqual(error, .rejected("image-metadata-missing"))
        } catch { XCTFail("sai loại lỗi: \(error)") }
        // Đuôi cấm theo sharefile.
        do {
            _ = try await transport.sendMedia(
                conversationID: "u1", isGroup: false,
                attachments: [SGZaloMediaAttachment(
                    fileName: "chay.exe", data: Data([1]))])
            XCTFail("đuôi cấm phải bị loại")
        } catch let error as SGZaloTransportError {
            XCTAssertEqual(error, .rejected("restricted-extension-exe"))
        } catch { XCTFail("sai loại lỗi: \(error)") }
        // Caption + file mà không có textSender.
        do {
            _ = try await transport.sendMedia(
                conversationID: "u1", isGroup: false, caption: "hi",
                attachments: [SGZaloMediaAttachment(
                    fileName: "a.pdf", data: Data([1]))])
            XCTFail("caption không có đường gửi text phải bị loại")
        } catch let error as SGZaloTransportError {
            XCTAssertEqual(error, .rejected("caption-needs-text-sender"))
        } catch { XCTFail("sai loại lỗi: \(error)") }
        XCTAssertTrue(recorder.requests.isEmpty)
    }

    func testMissingShareFileSettingsFailsClosed() async {
        let recorder = Recorder()
        let transport = makeTransport(recorder: recorder, settings: nil) { _ in
            throw SGZaloTransportError.rejected("must-not-call")
        }
        do {
            _ = try await transport.sendMedia(
                conversationID: "u1", isGroup: false,
                attachments: [SGZaloMediaAttachment(
                    fileName: "a.pdf", data: Data([1]))])
            XCTFail("thiếu sharefile settings phải fail-closed")
        } catch let error as SGZaloTransportError {
            XCTAssertEqual(error, .notConnected)
        } catch { XCTFail("sai loại lỗi: \(error)") }
        XCTAssertTrue(recorder.requests.isEmpty)
    }

    func testUploadMinusOneIsAmbiguous() async {
        let recorder = Recorder()
        let transport = makeTransport(
            recorder: recorder, settings: makeSettings(chunkSize: 1024)) { [secretKey] _ in
            try Self.encryptedResponse(
                ["photoId": "-1", "fileId": "-1"], secretKey: secretKey)
        }
        do {
            _ = try await transport.sendMedia(
                conversationID: "u1", isGroup: false,
                attachments: [SGZaloMediaAttachment(
                    fileName: "anh.png", data: Data([1, 2]),
                    imageWidth: 10, imageHeight: 10)])
            XCTFail("photoId -1 phải báo ambiguous")
        } catch let error as SGZaloTransportError {
            XCTAssertEqual(error, .ambiguous("upload-rejected-minus-one"))
        } catch { XCTFail("sai loại lỗi: \(error)") }
    }

    /// Caption đã gửi thành tin riêng rồi upload lỗi: kết quả phải là
    /// ambiguous để job không retry gửi trùng caption, kể cả lỗi
    /// notConnected (cổng proxy rớt giữa caption và upload).
    func testCaptionSentThenUploadFailsIsAmbiguous() async {
        let recorder = Recorder()
        let captionCounter = Recorder()
        let transport = makeTransport(
            recorder: recorder, settings: makeSettings(chunkSize: 1024),
            textSender: { _, _, _ in
                captionCounter.record(URLRequest(
                    url: URL(string: "https://caption.example")!))
                return "m-caption"
            }) { _ in
            throw SGZaloTransportError.notConnected
        }
        do {
            _ = try await transport.sendMedia(
                conversationID: "u1", isGroup: false, caption: "Báo giá",
                attachments: [SGZaloMediaAttachment(
                    fileName: "bao-gia.pdf", data: Data([1, 2, 3]))])
            XCTFail("caption đã gửi + upload lỗi phải ambiguous")
        } catch let error as SGZaloTransportError {
            XCTAssertEqual(error, .ambiguous("media-partial-0-of-1"))
        } catch { XCTFail("sai loại lỗi: \(error)") }
        XCTAssertEqual(captionCounter.requests.count, 1)
    }

    func testShareFileSettingsParse() {
        let settings: [String: Any] = [
            "features": [
                "sharefile": [
                    "max_file": 10,
                    "max_size_share_file_v3": 100,
                    "chunk_size_file": 1_048_576,
                    "restricted_ext_file": ["EXE", "bat"],
                ],
            ],
        ]
        let parsed = SGZaloShareFileSettings.parse(settings)
        XCTAssertEqual(parsed?.maxFile, 10)
        XCTAssertEqual(parsed?.maxSizeShareFileV3MB, 100)
        XCTAssertEqual(parsed?.chunkSizeFile, 1_048_576)
        XCTAssertEqual(parsed?.restrictedExtFile, ["exe", "bat"])
        XCTAssertNil(SGZaloShareFileSettings.parse([:]))
    }
}
