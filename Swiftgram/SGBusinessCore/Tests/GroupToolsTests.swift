import XCTest
@testable import SGBusinessCore

final class GroupToolsTests: XCTestCase {
    func testInvitePlannerSafety() {
        let a = UUID(), b = UUID(), c = UUID()
        let members = [
            SGGroupMember(remoteUserID: "1", displayName: "A", customerID: a),
            SGGroupMember(remoteUserID: "1", displayName: "A trùng", customerID: a),
            SGGroupMember(remoteUserID: "2", displayName: "B", isAlreadyMemberOfTarget: true, customerID: b),
            SGGroupMember(remoteUserID: "3", displayName: "C", customerID: c),
            SGGroupMember(remoteUserID: "4", displayName: "D"),
            SGGroupMember(remoteUserID: "  ", displayName: "Rỗng", customerID: a),
        ]
        let plan = SGGroupInvitePlanner.plan(members: members, consentGrantedCustomerIDs: [a, b], dailyCap: 10, invitedToday: 9)
        XCTAssertEqual(plan.eligible.map(\.remoteUserID), ["1"])
        XCTAssertEqual(plan.skippedAlreadyMember, 1)
        XCTAssertEqual(plan.skippedNoConsent, 2)
        XCTAssertEqual(plan.skippedDuplicate, 1)
        XCTAssertEqual(plan.skippedInvalid, 1)
    }

    func testInvitePlannerHardCapAndOverCap() {
        let ids = (0..<60).map { _ in UUID() }
        let members = ids.enumerated().map {
            SGGroupMember(remoteUserID: "\($0.offset)", displayName: "M\($0.offset)", customerID: $0.element)
        }
        // UI đặt trần 1000 vẫn bị kẹp cứng 50; đã mời 48 hôm nay còn 2.
        let plan = SGGroupInvitePlanner.plan(
            members: members, consentGrantedCustomerIDs: Set(ids), dailyCap: 1000, invitedToday: 48)
        XCTAssertEqual(plan.eligible.count, 2)
        XCTAssertEqual(plan.skippedOverDailyCap, 58)
        // Trần âm/đã vượt trần: không mời ai.
        let none = SGGroupInvitePlanner.plan(
            members: members, consentGrantedCustomerIDs: Set(ids), dailyCap: -5, invitedToday: 0)
        XCTAssertTrue(none.eligible.isEmpty)
    }

    func testLinkValidationAndCapabilities() {
        XCTAssertNotNil(SGGroupInvitePlanner.validatedGroupLink("https://zalo.me/g/abc", platform: .zalo))
        XCTAssertNotNil(SGGroupInvitePlanner.validatedGroupLink("https://chat.zalo.me/g/abc", platform: .zalo))
        XCTAssertNil(SGGroupInvitePlanner.validatedGroupLink("https://evil.example/g/abc", platform: .zalo))
        // Miền giả mạo dạng hậu tố phải bị loại.
        XCTAssertNil(SGGroupInvitePlanner.validatedGroupLink("https://evilzalo.me/g/abc", platform: .zalo))
        XCTAssertNil(SGGroupInvitePlanner.validatedGroupLink("https://zalo.me.evil.example/g/abc", platform: .zalo))
        XCTAssertNil(SGGroupInvitePlanner.validatedGroupLink("http://zalo.me/g/abc", platform: .zalo))
        XCTAssertNil(SGGroupInvitePlanner.validatedGroupLink("https://zalo.me/", platform: .zalo))
        XCTAssertNil(SGGroupInvitePlanner.validatedGroupLink("https://user@zalo.me/g/abc", platform: .zalo))
        XCTAssertNotNil(SGGroupInvitePlanner.validatedGroupLink("https://t.me/+abc", platform: .telegram))
        XCTAssertNil(SGGroupInvitePlanner.validatedGroupLink("https://evilt.me/+abc", platform: .telegram))
        XCTAssertNil(SGGroupInvitePlanner.validatedGroupLink("https://t.me/+abc", platform: .zalo))
        XCTAssertFalse(SGGroupCapabilities.forPlatform(.facebookPage).inviteMembers)
        XCTAssertTrue(SGGroupCapabilities.forPlatform(.zalo).transportImplemented)
        // Telegram đã có transport engine gốc (doc 23); Fanpage thì không.
        XCTAssertTrue(SGGroupCapabilities.forPlatform(.telegram).transportImplemented)
        XCTAssertFalse(SGGroupCapabilities.forPlatform(.facebookPage).transportImplemented)
    }

    func testConsentGrantedUsesGroupInvitePurposeOnly() {
        let account = SGAccountKey(platform: .zalo, localAccountID: "shop1")
        let invited = SGCustomer(displayName: "Đồng ý mời")
        let campaignOnly = SGCustomer(displayName: "Chỉ đồng ý chiến dịch")
        let revoked = SGCustomer(displayName: "Đã thu hồi")
        let now = Date()
        let records = [
            SGConsentRecord(customerID: invited.id, purpose: .groupInvite, granted: true,
                            updatedAt: now, account: account),
            SGConsentRecord(customerID: campaignOnly.id, purpose: .campaign, granted: true,
                            updatedAt: now, account: account),
            SGConsentRecord(customerID: revoked.id, purpose: .groupInvite, granted: true,
                            updatedAt: now, account: account),
            SGConsentRecord(customerID: revoked.id, purpose: .groupInvite, granted: false,
                            updatedAt: now.addingTimeInterval(60)),
        ]
        let granted = SGGroupInvitePlanner.consentGrantedCustomerIDs(
            customers: [invited, campaignOnly, revoked], records: records, account: account)
        XCTAssertEqual(granted, [invited.id])
    }

