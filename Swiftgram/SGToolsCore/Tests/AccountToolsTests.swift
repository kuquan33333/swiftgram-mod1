import Foundation
import XCTest
@testable import SGToolsCore

final class AccountToolsTests: XCTestCase {
    private func parse(_ text: String) throws -> ToolsProxyEndpoint { try ToolsProxyEndpoint.parse(Data(text.utf8)) }
    func testProxyFormats() throws {
        let first = try parse("socks5://Proxy.Example:1080\n")
        XCTAssertEqual(first.host, "proxy.example")
        XCTAssertEqual(first.port, 1080)
        XCTAssertEqual(try parse("\u{feff}host,port\r\nproxy.example,1080\r\n"), first)
        XCTAssertEqual(try parse("proxy.example:1080"), first)
        XCTAssertEqual(try parse("192.0.2.1:65535").port, 65535)
    }
    func testRejectCredentialsAndUnsupportedFormats() {
        for text in ["socks5://user:secret@proxy.example:1080", "proxy.example,1080,user,password", "mtproto://proxy.example:443", "https://proxy.example:443", "[::1]:1080", "proxy.example:1080/path", "proxy.example:1080#x", "proxy.example:1080\u{0}"] {
            XCTAssertThrowsError(try parse(text), text)
        }
    }
    func testRejectInvalidHostAndPort() {
        for text in ["", "host,port", "a..b:80", "-a:80", "a-:80", "é.example:80", "999.2.3.4:80", "01.2.3.4:80", "1:80", "a:0", "a:65536", "a:+80", "a:-1", "a:", "a:1.5"] { XCTAssertThrowsError(try parse(text), text) }
    }
    func testBoundsAndMultipleRecords() {
        XCTAssertThrowsError(try parse("a:80\nb:80")) { XCTAssertEqual($0 as? ToolsProxyImportError, .multipleRecords) }
        XCTAssertThrowsError(try ToolsProxyEndpoint.parse(Data(repeating: 97, count: 4097))) { XCTAssertEqual($0 as? ToolsProxyImportError, .tooLarge) }
        XCTAssertThrowsError(try ToolsProxyEndpoint.parse(Data([0xff]))) { XCTAssertEqual($0 as? ToolsProxyImportError, .invalidEncoding) }
    }
    func testRosterAndSwitchGuards() {
        XCTAssertEqual(ToolsAccountRoster.orderedIDs([2, 1, 3, 2], current: 3), [3, 2, 1])
        XCTAssertEqual(ToolsAccountRoster.orderedIDs([2, 1], current: 5), [2, 1])
        XCTAssertTrue(ToolsAccountRoster.canSwitch(to: 2, current: 1, available: [1, 2], enabled: true))
        XCTAssertFalse(ToolsAccountRoster.canSwitch(to: 1, current: 1, available: [1, 2], enabled: true))
        XCTAssertFalse(ToolsAccountRoster.canSwitch(to: 2, current: 1, available: [1], enabled: true))
        XCTAssertFalse(ToolsAccountRoster.canSwitch(to: 2, current: nil, available: [2], enabled: true))
        XCTAssertFalse(ToolsAccountRoster.canSwitch(to: 2, current: 1, available: [1, 2], enabled: false))
    }
}
