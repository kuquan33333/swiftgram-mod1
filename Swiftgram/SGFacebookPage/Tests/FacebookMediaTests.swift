import XCTest
import SGBusinessCore
import SGFacebookPage

private struct MediaStubTransport: SGFacebookPageTransport {
    func sendMessage(pageID: String, recipientPSID: String, text: String) async throws -> String { "fb-m1" }
    func sendPrivateReply(pageID: String, commentID: String, text: String) async throws -> String { "fb-pr1" }
}

final class FacebookMediaTests: XCTestCase {
    private func makeClient(
        mediaStore: SGStagedMediaStore
    ) -> SGFacebookPageClient {
        SGFacebookPageClient(
            page: SGFacebookPage(
                id: "page1", name: "Anh Khoi",
                accountKey: SGAccountKey(
                    platform: .facebookPage, localAccountID: "page1")),
            mediaStore: mediaStore)
    }

    private func tempStore() -> (SGStagedMediaStore, URL) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("sg-fb-media-test-\(UUID().uuidString)")
        return (SGStagedMediaStore(directoryName: "unused", baseDirectory: base), base)
    }

    func testWebhookAttachmentsParsed() throws {
        let payload = """
        {"object":"page","entry":[{"id":"page1","messaging":[
          {"sender":{"id":"psid1"},"recipient":{"id":"page1"},
           "timestamp":1700000000000,
           "message":{"mid":"m1","attachments":[
             {"type":"image","payload":{"url":"https://cdn.example.com/a.jpg"}},
             {"type":"file","payload":{"url":"http://cdn.example.com/b.pdf"}}
           ]}}
        ]}]}
        """
        let events = try SGFBWebhookParser.parse(Data(payload.utf8))
        let event = try XCTUnwrap(events.first)
        XCTAssertEqual(event.text, "[image]")
        XCTAssertEqual(event.attachments.count, 2)
        XCTAssertEqual(event.attachments[0].kind, .image)
        XCTAssertNotNil(event.attachments[0].url)
        XCTAssertEqual(event.attachments[1].kind, .file)
        XCTAssertNil(event.attachments[1].url)
    }

    func testPollResponseAttachments() throws {
        let queued = try SGFBRelayClient.parsePollResponse(Data("""
        {"events":[{"key":"event:page1:1:m1","page_id":"page1",
          "sender_psid":"psid1","message_id":"m1","text":"[video]",
          "timestamp_ms":1700000000000,"kind":"message",
          "is_from_page":false,
          "attachments":[{"type":"video",
            "url":"https://cdn.example.com/clip.mp4","title":""}]}]}
        """.utf8), pageID: "page1")
        XCTAssertEqual(queued.first?.event.attachments.first?.kind, .video)
        XCTAssertNotNil(queued.first?.event.attachments.first?.url)
    }

    func testMediaJobSendsAndCleansStaged() async throws {
        let (store, base) = tempStore()
        defer { try? FileManager.default.removeItem(at: base) }
        let client = makeClient(mediaStore: store)
        let now = Date()
        _ = client.normalize(SGFBWebhookEvent(
            pageID: "page1", senderPSID: "psid1", messageID: "in1",
            text: "Gửi mẫu giúp em", timestamp: now))
        let job = try XCTUnwrap(client.enqueueMediaSend(
            toPSID: "psid1", caption: "Mẫu đây ạ",
            attachments: [SGMediaAttachmentDraft(
                fileName: "mau.jpg", data: Data([1, 2]),
                imageWidth: 10, imageHeight: 10)],
            idempotencyKey: "media-1", now: now))
        XCTAssertEqual(job.payload?.channel, .facebookMedia)
        let ref = try XCTUnwrap(job.payload?.attachmentRef)
        XCTAssertTrue(store.contains(ref: ref))

        // Không cấp mediaSender: job media nằm yên, không bị đánh hỏng.
        let untouched = await client.processNext(
            transport: MediaStubTransport(), now: now)
        XCTAssertNil(untouched)
        XCTAssertEqual(client.jobStore.job(id: job.id)?.state, .queued)

        let done = await client.processNext(
            transport: MediaStubTransport(),
            mediaSender: { _, _, caption, attachments in
                XCTAssertEqual(caption, "Mẫu đây ạ")
                XCTAssertEqual(attachments.first?.fileName, "mau.jpg")
                return ["fb-cap", "fb-img"]
            },
            now: now)
        XCTAssertEqual(done?.state, .succeeded)
        XCTAssertFalse(store.contains(ref: ref))
    }

    func testMediaJobOutsideWindowAndTooLargeRejected() async throws {
        let (store, base) = tempStore()
        defer { try? FileManager.default.removeItem(at: base) }
        let client = makeClient(mediaStore: store)
        let now = Date()
        // Chưa có tin khách: cửa sổ đóng, không xếp được.
        XCTAssertNil(client.enqueueMediaSend(
            toPSID: "psid1",
            attachments: [SGMediaAttachmentDraft(
                fileName: "a.pdf", data: Data([1]))],
            idempotencyKey: "media-out", now: now))
        _ = client.normalize(SGFBWebhookEvent(
            pageID: "page1", senderPSID: "psid1", messageID: "in1",
            text: "hi", timestamp: now))
        let big = SGMediaAttachmentDraft(
            fileName: "lon.mp4",
            data: Data(repeating: 1,
                       count: SGMediaAttachmentDraft.facebookMaxFileBytes + 1))
        XCTAssertNil(client.enqueueMediaSend(
            toPSID: "psid1", attachments: [big],
            idempotencyKey: "media-big", now: now))
    }

    func testAttachmentRequestMultipartShape() throws {
        let request = try SGFacebookGraphRequestBuilder
            .makeSendAttachmentRequest(
                graphVersion: "v21.0", pageID: "123",
                recipientPSID: "psid-1",
                attachment: SGMediaAttachmentDraft(
                    fileName: "mau.jpg", data: Data([9, 8, 7]),
                    imageWidth: 10, imageHeight: 10),
                pageAccessToken: "token-test")
        XCTAssertEqual(
            request.url?.absoluteString,
            "https://graph.facebook.com/v21.0/123/messages")
        let body = String(
            decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
        XCTAssertTrue(body.contains("name=\"recipient[id]\""))
        XCTAssertTrue(body.contains("psid-1"))
        XCTAssertTrue(body.contains("name=\"message[attachment][type]\""))
        XCTAssertTrue(body.contains("image"))
        XCTAssertTrue(body.contains("filename=\"mau.jpg\""))
        XCTAssertTrue(
            (request.value(forHTTPHeaderField: "Content-Type") ?? "")
                .hasPrefix("multipart/form-data; boundary="))
    }
}
