import XCTest
import SGBusinessCore
@testable import SGZaloWeb

final class ZaloIncomingMediaTests: XCTestCase {
    private func rawMessage(
        msgType: String, content: [String: Any]
    ) -> SGZaloRawMessage? {
        SGZaloWebListener.rawMessage(
            from: [
                "uidFrom": "u1", "idTo": "u1", "msgId": "m1",
                "cliMsgId": "c1", "msgType": msgType,
                "content": content, "ts": 1_700_000_000_000,
                "dName": "Khách",
            ],
            isGroup: false, selfUID: "self1")
    }

    func testPhotoWithCaptionThumbnail() throws {
        let raw = try XCTUnwrap(rawMessage(
            msgType: "chat.photo",
            content: [
                "title": "Mẫu này còn không?",
                "href": "https://cdn.example.com/normal.jpg",
                "thumb": "https://cdn.example.com/thumb.jpg",
                "width": 800, "height": 600,
            ]))
        XCTAssertEqual(raw.text, "[image]")
        XCTAssertEqual(raw.caption, "Mẫu này còn không?")
        let attachment = try XCTUnwrap(raw.attachments.first)
        XCTAssertEqual(attachment.kind, .image)
        XCTAssertEqual(attachment.url?.host, "cdn.example.com")
        XCTAssertEqual(
            attachment.thumbnailURL?.absoluteString,
            "https://cdn.example.com/thumb.jpg")
        XCTAssertEqual(attachment.width, 800)
    }

    func testFileTitleAndSizeFromParams() throws {
        let raw = try XCTUnwrap(rawMessage(
            msgType: "share.file",
            content: [
                "title": "bao-gia.pdf",
                "href": "https://cdn.example.com/bao-gia.pdf",
                "params": "{\"fileSize\":2048}",
            ]))
        let attachment = try XCTUnwrap(raw.attachments.first)
        XCTAssertEqual(attachment.kind, .file)
        XCTAssertEqual(attachment.title, "bao-gia.pdf")
        XCTAssertEqual(attachment.sizeBytes, 2048)
        XCTAssertEqual(raw.caption, "")
    }

    func testVideoDurationAndUnsafeLinkDropped() throws {
        let raw = try XCTUnwrap(rawMessage(
            msgType: "chat.video",
            content: [
                "href": "http://cdn.example.com/clip.mp4",
                "thumb": "https://cdn.example.com/clip.jpg",
                "duration": 65,
            ]))
        let attachment = try XCTUnwrap(raw.attachments.first)
        XCTAssertEqual(attachment.kind, .video)
        XCTAssertNil(attachment.url)
        XCTAssertNotNil(attachment.thumbnailURL)
        XCTAssertEqual(attachment.durationSeconds, 65)
    }

    func testLinkAndTextDictUnchanged() throws {
        let link = try XCTUnwrap(rawMessage(
            msgType: "share.link",
            content: [
                "title": "Trang sản phẩm",
                "href": "https://shop.example.com/sp/1",
                "thumb": "https://shop.example.com/og.jpg",
                "description": "Mô tả ngắn",
            ]))
        XCTAssertEqual(link.attachments.first?.kind, .link)
        XCTAssertEqual(link.caption, "Mô tả ngắn")

        let text = try XCTUnwrap(rawMessage(
            msgType: "webchat", content: ["title": "Xin chào"]))
        XCTAssertTrue(text.attachments.isEmpty)
        XCTAssertEqual(text.text, "Xin chào")
    }
}
