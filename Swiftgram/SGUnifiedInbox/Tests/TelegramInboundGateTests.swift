import XCTest
import SGBusinessCore
@testable import SGUnifiedInbox

final class TelegramInboundGateTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func message(
        peerID: Int64 = 123,
        kind: SGConversationKind = .direct,
        namespace: Int32 = 0,
        id: Int32,
        at offset: TimeInterval = 0,
        text: String = "Giá bao nhiêu ạ?",
        incoming: Bool = true,
        authorIsBot: Bool = false,
        authorIsService: Bool = false,
        authorIsSelf: Bool = false,
        serviceMedia: Bool = false,
        contentMedia: Bool = false,
        threadID: Int64? = nil,
        secret: Bool = false,
        saved: Bool = false,
        muted: Bool = false
    ) -> SGTelegramMessageSnapshot {
        SGTelegramMessageSnapshot(
            accountID: "acc-1",
            peerID: peerID,
            kind: kind,
            title: "Khách",
            isMuted: muted,
            unreadCount: 1,
            messageNamespace: namespace,
            messageID: id,
            timestamp: Int32(t0.timeIntervalSince1970 + offset),
            text: text,
            isIncoming: incoming,
            authorPeerID: authorIsSelf ? 999 : peerID,
            authorName: "Khách",
            authorIsBot: authorIsBot,
            authorIsService: authorIsService,
            authorIsSelf: authorIsSelf,
            hasServiceMedia: serviceMedia,
            hasContentMedia: contentMedia,
            threadID: threadID,
            isSecretChat: secret,
            isSavedMessages: saved)
    }

    private func baselinedGate(
        _ baseline: [SGTelegramMessageSnapshot] = []
    ) -> SGTelegramInboundGate {
        var gate = SGTelegramInboundGate()
        XCTAssertTrue(gate.process(
            source: .root, snapshots: baseline, now: t0).isEmpty)
        XCTAssertTrue(gate.process(
            source: .archive, snapshots: [], now: t0).isEmpty)
        return gate
    }

    func testFirstEmissionIsBaselineAndNeverReplaysHistory() {
        var gate = SGTelegramInboundGate()
        let history = [
            message(id: 10, at: -60),
            message(peerID: 456, id: 11, at: -30),
        ]
        XCTAssertTrue(gate.process(
            source: .root, snapshots: history, now: t0).isEmpty)
        // Phát lại y hệt sau baseline: không ứng viên.
        XCTAssertTrue(gate.process(
            source: .root, snapshots: history,
            now: t0.addingTimeInterval(5)).isEmpty)
        // Tin thật mới sau baseline mới qua.
        let fresh = gate.process(
            source: .root,
            snapshots: [message(id: 12, at: 10)],
            now: t0.addingTimeInterval(10))
        XCTAssertEqual(fresh.map(\.classification), [.incomingText])
        XCTAssertEqual(fresh.first?.snapshot.remoteMessageID, "0_12")
    }

    func testLoadingEmissionDoesNotLockBaseline() {
        var gate = SGTelegramInboundGate()
        XCTAssertTrue(gate.process(
            source: .root, snapshots: [], isLoading: true, now: t0).isEmpty)
        XCTAssertFalse(gate.isBaselined)
        // Lần phát đầy đủ kế tiếp vẫn là baseline, không replay tin
        // mới vài phút trước lúc mở app.
        XCTAssertTrue(gate.process(
            source: .root,
            snapshots: [message(id: 10, at: -120)],
            now: t0).isEmpty)
        XCTAssertTrue(gate.isBaselined)
    }

    func testArchiveBaselineIsSeparateAndMutedChatStillArrives() {
        var gate = SGTelegramInboundGate()
        _ = gate.process(source: .root, snapshots: [], now: t0)
        // Hội thoại lưu trữ có sẵn lúc gắn listener: baseline riêng.
        XCTAssertTrue(gate.process(
            source: .archive,
            snapshots: [message(peerID: 777, id: 20, at: -60, muted: true)],
            now: t0).isEmpty)
        // Tin mới trong hội thoại đã lưu trữ + mute vẫn tới automation
        // (đường notificationMessages của engine sẽ loại tin này).
        let fresh = gate.process(
            source: .archive,
            snapshots: [message(peerID: 777, id: 21, at: 5, muted: true)],
            now: t0.addingTimeInterval(5))
        XCTAssertEqual(fresh.count, 1)
        XCTAssertTrue(fresh[0].snapshot.isMuted)
    }

    func testDedupeEditAndDeletedTopResurfacing() {
        var gate = baselinedGate([message(id: 10, at: -60)])
        let first = gate.process(
            source: .root, snapshots: [message(id: 11, at: 0)], now: t0)
        XCTAssertEqual(first.count, 1)
        // Phát lại + bản sửa cùng id: không xử lý lại.
        XCTAssertTrue(gate.process(
            source: .root,
            snapshots: [message(id: 11, at: 0, text: "Giá bao nhiêu ạ? (sửa)")],
            now: t0.addingTimeInterval(3)).isEmpty)
        // Tin đỉnh bị xoá, tin cũ id 10 nổi lên: watermark chặn replay.
        XCTAssertTrue(gate.process(
            source: .root,
            snapshots: [message(id: 10, at: -60)],
            now: t0.addingTimeInterval(6)).isEmpty)
    }

    func testOnlyFreshPureTextIncomingPasses() {
        var gate = baselinedGate()
        let cases: [SGTelegramMessageSnapshot] = [
            message(id: 1, at: -11 * 60),                    // quá cũ
            message(id: 2, at: 6 * 60),                      // tương lai lệch
            message(id: 3, at: 0, text: "   "),              // rỗng
            message(id: 4, at: 0, contentMedia: true),       // ảnh + caption
            message(id: 5, at: 0, serviceMedia: true),       // tin hệ thống
            message(id: 6, at: 0, secret: true),             // secret chat
            message(id: 7, at: 0, saved: true),              // Tin đã lưu
            message(peerID: -1001, kind: .channel, id: 8, at: 0),
            message(peerID: -1002, kind: .group, id: 9, at: 0, threadID: 42),
            message(namespace: 3, id: 10, at: 0),            // scheduled
        ]
        for snapshot in cases {
            XCTAssertTrue(
                gate.process(
                    source: .root, snapshots: [snapshot], now: t0).isEmpty,
                "id \(snapshot.messageID) phải bị lọc")
        }
        // Tin chữ chứa link (webpage preview không tính content media
        // ở tầng map) và tin nhóm luồng chính vẫn qua; AI nhóm do
        // executor chặn, cổng không chặn keyword/handoff.
        let ok = gate.process(
            source: .root,
            snapshots: [
                message(id: 11, at: 1, text: "Xem https://example.com giá?"),
                message(peerID: -1002, kind: .group, id: 12, at: 2),
            ],
            now: t0.addingTimeInterval(2))
        XCTAssertEqual(ok.count, 2)
        XCTAssertEqual(ok.last?.snapshot.kind, .group)
    }

    func testBotAndServiceFlagsAreCarriedForCoordinator() {
        var gate = baselinedGate()
        let result = gate.process(
            source: .root,
            snapshots: [
                message(peerID: 555, id: 1, at: 0, authorIsBot: true),
                message(peerID: 777000, id: 2, at: 1, authorIsService: true),
            ],
            now: t0.addingTimeInterval(1))
        // Cổng không tự quyết: coordinator/executor bỏ qua self-bot-
        // system kèm nhật ký, giống Zalo/Facebook.
        XCTAssertEqual(result.count, 2)
        XCTAssertTrue(result[0].snapshot.authorIsBot)
        XCTAssertTrue(result[1].snapshot.authorIsService)
    }

    func testSelfLocalThenCloudEchoPairEmitsOnce() {
        var gate = baselinedGate([message(id: 10, at: -60)])
        let local = gate.process(
            source: .root,
            snapshots: [message(
                namespace: 1, id: -5, at: 0, text: "Dạ shop gửi giá ạ",
                incoming: false, authorIsSelf: true)],
            now: t0)
        XCTAssertEqual(local.map(\.classification), [.selfText])
        // Bản cloud của cùng lần gửi: không phát lần hai, tránh echo
        // bị coi là người thật gửi tay sau khi vân tay đã tiêu thụ.
        XCTAssertTrue(gate.process(
            source: .root,
            snapshots: [message(
                id: 11, at: 1, text: "Dạ shop gửi giá ạ",
                incoming: false, authorIsSelf: true)],
            now: t0.addingTimeInterval(1)).isEmpty)
        // Tin khách cùng giây sau tin local vẫn qua (watermark không
        // bị namespace local chặn).
        let customer = gate.process(
            source: .root,
            snapshots: [message(id: 12, at: 1)],
            now: t0.addingTimeInterval(1))
        XCTAssertEqual(customer.map(\.classification), [.incomingText])
        // Người thật gửi tay nội dung khác: phát để ghi takeover.
        let manual = gate.process(
            source: .root,
            snapshots: [message(
                id: 13, at: 5, text: "Để anh kiểm tra kho đã",
                incoming: false, authorIsSelf: true)],
            now: t0.addingTimeInterval(5))
        XCTAssertEqual(manual.map(\.classification), [.selfText])
    }

    func testSelfFromAnotherDeviceAndStaleSelf() {
        var gate = baselinedGate()
        let manual = gate.process(
            source: .root,
            snapshots: [message(
                id: 20, at: 0, text: "Anh trả lời từ máy tính",
                incoming: false, authorIsSelf: true)],
            now: t0)
        XCTAssertEqual(manual.map(\.classification), [.selfText])
        // Tin gửi tay cũ đồng bộ muộn không ghi takeover ở hiện tại.
        XCTAssertTrue(gate.process(
            source: .root,
            snapshots: [message(
                peerID: 456, id: 21, at: -30 * 60, text: "Tin cũ",
                incoming: false, authorIsSelf: true)],
            now: t0).isEmpty)
    }

    func testNewCustomerChatAfterBaselinePasses() {
        var gate = baselinedGate([message(id: 10, at: -60)])
        let fresh = gate.process(
            source: .root,
            snapshots: [message(peerID: 98765, id: 1, at: 0)],
            now: t0)
        XCTAssertEqual(fresh.count, 1)
        XCTAssertEqual(fresh[0].snapshot.peerID, 98765)
    }
}
