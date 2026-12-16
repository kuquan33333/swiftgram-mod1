import XCTest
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
}
