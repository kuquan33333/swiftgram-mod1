import XCTest
@testable import SGBusinessCore

final class IncomingMediaTests: XCTestCase {
    func testSafeURLOnlyHTTPSWithHost() {
        XCTAssertEqual(
            SGIncomingMediaAttachment.safeURLString(
                "https://CDN.Example.com/a.jpg?x=1"),
            "https://cdn.example.com/a.jpg?x=1")
        for bad in [
            "http://cdn.example.com/a.jpg",
            "javascript:alert(1)",
            "data:image/png;base64,AAAA",
            "file:///etc/passwd",
            "https://user:pass@cdn.example.com/a.jpg",
            "https:///a.jpg",
            "https://nodot/a.jpg",
            "https://cdn.example.com/a b.jpg",
            "",
        ] {
            XCTAssertNil(
                SGIncomingMediaAttachment.safeURLString(bad), bad)
        }
        XCTAssertNil(SGIncomingMediaAttachment.safeURLString(nil))
    }

    func testAttachmentDropsUnsafeURLsKeepsLabel() {
        let attachment = SGIncomingMediaAttachment(
            id: "m1-0", kind: .image, title: "anh.jpg",
            urlString: "http://cdn.example.com/anh.jpg",
            thumbnailURLString: "https://cdn.example.com/thumb.jpg",
            width: 800, height: 600, sizeBytes: 2048)
        XCTAssertNil(attachment.url)
        XCTAssertEqual(
            attachment.thumbnailURL?.absoluteString,
            "https://cdn.example.com/thumb.jpg")
        XCTAssertEqual(attachment.kind.label, "Ảnh")
        XCTAssertEqual(attachment.detailText, "anh.jpg · 2 KB")
    }

    func testDecodeAlsoFiltersUnsafeURL() throws {
        let json = Data("""
        {"id":"m1-0","kind":"link","title":"Trang lạ",
         "urlString":"javascript:alert(1)"}
        """.utf8)
        let decoded = try JSONDecoder().decode(
            SGIncomingMediaAttachment.self, from: json)
        XCTAssertNil(decoded.url)
        XCTAssertEqual(decoded.kind, .link)
    }

    func testPreviewText() {
        let image = SGIncomingMediaAttachment(id: "1", kind: .image)
        XCTAssertEqual(
            SGIncomingMediaAttachment.previewText(
                attachments: [image], caption: "Mẫu này còn không?"),
            "[Ảnh] Mẫu này còn không?")
        let file = SGIncomingMediaAttachment(
            id: "2", kind: .file, title: "bao-gia.pdf")
        XCTAssertEqual(
            SGIncomingMediaAttachment.previewText(
                attachments: [file], caption: ""),
            "[File] bao-gia.pdf")
    }

    func testFacebookAttachmentTypeAndLimit() {
        XCTAssertEqual(
            SGMediaAttachmentDraft(fileName: "a.jpg", data: Data([1]),
                imageWidth: 1, imageHeight: 1).facebookAttachmentType,
            "image")
        XCTAssertEqual(
            SGMediaAttachmentDraft(fileName: "a.mp4", data: Data([1]))
                .facebookAttachmentType,
            "video")
        XCTAssertEqual(
            SGMediaAttachmentDraft(fileName: "a.webp", data: Data([1]),
                imageWidth: 1, imageHeight: 1).facebookAttachmentType,
            "file")
        let big = SGMediaAttachmentDraft(
            fileName: "lon.mp4",
            data: Data(repeating: 1,
                       count: SGMediaAttachmentDraft.facebookMaxFileBytes + 1))
        XCTAssertNotNil(
            SGMediaAttachmentDraft.facebookBatchValidationError([big]))
    }

    func testStagedMediaStoreRoundTripAndBadRef() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("sg-staged-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let store = SGStagedMediaStore(
            directoryName: "unused", baseDirectory: base)
        let ref = UUID().uuidString
        try store.stage(ref: ref, attachments: [
            SGMediaAttachmentDraft(fileName: "bao-gia.pdf", data: Data([1, 2, 3])),
        ])
        XCTAssertTrue(store.contains(ref: ref))
        let loaded = try store.load(ref: ref)
        XCTAssertEqual(loaded.first?.fileName, "bao-gia.pdf")
        XCTAssertEqual(loaded.first?.data, Data([1, 2, 3]))
        XCTAssertThrowsError(try store.load(ref: "../etc"))
        store.remove(ref: ref)
        XCTAssertFalse(store.contains(ref: ref))
    }
}
