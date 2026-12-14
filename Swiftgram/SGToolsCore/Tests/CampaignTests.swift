import Foundation
import XCTest
@testable import SGToolsCore

final class CampaignTests: XCTestCase {
    func testConsentRecheckAndJob() throws {
        var granted = CRMCustomer(accountID: 1, name: "An")
        granted.peerID = 100
        granted.consent["promo"] = CRMConsent(status: .granted, evidence: "form")
        var revoked = CRMCustomer(accountID: 1, name: "Binh")
        revoked.peerID = 101
        revoked.consent["promo"] = CRMConsent(status: .revoked, evidence: "opt-out")
        var noPeer = CRMCustomer(accountID: 1, name: "Cuong")
        noPeer.consent["promo"] = CRMConsent(status: .granted, evidence: "form")
        let campaign = Campaign(accountID: 1, name: "Tet", purpose: "promo",
                                template: "Chao {name}", customerIDs: [granted.id, revoked.id, noPeer.id, UUID()])
        let eligibility = campaign.eligibility(customers: [granted, revoked, noPeer])
        XCTAssertEqual(eligibility.eligible.map(\.id), [granted.id])
        XCTAssertEqual(eligibility.skippedNoConsent, 1)
        XCTAssertEqual(eligibility.skippedNoPeer, 1)
        XCTAssertEqual(eligibility.skippedMissing, 1)
        XCTAssertEqual(campaign.rendered(for: granted), "Chao An")
        let job = try campaign.makeJob(customers: [granted, revoked, noPeer])
        XCTAssertEqual(job.items.count, 1)
        let row = TaskCenterRow.from(job: job)
        XCTAssertEqual(row.itemSummary, "0/1")
        XCTAssertTrue(row.canCancel)
        let analytics = AnalyticsSummary.from(jobs: [job])
        XCTAssertEqual(analytics.items, 1)
        XCTAssertNil(analytics.successRateKnown)
        XCTAssertTrue(analytics.csv().contains("unknown,0"))
        XCTAssertEqual(ReplyRate(sent: 10, replied: 3).rate, 0.3)
    }
}
