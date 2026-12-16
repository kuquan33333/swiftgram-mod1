import XCTest
import SGBusinessCore
@testable import SGBusinessApp

final class ProviderWiringTests: XCTestCase {
    /// Đính kèm đến dạng "[image]"/"[file]" phải thành nhãn chưa hỗ
    /// trợ, không thành bong bóng chữ và không giả vờ xem được media.
    func testIncomingAttachmentPlaceholderBecomesUnsupportedLabel() {
        let image = SGBusinessApp.chatContent(fromIncomingText: "[image]")
        XCTAssertEqual(image.text, "")
        XCTAssertTrue(String(describing: image.kind).contains("unsupported"))
        XCTAssertTrue(String(describing: image.kind).contains("Ảnh"))

        let file = SGBusinessApp.chatContent(fromIncomingText: " [file] ")
        XCTAssertEqual(file.text, "")
        XCTAssertTrue(String(describing: file.kind).contains("File"))

        let text = SGBusinessApp.chatContent(fromIncomingText: "Shop còn hàng không?")
        XCTAssertEqual(text.text, "Shop còn hàng không?")
        XCTAssertEqual(String(describing: text.kind), "text")

        // Chữ thường chứa ngoặc không bị nuốt thành đính kèm.
        let mixed = SGBusinessApp.chatContent(fromIncomingText: "Giá [image] này bao nhiêu?")
        XCTAssertEqual(mixed.text, "Giá [image] này bao nhiêu?")
        XCTAssertEqual(String(describing: mixed.kind), "text")
    }

    /// Media đến có attachments thật: bong bóng incomingMedia +
    /// chú thích; placeholder "[image]" không hiện lại thành chữ.
    func testIncomingMediaContent() {
        let attachment = SGIncomingMediaAttachment(
            id: "m1-0", kind: .image,
            urlString: "https://cdn.example.com/a.jpg",
            thumbnailURLString: "https://cdn.example.com/t.jpg")
        let withCaption = SGBusinessApp.chatContent(
            caption: "Mẫu này còn không?", attachments: [attachment])
        XCTAssertEqual(withCaption.text, "Mẫu này còn không?")
        XCTAssertTrue(
            String(describing: withCaption.kind).contains("incomingMedia"))

        let placeholder = SGBusinessApp.chatContent(
            caption: "[image]", attachments: [attachment])
        XCTAssertEqual(placeholder.text, "")
        XCTAssertTrue(
            String(describing: placeholder.kind).contains("incomingMedia"))
    }

    func testChatMediaLabel() {
        XCTAssertEqual(
            SGBusinessApp.chatMediaLabel(fileNames: ["anh.jpg"]), "Ảnh")
        XCTAssertEqual(
            SGBusinessApp.chatMediaLabel(fileNames: ["clip.mp4"]), "Video")
        XCTAssertEqual(
            SGBusinessApp.chatMediaLabel(fileNames: ["bao-gia.pdf"]), "File")
        XCTAssertEqual(
            SGBusinessApp.chatMediaLabel(fileNames: ["anh.jpg", "bao-gia.pdf"]),
            "Đính kèm")
    }

    /// Bong bóng failed/unknown hiện lý do cụ thể từ lỗi job; unknown
    /// luôn kèm cảnh báo không gửi lại.
    func testChatStateDetailFromJobError() {
        let account = SGAccountKey(platform: .zalo, localAccountID: "shop1")
        func job(state: SGJobState, error: String?) -> SGJob {
            SGJob(
                idempotencyKey: "k-\(state.rawValue)-\(error ?? "nil")",
                account: account, state: state, createdAt: Date(),
                lastError: error)
        }
        XCTAssertTrue(SGBusinessApp.chatStateDetail(
            for: job(state: .failed, error: "exceed-max-size-100mb"))?
            .contains("100 MB") ?? false)
        XCTAssertTrue(SGBusinessApp.chatStateDetail(
            for: job(state: .failed, error: "restricted-extension-exe"))?
            .contains(".exe") ?? false)
        XCTAssertTrue(SGBusinessApp.chatStateDetail(
            for: job(state: .failed, error: "media-outbox-missing"))?
            .contains("Chọn lại") ?? false)
        XCTAssertTrue(SGBusinessApp.chatStateDetail(
            for: job(state: .unknown, error: "media-partial-1-of-3"))?
            .contains("đừng gửi lại") ?? false)
        XCTAssertNil(SGBusinessApp.chatStateDetail(
            for: job(state: .succeeded, error: nil)))
        XCTAssertNil(SGBusinessApp.chatStateDetail(
            for: job(state: .queued, error: nil)))
    }
}
