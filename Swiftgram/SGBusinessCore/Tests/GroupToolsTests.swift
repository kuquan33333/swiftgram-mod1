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
        ]
        let plan = SGGroupInvitePlanner.plan(members: members, consentGrantedCustomerIDs: [a, b], dailyCap: 10, invitedToday: 9)
        XCTAssertEqual(plan.eligible.map(\.remoteUserID), ["1"])
        XCTAssertEqual(plan.skippedAlreadyMember, 1)
        XCTAssertEqual(plan.skippedNoConsent, 2)
    }
    func testLinkValidationAndCapabilities() {
        XCTAssertNotNil(SGGroupInvitePlanner.validatedGroupLink("https://zalo.me/g/abc", platform: .zalo))
        XCTAssertNil(SGGroupInvitePlanner.validatedGroupLink("https://evil.example/g/abc", platform: .zalo))
        XCTAssertFalse(SGGroupCapabilities.forPlatform(.facebookPage).inviteMembers)
    }
}
