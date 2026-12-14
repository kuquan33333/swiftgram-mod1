import Foundation
import XCTest
@testable import SGToolsCore

final class GroupTests: XCTestCase {
    func testLinkParsing() {
        XCTAssertEqual(GroupLink.parse("@MyChannel"), .username("mychannel"))
        XCTAssertEqual(GroupLink.parse("https://t.me/MyChannel"), .username("mychannel"))
        XCTAssertEqual(GroupLink.parse("https://t.me/+AbCdEfGh1234"), .inviteHash("AbCdEfGh1234"))
        XCTAssertEqual(GroupLink.parse("https://t.me/joinchat/AbCdEfGh1234"), .inviteHash("AbCdEfGh1234"))
        XCTAssertEqual(GroupLink.parse("https://example.com/mychannel"), .invalid)
        XCTAssertEqual(GroupLink.parse("@ab"), .invalid)
        XCTAssertEqual(GroupLink.parse(""), .invalid)
    }
    func testPermissionsStatsAndPolicy() throws {
        var permissions = GroupPermissions()
        XCTAssertFalse(GroupAction.post.isAllowed(by: permissions))
        permissions.isAdmin = true; permissions.canPost = true
        XCTAssertTrue(GroupAction.welcome.isAllowed(by: permissions))
        XCTAssertFalse(GroupAction.moderate.isAllowed(by: permissions))
        let refs = [
            GroupRef(accountID: 1, peerID: 10, title: "G", isChannel: false, memberCount: 100, permissions: permissions),
            GroupRef(accountID: 1, peerID: 11, title: "C", isChannel: true, memberCount: nil)
        ]
        let stats = GroupAggregateStats.from(refs)
        XCTAssertEqual(stats.groups, 1); XCTAssertEqual(stats.channels, 1)
        XCTAssertEqual(stats.totalMembersKnown, 100); XCTAssertEqual(stats.unknownMemberCounts, 1)
        XCTAssertFalse(GroupInvitePolicy.canInvite(consent: nil))
        XCTAssertTrue(GroupInvitePolicy.canInvite(consent: CRMConsent(status: .granted, evidence: "yeu cau tham gia")))
        XCTAssertFalse(GroupInvitePolicy.canInvite(consent: CRMConsent(status: .revoked, evidence: "opt-out")))
        XCTAssertEqual(GroupInvitePolicy.decideJoinRequest(hasAnsweredQuestions: true, accountAgeDays: 30, isBot: false, autoApproveEnabled: true), .approve)
        XCTAssertEqual(GroupInvitePolicy.decideJoinRequest(hasAnsweredQuestions: false, accountAgeDays: 30, isBot: false, autoApproveEnabled: true), .manualReview)
        XCTAssertEqual(GroupInvitePolicy.decideJoinRequest(hasAnsweredQuestions: true, accountAgeDays: 30, isBot: true, autoApproveEnabled: true), .manualReview)
    }
    func testGroupConfigStore() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = GroupConfigStore(directory: dir, accountID: 4)
        var config = GroupConfig()
        config.welcomeEnabled = true
        config.welcomeText = "Chao {name} den voi nhom"
        try store.set(config, peerID: 99)
        XCTAssertEqual(try store.config(peerID: 99).welcomeMessage(memberName: "An"), "Chao An den voi nhom")
        XCTAssertNil(try store.config(peerID: 100).welcomeMessage(memberName: "An"))
        XCTAssertTrue(try GroupConfigStore(directory: dir, accountID: 5).config(peerID: 99).welcomeText.isEmpty)
        var bad = GroupConfig(); bad.welcomeEnabled = true
        XCTAssertThrowsError(try store.set(bad, peerID: 99))
    }
}
