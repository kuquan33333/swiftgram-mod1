import Foundation
import XCTest
@testable import SGToolsCore

final class PublishTests: XCTestCase {
    func testPlanValidationAndJob() throws {
        var permissions = GroupPermissions(); permissions.isAdmin = true; permissions.canPost = true
        let destination = PublishDestination(accountID: 1, peerID: 10, title: "Channel", permissions: permissions)
        var plan = PublishPlan(accountID: 1, draftID: UUID(), text: "Hello", destinations: [destination])
        let job = try plan.makeJob()
        XCTAssertEqual(job.items.count, 1)
        XCTAssertEqual(job.idempotencyKey, "publish-\(plan.id.uuidString)")
        plan.destinations = [destination, destination]
        XCTAssertThrowsError(try plan.validated())
        var noRights = PublishPlan(accountID: 1, draftID: UUID(), text: "Hi",
                                   destinations: [PublishDestination(accountID: 1, peerID: 11, title: "X", permissions: GroupPermissions())])
        XCTAssertThrowsError(try noRights.validated())
        noRights.destinations = [destination]
        noRights.scheduleKind = .localQueue
        XCTAssertThrowsError(try noRights.validated())
        noRights.scheduledAt = Date().addingTimeInterval(3600)
        XCTAssertEqual(try noRights.validated().scheduleNotice, "local-only")
    }
    func testStoryEligibilityAndEditPolicy() {
        var story = StoryPlan(accountID: 1)
        XCTAssertEqual(story.eligibility(isPremium: false, channelCanPostStories: false), .eligible)
        story.durationHours = 48
        XCTAssertEqual(story.eligibility(isPremium: false, channelCanPostStories: false), .needsPremium)
        story.peerID = 10
        XCTAssertEqual(story.eligibility(isPremium: true, channelCanPostStories: false), .channelNeedsBoostOrRights)
        XCTAssertTrue(PostEditPolicy.canDelete(isOwnMessage: true, permissions: GroupPermissions()))
        XCTAssertFalse(PostEditPolicy.canForward(protectedContent: true, sourceAllowsForward: true))
    }
}