    // MARK: - Runner

    private final class FakeTransport: SGGroupTransport, @unchecked Sendable {
        var outcomes: [String: Result<SGGroupInviteOutcome, SGGroupTransportError>] = [:]
        private(set) var invited: [String] = []
        private let lock = NSLock()
        func scanJoinedGroups() async throws -> [SGGroupSummary] { [] }
        func scanMembersByLink(_ link: URL) async throws -> SGGroupScanResult {
            throw SGGroupTransportError.notConnected
        }
        func scanGroupMembers(groupID: String) async throws -> SGGroupScanResult {
            throw SGGroupTransportError.notConnected
        }
        private func record(_ memberIDs: [String]) {
            lock.lock(); invited.append(contentsOf: memberIDs); lock.unlock()
        }
        func invite(memberIDs: [String], toGroupID groupID: String) async throws -> SGGroupInviteOutcome {
            record(memberIDs)
            let id = memberIDs.first ?? ""
            switch outcomes[id] {
            case .success(let outcome): return outcome
            case .failure(let error): throw error
            case nil: return SGGroupInviteOutcome(invitedMemberIDs: memberIDs, failedMemberIDs: [])
            }
        }
    }

    private func makePlan(_ ids: [String]) -> SGGroupInvitePlan {
        let customers = ids.map { _ in UUID() }
        let members = zip(ids, customers).map {
            SGGroupMember(remoteUserID: $0.0, displayName: $0.0, customerID: $0.1)
        }
        return SGGroupInvitePlanner.plan(
            members: members, consentGrantedCustomerIDs: Set(customers),
            dailyCap: 10, invitedToday: 0)
    }

    func testRunnerInvitesSequentiallyWithSpacing() async {
        let transport = FakeTransport()
        let sleeps = SleepRecorder()
        let report = await SGGroupInviteRunner.run(
            plan: makePlan(["1", "2", "3"]), targetGroupID: "g1", transport: transport,
            spacingSeconds: 5, sleep: { await sleeps.record($0) }, isCancelled: { false })
        XCTAssertEqual(report.invitedMemberIDs, ["1", "2", "3"])
        XCTAssertNil(report.stoppedReason)
        XCTAssertEqual(report.targetGroupID, "g1")
        XCTAssertEqual(transport.invited, ["1", "2", "3"])
        let recorded = await sleeps.values
        XCTAssertEqual(recorded, [5, 5])
    }

    func testRunnerStopsOnAmbiguousAndDoesNotRetry() async {
        let transport = FakeTransport()
        transport.outcomes["2"] = .failure(.ambiguous("network"))
        let report = await SGGroupInviteRunner.run(
            plan: makePlan(["1", "2", "3"]), targetGroupID: "g1", transport: transport,
            spacingSeconds: 0, sleep: { _ in }, isCancelled: { false })
        XCTAssertEqual(report.invitedMemberIDs, ["1"])
        XCTAssertEqual(report.unknownMemberIDs, ["2"])
        XCTAssertEqual(transport.invited, ["1", "2"]) // không mời tiếp người 3
    }

    func testRunnerStopsOnRejectedAndUnconfirmed() async {
        let rejected = FakeTransport()
        rejected.outcomes["1"] = .failure(.rejected("zalo-123"))
        let report = await SGGroupInviteRunner.run(
            plan: makePlan(["1", "2"]), targetGroupID: "g1", transport: rejected,
            spacingSeconds: 0, sleep: { _ in }, isCancelled: { false })
        XCTAssertEqual(report.failedMemberIDs, ["1"])
        XCTAssertEqual(rejected.invited, ["1"])

        let unconfirmed = FakeTransport()
        unconfirmed.outcomes["1"] = .success(SGGroupInviteOutcome(invitedMemberIDs: [], failedMemberIDs: []))
        let report2 = await SGGroupInviteRunner.run(
            plan: makePlan(["1", "2"]), targetGroupID: "g1", transport: unconfirmed,
            spacingSeconds: 0, sleep: { _ in }, isCancelled: { false })
        XCTAssertEqual(report2.unknownMemberIDs, ["1"])
        XCTAssertEqual(unconfirmed.invited, ["1"])
    }

    func testRunnerMissingTargetAndCancelled() async {
        let transport = FakeTransport()
        let noTarget = await SGGroupInviteRunner.run(
            plan: makePlan(["1"]), targetGroupID: "  ", transport: transport,
            spacingSeconds: 0, sleep: { _ in }, isCancelled: { false })
        XCTAssertEqual(noTarget.stoppedReason, "missing-target-group")
        XCTAssertTrue(transport.invited.isEmpty)

        let cancelled = await SGGroupInviteRunner.run(
            plan: makePlan(["1"]), targetGroupID: "g1", transport: transport,
            spacingSeconds: 0, sleep: { _ in }, isCancelled: { true })
        XCTAssertEqual(cancelled.stoppedReason, "cancelled")
        XCTAssertTrue(transport.invited.isEmpty)
    }
}

private actor SleepRecorder {
    private(set) var values: [TimeInterval] = []
    func record(_ seconds: TimeInterval) { values.append(seconds) }
}
