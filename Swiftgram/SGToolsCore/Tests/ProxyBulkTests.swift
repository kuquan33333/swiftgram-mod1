import Foundation
import XCTest
@testable import SGToolsCore

final class ProxyBulkTests: XCTestCase {
    func testBulkFormatsDedupeAndInvalidRows() throws {
        let text = """
        host,port,username,password,group
        proxy1.example.com,1080,user1,pass1,Nhóm A
        203.0.113.10:1080
        socks5://user2:pass2@proxy2.example.com:2080
        proxy1.example.com,1080,user1,pass1,Nhóm A
        bad host!,99999
        mtproto://mt.example.com:443?secret=0123456789abcdef0123456789abcdef
        tg://proxy?server=mt2.example.com&port=8443&secret=abcdef0123456789abcdef0123456789
        host3.example.com:1080:user3:pass3
        # comment
        """
        let preview = try ToolsProxyBulk.preview(Data(text.utf8))
        XCTAssertEqual(preview.profiles.count, 6)
        XCTAssertEqual(preview.duplicateRows, [5])
        XCTAssertEqual(preview.invalidRows, [6])
        XCTAssertEqual(preview.profiles[0].group, "Nhóm A")
        XCTAssertEqual(preview.profiles[0].username, "user1")
        XCTAssertEqual(preview.profiles[3].kind, .mtproto)
        XCTAssertEqual(preview.profiles[3].secretData?.count, 16)
        XCTAssertEqual(preview.profiles[4].kind, .mtproto)
        // Redacted display never leaks credentials or secrets.
        for profile in preview.profiles {
            XCTAssertFalse(profile.redactedDescription.contains("pass"))
            XCTAssertFalse(profile.redactedDescription.contains("0123456789abcdef"))
        }
        // Existing keys dedupe against the native list.
        let again = try ToolsProxyBulk.preview(Data(text.utf8), existingKeys: Set(preview.profiles.map(\.dedupeKey)))
        XCTAssertTrue(again.profiles.isEmpty)
        XCTAssertEqual(again.duplicateRows.count, 7)
    }
    func testBulkBoundsAndEncoding() {
        XCTAssertThrowsError(try ToolsProxyBulk.preview(Data(repeating: 0x61, count: ToolsProxyBulk.maximumBytes + 1)))
        XCTAssertThrowsError(try ToolsProxyBulk.preview(Data([0xff, 0xfe, 0x00])))
        let empty = try? ToolsProxyBulk.preview(Data())
        XCTAssertEqual(empty?.profiles.count, 0)
    }
    func testAccountMetaStoreAndSearch() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ToolsAccountMetaStore(directory: dir)
        XCTAssertTrue(try store.all().isEmpty)
        try store.set(ToolsAccountMeta(label: "Shop chính", group: "Bán hàng"), for: 11)
        try store.set(ToolsAccountMeta(label: "CSKH", group: "Hỗ trợ"), for: 22)
        let all = try store.all()
        XCTAssertEqual(all[11]?.label, "Shop chính")
        XCTAssertTrue(ToolsAccountMetaStore.matches(query: "ban hang", name: "Anh", meta: all[11]))
        XCTAssertTrue(ToolsAccountMetaStore.matches(query: "cskh", name: "Anh", meta: all[22]))
        XCTAssertFalse(ToolsAccountMetaStore.matches(query: "xyz", name: "Anh", meta: all[11]))
        try store.remove(accountID: 11)
        XCTAssertNil(try store.all()[11])
        XCTAssertThrowsError(try store.set(ToolsAccountMeta(label: String(repeating: "a", count: 200)), for: 33))
    }
}
