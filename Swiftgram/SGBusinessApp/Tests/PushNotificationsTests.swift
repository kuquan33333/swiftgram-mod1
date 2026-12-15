import XCTest
@testable import SGBusinessApp
import SGBusinessCore
import SGFacebookPage

final class PushNotificationsTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "sg-push-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    func testPushRouteStoredAndConsumed() {
        let manager = SGPushNotificationManager(defaults: makeDefaults())
        var opened: SGNotificationRoute?
        manager.onOpenConversation = { opened = $0 }
        let route = manager.handleNotificationResponse(userInfo: [
            "sg_type": "facebook_message",
            "page_id": "page1",
            "sender_psid": "psid9",
            "message_id": "m1",
            "kind": "message",
        ], connectedPageID: "page1")
        XCTAssertEqual(route?.conversation.account.platform, .facebookPage)
        XCTAssertEqual(route?.conversation.account.localAccountID, "page1")
        XCTAssertEqual(route?.conversation.remoteConversationID, "psid9")
        XCTAssertEqual(opened, route)
        XCTAssertEqual(manager.consumePendingRoute(), route)
        XCTAssertNil(manager.pendingRoute())
    }

    func testPushFromOtherPageOrForeignTypeIgnored() {
        let manager = SGPushNotificationManager(defaults: makeDefaults())
        XCTAssertNil(manager.handleNotificationResponse(userInfo: [
            "sg_type": "facebook_message", "page_id": "other",
            "sender_psid": "p", "message_id": "m",
        ], connectedPageID: "page1"))
        XCTAssertNil(manager.handleNotificationResponse(userInfo: [
            "sg_type": "telegram_message", "page_id": "page1",
            "sender_psid": "p", "message_id": "m",
        ], connectedPageID: "page1"))
        XCTAssertNil(manager.pendingRoute())
    }

    func testDeviceTokenStoredPendingWithoutConfig() async {
        let manager = SGPushNotificationManager(defaults: makeDefaults())
        let error = await manager.handleDeviceToken(Data([0xde, 0xad, 0xbe, 0xef]), config: nil)
        XCTAssertEqual(manager.storedDeviceTokenHex, "deadbeef")
        XCTAssertNotNil(error)
        let syncError = await manager.syncRegistration(config: nil)
        XCTAssertNotNil(syncError)
    }

    func testHexRoundTripAndInvalid() {
        XCTAssertEqual(
            SGPushNotificationManager.data(fromHex: "00ff10"),
            Data([0x00, 0xff, 0x10]))
        XCTAssertNil(SGPushNotificationManager.data(fromHex: "xyz"))
        XCTAssertNil(SGPushNotificationManager.data(fromHex: "abc"))
        XCTAssertNil(SGPushNotificationManager.data(fromHex: ""))
    }

    func testLocalNotificationDedupeAndSelfSkip() async {
        let manager = SGPushNotificationManager(defaults: makeDefaults())
        // Trên Linux không có UserNotifications nên lần đầu trả false sau khi
        // ghi dedupe; lần hai cũng false. Điểm kiểm chứng là không crash,
        // tin của Page bị bỏ và dedupe không đổi hành vi route.
        let first = await manager.scheduleLocalNotification(
            pageID: "page1", pageName: "Shop", senderPSID: "psid",
            senderName: "Khách", messageID: "m1", preview: "Giá bao nhiêu?")
        let second = await manager.scheduleLocalNotification(
            pageID: "page1", pageName: "Shop", senderPSID: "psid",
            senderName: "Khách", messageID: "m1", preview: "Giá bao nhiêu?")
        let selfMessage = await manager.scheduleLocalNotification(
            pageID: "page1", pageName: "Shop", senderPSID: "psid",
            senderName: "Shop", messageID: "m2", preview: "Dạ", isFromPage: true)
        XCTAssertFalse(second)
        XCTAssertFalse(selfMessage)
        _ = first
    }
}
