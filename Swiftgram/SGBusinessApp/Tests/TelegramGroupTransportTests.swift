import XCTest
import SGBusinessCore
@testable import SGBusinessApp

/// Mock engine Telegram: ghi lại lượt gọi, không chạm mạng/engine thật.
private final class MockTelegramGroupEngine: SGTelegramGroupEngine,
    @unchecked Sendable {
    var joined: [SGTelegramGroupSnapshot] = []
    var scan = SGTelegramGroupScanSnapshot(
        group: SGTelegramGroupSnapshot(peerID: -1001, name: "Nhóm đích"),
        members: [])
    var inviteError: SGGroupTransportError?
    private(set) var invitedMemberIDs: [Int64] = []
    private(set) var lastLink: SGTelegramGroupLink?
    private(set) var lastLimit: Int?

    func joinedGroups(accountID: String, limit: Int) async throws
        -> [SGTelegramGroupSnapshot] {
        lastLimit = limit
        return joined
    }

    func groupMembers(accountID: String, peerID: Int64, limit: Int)
        async throws -> SGTelegramGroupScanSnapshot {
        lastLimit = limit
        return scan
    }

    func groupByLink(accountID: String, link: SGTelegramGroupLink,
                     limit: Int) async throws -> SGTelegramGroupScanSnapshot {
        lastLink = link
        lastLimit = limit
        return scan
    }

    func invite(accountID: String, targetPeerID: Int64,
                memberPeerID: Int64) async throws {
        invitedMemberIDs.append(memberPeerID)
        if let inviteError { throw inviteError }
    }
}

final class TelegramGroupTransportTests: XCTestCase {
    func testParseGroupLinks() {
        XCTAssertEqual(
            SGTelegramGroupLink.parse(URL(string: "https://t.me/nhom_ban_hang")!),
            .username("nhom_ban_hang"))
        XCTAssertEqual(
            SGTelegramGroupLink.parse(
                URL(string: "https://telegram.me/nhom_ban_hang")!),
            .username("nhom_ban_hang"))
        XCTAssertEqual(
            SGTelegramGroupLink.parse(
                URL(string: "https://t.me/+AbCdEfGh12345678")!),
            .inviteHash("AbCdEfGh12345678"))
        XCTAssertEqual(
            SGTelegramGroupLink.parse(
                URL(string: "https://t.me/joinchat/AbCdEfGh12345678")!),
            .inviteHash("AbCdEfGh12345678"))
        // Link tin nhắn, đường hệ thống, miền giả mạo, http: loại.
        XCTAssertNil(SGTelegramGroupLink.parse(
            URL(string: "https://t.me/nhom_ban_hang/123")!))
        XCTAssertNil(SGTelegramGroupLink.parse(
            URL(string: "https://t.me/share/url?url=x")!))
        XCTAssertNil(SGTelegramGroupLink.parse(
            URL(string: "https://evilt.me/nhom_ban_hang")!))
        XCTAssertNil(SGTelegramGroupLink.parse(
            URL(string: "http://t.me/nhom_ban_hang")!))
        XCTAssertNil(SGTelegramGroupLink.parse(
            URL(string: "https://t.me/+ngan")!))
    }

    func testScanJoinedGroupsDedupesAndCaps() async throws {
        let engine = MockTelegramGroupEngine()
        engine.joined = (0..<600).map {
            SGTelegramGroupSnapshot(peerID: Int64(-1000 - $0), name: "Nhóm \($0)")
        } + [SGTelegramGroupSnapshot(peerID: -1000, name: "Trùng"),
             SGTelegramGroupSnapshot(peerID: 0, name: "Rỗng")]
        let transport = SGTelegramGroupTransport(
            accountID: "42", engine: engine)
        let groups = try await transport.scanJoinedGroups()
        XCTAssertEqual(engine.lastLimit, SGTelegramGroupTransport.maxJoinedGroups)
        XCTAssertEqual(groups.count, SGTelegramGroupTransport.maxJoinedGroups)
        XCTAssertEqual(groups.first?.groupID, "-1000")
    }

