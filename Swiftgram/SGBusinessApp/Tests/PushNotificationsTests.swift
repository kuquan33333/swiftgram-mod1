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

    // MARK: - Cổng chống push đúp khi chạm nhanh

    func testOpenGateBlocksRapidDuplicateAndTransitionOverlap() {
        let gate = SGConversationOpenGate(
            sameConversationWindow: 1.0, transitionWindow: 0.7)
        let keyA = SGConversationKey(
            account: SGAccountKey(platform: .zalo, localAccountID: "nick1"),
            remoteConversationID: "uid1")
        let keyB = SGConversationKey(
            account: SGAccountKey(platform: .zalo, localAccountID: "nick1"),
            remoteConversationID: "uid2")
        let start = Date(timeIntervalSince1970: 1_000)

        XCTAssertEqual(gate.claim(keyA, now: start), .open)
        // Chạm nhanh lần hai vào cùng hội thoại: không push đúp.
        XCTAssertEqual(
            gate.claim(keyA, now: start.addingTimeInterval(0.2)),
            .duplicateSameConversation)
        // Hội thoại khác trong lúc đang chuyển cảnh: busy + hẹn thử lại.
        guard case let .busy(retryAfter) = gate.claim(
            keyB, now: start.addingTimeInterval(0.3)) else {
            return XCTFail("Phải busy trong cửa sổ chuyển cảnh")
        }
        XCTAssertEqual(retryAfter, 0.4, accuracy: 0.001)
        // Hết cửa sổ chuyển cảnh nhưng chưa hết cửa sổ cùng hội thoại.
        XCTAssertEqual(gate.claim(keyB, now: start.addingTimeInterval(0.8)), .open)
        XCTAssertEqual(
            gate.claim(keyB, now: start.addingTimeInterval(0.9)),
            .duplicateSameConversation)
        // Mở lại có chủ đích sau khi hết cửa sổ: qua được, không kẹt.
        XCTAssertEqual(gate.claim(keyB, now: start.addingTimeInterval(2.0)), .open)
        // Đồng hồ nhảy lùi không chặn oan.
        XCTAssertEqual(gate.claim(keyA, now: start), .open)
    }

    // MARK: - Phân giải route đúng hội thoại/tài khoản

    private func route(
        _ platform: SGPlatform, account: String, remote: String
    ) -> SGNotificationRoute {
        SGNotificationRoute(
            conversation: SGConversationKey(
                account: SGAccountKey(platform: platform, localAccountID: account),
                remoteConversationID: remote),
            messageID: "m1", kind: "message", createdAt: Date())
    }

    func testResolverMatchesExactAccountNotJustRemoteID() {
        // Cùng mã hội thoại dưới hai nick: phải lấy đúng nick của route.
        let summaryNick1 = SGConversationSummary(
            key: SGConversationKey(
                account: SGAccountKey(platform: .zalo, localAccountID: "nick1"),
                remoteConversationID: "uid9"),
            title: "Khách nick 1", lastMessageAt: Date())
        let summaryNick2 = SGConversationSummary(
            key: SGConversationKey(
                account: SGAccountKey(platform: .zalo, localAccountID: "nick2"),
                remoteConversationID: "uid9"),
            title: "Khách nick 2", lastMessageAt: Date())
        let resolved = SGNotificationRouteResolver.summary(
            for: route(.zalo, account: "nick2", remote: "uid9"),
            accounts: [
                SGBusinessAccount(
                    key: summaryNick1.key.account, displayName: "Nick 1"),
                SGBusinessAccount(
                    key: summaryNick2.key.account, displayName: "Nick 2"),
            ],
            conversations: [summaryNick1, summaryNick2],
            connectedPageID: nil)
        XCTAssertEqual(resolved?.key, summaryNick2.key)
        XCTAssertEqual(resolved?.title, "Khách nick 2")
    }

    func testResolverRejectsStalePageLoggedOutAndMissingAccount() {
        // Route của Page khác Page đang kết nối / chưa kết nối Page.
        XCTAssertNil(SGNotificationRouteResolver.summary(
            for: route(.facebookPage, account: "page-old", remote: "psid1"),
            accounts: [], conversations: [], connectedPageID: "page-new"))
        XCTAssertNil(SGNotificationRouteResolver.summary(
            for: route(.facebookPage, account: "page1", remote: "psid1"),
            accounts: [], conversations: [], connectedPageID: nil))
        // Nick đã đăng xuất: không mở dù tóm tắt còn trong store.
        let key = SGConversationKey(
            account: SGAccountKey(platform: .zalo, localAccountID: "nick1"),
            remoteConversationID: "uid1")
        XCTAssertNil(SGNotificationRouteResolver.summary(
            for: route(.zalo, account: "nick1", remote: "uid1"),
            accounts: [SGBusinessAccount(
                key: key.account, displayName: "Nick 1", state: .loggedOut)],
            conversations: [SGConversationSummary(
                key: key, title: "Khách", lastMessageAt: Date())],
            connectedPageID: nil))
        // Nick đã xoá và không còn tóm tắt: không dựng hội thoại ma.
        XCTAssertNil(SGNotificationRouteResolver.summary(
            for: route(.zalo, account: "nick-gone", remote: "uid1"),
            accounts: [], conversations: [], connectedPageID: nil))
        // Peer Telegram không phải số: không navigate nhầm.
        XCTAssertNil(SGNotificationRouteResolver.summary(
            for: route(.telegram, account: "123", remote: "not-a-peer"),
            accounts: [SGBusinessAccount(
                key: SGAccountKey(platform: .telegram, localAccountID: "123"),
                displayName: "Telegram")],
            conversations: [], connectedPageID: nil))
    }

    func testResolverBuildsPlaceholderBeforePollOrSummaryExists() {
        // Push Fanpage tới trước poll relay: vẫn mở đúng Page+PSID.
        let fanpage = SGNotificationRouteResolver.summary(
            for: route(.facebookPage, account: "page1", remote: "psid7"),
            accounts: [], conversations: [], connectedPageID: "page1")
        XCTAssertEqual(fanpage?.key.account.localAccountID, "page1")
        XCTAssertEqual(fanpage?.key.remoteConversationID, "psid7")
        XCTAssertEqual(fanpage?.kind, .pageInbox)
        // Handoff Zalo khi nick còn tồn tại nhưng chưa có tóm tắt.
        let zalo = SGNotificationRouteResolver.summary(
            for: route(.zalo, account: "nick1", remote: "uid7"),
            accounts: [SGBusinessAccount(
                key: SGAccountKey(platform: .zalo, localAccountID: "nick1"),
                displayName: "Nick 1")],
            conversations: [], connectedPageID: nil)
        XCTAssertEqual(zalo?.key.remoteConversationID, "uid7")
    }

    // MARK: - Pending route: tiêu thụ đúng route, hết hạn, token handler

    func testConsumePendingMatchingKeepsNewerRoute() {
        let manager = SGPushNotificationManager(defaults: makeDefaults())
        let first = manager.handleNotificationResponse(userInfo: [
            "sg_type": "facebook_message", "page_id": "page1",
            "sender_psid": "psid1", "message_id": "m1", "kind": "message",
        ], connectedPageID: "page1")
        let second = manager.handleNotificationResponse(userInfo: [
            "sg_type": "facebook_message", "page_id": "page1",
            "sender_psid": "psid2", "message_id": "m2", "kind": "message",
        ], connectedPageID: "page1")
        XCTAssertNotNil(first)
        XCTAssertNotNil(second)
        // Xử lý xong route đầu không được xoá pending của route mới.
        XCTAssertFalse(manager.consumePendingRoute(matching: first!))
        XCTAssertEqual(manager.pendingRoute(), second)
        XCTAssertTrue(manager.consumePendingRoute(matching: second!))
        XCTAssertNil(manager.pendingRoute())
        // Tiêu thụ lần hai không còn gì (không mở đúp từ pending).
        XCTAssertNil(manager.consumePendingRoute())
    }

    func testRouteFreshnessAndLegacyRouteExpired() {
        let now = Date(timeIntervalSince1970: 10_000)
        var fresh = route(.zalo, account: "nick1", remote: "uid1")
        fresh.createdAt = now.addingTimeInterval(-120)
        XCTAssertTrue(fresh.isFresh(now: now))
        fresh.createdAt = now.addingTimeInterval(-601)
        XCTAssertFalse(fresh.isFresh(now: now))
        fresh.createdAt = nil
        XCTAssertFalse(fresh.isFresh(now: now))
    }

    func testInstallHandlerTokenRemovalDoesNotClearNewerHandler() {
        let manager = SGPushNotificationManager(defaults: makeDefaults())
        var opened: [String] = []
        let oldToken = manager.installOnOpenConversation { _ in
            opened.append("old")
        }
        _ = manager.installOnOpenConversation { _ in opened.append("new") }
        // Integration cũ gỡ bằng token của nó: handler mới phải còn.
        manager.removeOnOpenConversation(token: oldToken)
        _ = manager.handleNotificationResponse(userInfo: [
            "sg_type": "automation_handoff", "platform": "zalo",
            "account_id": " nick1 ", "conversation_id": " uid1 ",
            "message_id": "m1",
        ], connectedPageID: nil)
        XCTAssertEqual(opened, ["new"])
        // Handoff được cắt khoảng trắng thừa ở định danh.
        XCTAssertEqual(manager.pendingRoute()?.conversation.account.localAccountID, "nick1")
        XCTAssertEqual(manager.pendingRoute()?.conversation.remoteConversationID, "uid1")
        XCTAssertNotNil(manager.pendingRoute()?.createdAt)
    }
}
