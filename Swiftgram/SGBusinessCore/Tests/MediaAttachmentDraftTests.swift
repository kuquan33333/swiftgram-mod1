import XCTest
@testable import SGBusinessCore

final class MediaAttachmentDraftTests: XCTestCase {
    private func image(_ name: String = "anh.jpg", bytes: Int = 10) -> SGMediaAttachmentDraft {
        SGMediaAttachmentDraft(
            fileName: name, data: Data(repeating: 1, count: bytes),
            imageWidth: 800, imageHeight: 600)
    }

    func testKindLabelAndBatchLabel() {
        XCTAssertEqual(image().kindLabel, "Ảnh")
        XCTAssertEqual(image("dong.gif").kindLabel, "GIF")
        XCTAssertEqual(
            SGMediaAttachmentDraft(fileName: "clip.mp4", data: Data([1])).kindLabel,
            "Video")
        XCTAssertEqual(
            SGMediaAttachmentDraft(fileName: "bao-gia.pdf", data: Data([1])).kindLabel,
            "File")
        XCTAssertEqual(
            SGMediaAttachmentDraft.batchLabel(fileNames: ["a.jpg", "b.png"]), "Ảnh")
        XCTAssertEqual(
            SGMediaAttachmentDraft.batchLabel(fileNames: ["a.jpg", "b.pdf"]),
            "Đính kèm")
        XCTAssertEqual(SGMediaAttachmentDraft.batchLabel(fileNames: []), "Đính kèm")
    }

    func testValidationRejectsBadDrafts() {
        XCTAssertNil(image().validationError)
        XCTAssertNotNil(SGMediaAttachmentDraft(
            fileName: "anh.jpg", data: Data([1])).validationError,
            "Ảnh thiếu kích thước phải bị chặn trước khi gửi")
        XCTAssertNotNil(SGMediaAttachmentDraft(
            fileName: "trong.pdf", data: Data()).validationError)
        XCTAssertNotNil(SGMediaAttachmentDraft(
            fileName: "khong-duoi", data: Data([1])).validationError)
        XCTAssertNotNil(SGMediaAttachmentDraft(
            fileName: "xau\"ten.pdf", data: Data([1])).validationError)
        XCTAssertNil(SGMediaAttachmentDraft(
            fileName: "bao-gia.pdf", data: Data([1])).validationError)
    }

    func testBatchValidationLimits() {
        XCTAssertNotNil(SGMediaAttachmentDraft.batchValidationError([]))
        let tooMany = (0...SGMediaAttachmentDraft.maxBatchCount).map {
            image("anh-\($0).jpg")
        }
        XCTAssertNotNil(SGMediaAttachmentDraft.batchValidationError(tooMany))
        XCTAssertNil(SGMediaAttachmentDraft.batchValidationError([image()]))
    }

    func testSanitizedFileName() {
        XCTAssertEqual(
            SGMediaAttachmentDraft.sanitizedFileName(
                "/tmp/bao gia\".pdf", fallbackExtension: "pdf"),
            "bao gia-.pdf")
        XCTAssertEqual(
            SGMediaAttachmentDraft.sanitizedFileName(
                "", fallbackExtension: "jpg"),
            "dinh-kem.jpg")
        XCTAssertEqual(
            SGMediaAttachmentDraft.sanitizedFileName(
                "anh", fallbackExtension: "jpg"),
            "anh.jpg")
    }

    func testSizeText() {
        XCTAssertEqual(SGMediaAttachmentDraft.sizeText(512), "512 B")
        XCTAssertEqual(SGMediaAttachmentDraft.sizeText(2048), "2 KB")
        XCTAssertEqual(SGMediaAttachmentDraft.sizeText(3 * 1024 * 1024), "3.0 MB")
    }
}