    func testScanByLinkCapsMembersAndKeepsInvitePreviewIDEmpty() async throws {
        let engine = MockTelegramGroupEngine()
        engine.scan = SGTelegramGroupScanSnapshot(
            group: SGTelegramGroupSnapshot(
                peerID: 0, name: "Nhóm mời", totalMember: 999),
            members: (0..<300).map {
                SGTelegramGroupMemberSnapshot(
                    peerID: Int64(5000 + $0), displayName: "TV \($0)")
            })
        let transport = SGTelegramGroupTransport(
            accountID: "42", engine: engine)
        let result = try await transport.scanMembersByLink(
            URL(string: "https://t.me/+AbCdEfGh12345678")!)
        XCTAssertEqual(engine.lastLink, .inviteHash("AbCdEfGh12345678"))
        XCTAssertEqual(engine.lastLimit, SGTelegramGroupTransport.maxMembersPerScan)
        XCTAssertEqual(result.members.count,
                       SGTelegramGroupTransport.maxMembersPerScan)
        XCTAssertEqual(result.group.groupID, "")
        XCTAssertEqual(result.group.totalMember, 999)
        XCTAssertTrue(result.group.hasMoreMember)
    }

    func testInviteStopsOnRejectedAndSkipsInvalid() async throws {
        let engine = MockTelegramGroupEngine()
        engine.inviteError = .rejected("flood-wait")
        let transport = SGTelegramGroupTransport(
            accountID: "42", engine: engine)
        let outcome = try await transport.invite(
            memberIDs: ["abc", "111", "222"], toGroupID: "-1001")
        // ID hỏng vào failed, người đầu bị từ chối thì dừng ngay,
        // người thứ hai không bị gọi engine.
        XCTAssertEqual(outcome.invitedMemberIDs, [])
        XCTAssertEqual(outcome.failedMemberIDs, ["abc", "111"])
        XCTAssertEqual(engine.invitedMemberIDs, [111])
    }

    func testInviteAmbiguousThrowsForRunner() async {
        let engine = MockTelegramGroupEngine()
        engine.inviteError = .ambiguous("engine-timeout")
        let transport = SGTelegramGroupTransport(
            accountID: "42", engine: engine)
        do {
            _ = try await transport.invite(
                memberIDs: ["111"], toGroupID: "-1001")
            XCTFail("ambiguous phải ném lên để runner ghi unknown")
        } catch let error as SGGroupTransportError {
            XCTAssertEqual(error, .ambiguous("engine-timeout"))
        } catch {
            XCTFail("sai loại lỗi: \(error)")
        }
    }

    /// Consent `.groupInvite` + trần ngày vẫn là cổng duy nhất trước
    /// transport Telegram: chưa đồng ý/vượt trần không chạm engine.
    func testRunnerWithTelegramTransportRespectsConsentAndCap() async {
        let engine = MockTelegramGroupEngine()
        let transport = SGTelegramGroupTransport(
            accountID: "42", engine: engine)
        let consented = SGCustomer(displayName: "Đã đồng ý")
        let notConsented = SGCustomer(displayName: "Chưa đồng ý")
        let members = [
            SGGroupMember(remoteUserID: "111", displayName: "A",
                          customerID: consented.id),
            SGGroupMember(remoteUserID: "222", displayName: "B",
                          customerID: notConsented.id),
            SGGroupMember(remoteUserID: "333", displayName: "C",
                          customerID: consented.id),
        ]
        let plan = SGGroupInvitePlanner.plan(
            members: members,
            consentGrantedCustomerIDs: [consented.id],
            dailyCap: 1, invitedToday: 0)
        XCTAssertEqual(plan.eligible.map(\.remoteUserID), ["111"])
        XCTAssertEqual(plan.skippedNoConsent, 1)
        XCTAssertEqual(plan.skippedOverDailyCap, 1)
        let report = await SGGroupInviteRunner.run(
            plan: plan, targetGroupID: "-1001", transport: transport,
            spacingSeconds: 0, sleep: { _ in })
        XCTAssertEqual(report.invitedMemberIDs, ["111"])
        XCTAssertEqual(engine.invitedMemberIDs, [111])
    }
}
