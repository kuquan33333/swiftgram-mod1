import XCTest
import SGBusinessCore
import SGUnifiedInbox
@testable import SGBusinessApp

final class TelegramListenerTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func candidate(
        kind: SGConversationKind = .direct,
        classification: SGTelegramInboundClassification = .incomingText,
        authorIsBot: Bool = false
    ) -> SGTelegramInboundCandidate {
        SGTelegramInboundCandidate(
            snapshot: SGTelegramMessageSnapshot(
                accountID: "acc-1",
                peerID: kind == .group ? -100123 : 123,
                kind: kind,
                title: kind == .group ? "Nhóm khách" : "Minh Hằng",
                isMuted: true,
                unreadCount: 3,
                messageNamespace: 0,
                messageID: 42,
                timestamp: Int32(t0.timeIntervalSince1970),
                text: "Giá bao nhiêu ạ?",
                isIncoming: classification == .incomingText,
                authorPeerID: classification == .selfText ? 999 : 123,
                authorName: "Minh Hằng",
                authorIsBot: authorIsBot,
                authorIsSelf: classification == .selfText),
            classification: classification)
    }

    func testEventMappingKeepsIdentityAndFlags() {
        let conversation = SGConversationKey(
            account: SGAccountKey(platform: .telegram, localAccountID: "acc-1"),
            remoteConversationID: "123")
        let event = SGBusinessApp.telegramInboundEvent(
            candidate: candidate(), conversation: conversation)
        XCTAssertEqual(event.message.remoteMessageID, "0_42")
        XCTAssertEqual(event.senderID, "123")
        XCTAssertEqual(event.receivedAt, t0)
        XCTAssertFalse(event.isFromSelf)
        XCTAssertFalse(event.isBot)

        let selfEvent = SGBusinessApp.telegramInboundEvent(
            candidate: candidate(classification: .selfText),
            conversation: conversation)
        XCTAssertTrue(selfEvent.isFromSelf)

        let botEvent = SGBusinessApp.telegramInboundEvent(
            candidate: candidate(authorIsBot: true),
            conversation: conversation)
        XCTAssertTrue(botEvent.isBot)
    }

    func testSummaryPreservesCrmFieldsAndNeedsReply() {
        let customerID = UUID()
        let conversation = SGConversationKey(
            account: SGAccountKey(platform: .telegram, localAccountID: "acc-1"),
            remoteConversationID: "-100123")
        let existing = SGConversationSummary(
            key: conversation, kind: .group, title: "Tên cũ",
            lastMessageAt: t0.addingTimeInterval(-3600),
            isPinned: true, customerID: customerID,
            tags: ["vip"], needsReply: false)
        let summary = SGBusinessApp.telegramInboundSummary(
            candidate: candidate(kind: .group),
            conversation: conversation,
            existing: existing,
            customerID: nil)
        XCTAssertEqual(summary.title, "Nhóm khách")
        XCTAssertEqual(summary.kind, .group)
        XCTAssertTrue(summary.isMuted)
        XCTAssertEqual(summary.unreadCount, 3)
        XCTAssertTrue(summary.isPinned)
        XCTAssertEqual(summary.customerID, customerID)
        XCTAssertEqual(summary.tags, ["vip"])
        XCTAssertTrue(summary.needsReply)
        XCTAssertEqual(summary.lastMessagePreview, "Giá bao nhiêu ạ?")
    }

    func testGroupRouteBlocksAIInExecutor() {
        // Route nhóm là điều kiện để executor chặn AI trong nhóm;
        // keyword vẫn chạy. Khoá hành vi này ở tầng route.
        XCTAssertTrue(
            SGAutomationRoute.telegram(isGroup: true).isGroupConversation)
        XCTAssertFalse(
            SGAutomationRoute.telegram(isGroup: false).isGroupConversation)
        XCTAssertEqual(
            SGAutomationRoute.telegram(isGroup: true).channel,
            .telegramMessage)
    }
}
