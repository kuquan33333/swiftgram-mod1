import Foundation
import XCTest
@testable import SGToolsCore

final class BotAPITests: XCTestCase {
    func testBotAPIBuildAndParse() throws {
        let token = "123456789:AAEabcdefghijklmnopqrstuvwxyz0123456789"
        let spec = try BotAPI.build(token: token, method: .getMe)
        XCTAssertEqual(spec.url.host, "api.telegram.org")
        XCTAssertThrowsError(try BotAPI.build(token: "bad", method: .getMe))
        let data = Data(#"{"ok":true,"result":{"id":123,"username":"shop_bot","can_join_groups":true,"can_read_all_group_messages":false}}"#.utf8)
        let info = try BotAPI.parseGetMe(data)
        XCTAssertEqual(info.username, "shop_bot")
        XCTAssertTrue(info.canJoinGroups)
        XCTAssertTrue(BotAPI.parseOk(Data(#"{"ok":true}"#.utf8)))
        XCTAssertThrowsError(try BotAPI.setWebhookParameters(url: "http://example.com/hook", secretToken: "1234567890abcdef"))
        let params = try BotAPI.setWebhookParameters(url: "https://example.com/hook", secretToken: "1234567890abcdef")
        XCTAssertEqual(params["url"] as? String, "https://example.com/hook")
    }
}
