import XCTest
@testable import SGBusinessCore

final class CampaignCRMTests: XCTestCase {
    private let account = SGAccountKey(platform: .zalo, localAccountID: "shop-01")

    func testOrderTotal() {
        let order = SGOrder(
            customerID: UUID(),
            items: [SGOrderItem(productID: "a", name: "Áo", unitPriceVND: 250_000, quantity: 2)],
            shippingVND: 25_000,
            discountVND: 50_000,
            createdAt: Date()
        )
        XCTAssertEqual(order.totalVND, 475_000)
    }

    func testVietQRStructureAndCRC() {
        let payload = SGVietQR.payload(bankBIN: "970422", accountNumber: "0123456789", amountVND: 475_000, note: "DH123")
        XCTAssertTrue(payload.hasPrefix("000201010212"))
        XCTAssertTrue(payload.contains("A000000727"))
        XCTAssertTrue(payload.contains("5406475000"))
        let body = String(payload.dropLast(4))
        XCTAssertEqual(String(payload.suffix(4)), String(format: "%04X", SGVietQR.crc16(body)))
    }

    func testScoringBounds() {
        XCTAssertLessThanOrEqual(SGCustomerScoring.score(purchaseCount: 99, totalSpentVND: 999_000_000, daysSinceLastContact: 0, hasOpenOrder: true), 100)
        XCTAssertGreaterThanOrEqual(SGCustomerScoring.score(purchaseCount: 0, totalSpentVND: 0, daysSinceLastContact: 999, hasOpenOrder: false), 0)
    }

    func testCampaignPlannerConsentCapDedupe() {
        let now = Date(timeIntervalSince1970: 100_000)
        let campaign = SGCampaign(name: "T12", template: "Chào {ten}", account: account, dailyCap: 2, spacingSeconds: 30)
        let customers = (0..<5).map {
            SGCustomer(displayName: "Khách \($0)", identities: [
                SGCustomerIdentity(platform: .zalo, remoteUserID: "u\($0)", account: account)
            ])
        }
        var optedOut = SGCustomer(displayName: "Opt")
        optedOut.optedOut = true
        let records = customers.map {
            SGConsentRecord(customerID: $0.id, purpose: .campaign, granted: true, updatedAt: now)
        }
        let plan = SGCampaignPlanner.plan(
            campaign: campaign,
            customers: customers + customers + [optedOut],
            consentRecords: records,
            alreadySentToday: 0,
            now: now
        )
        XCTAssertEqual(plan.jobs.count, 2)
        XCTAssertEqual(plan.skippedOverCap, 3)
        XCTAssertEqual(plan.skippedOptedOut, 1)
        XCTAssertEqual(plan.jobs[1].notBefore.timeIntervalSince(now), 30)
        XCTAssertEqual(campaign.render(customerName: "Lan"), "Chào Lan")
    }

    func testCoordinatorDedupeAndKillSwitch() {
        let now = Date(timeIntervalSince1970: 100_000)
        let coordinator = SGBusinessCoordinator(flags: SGFeatureFlags(automation: true, aiAutoReply: true, zalo: true))
        coordinator.store.upsertAccount(SGBusinessAccount(key: account, displayName: "Shop"))
        let conversation = SGConversationKey(account: account, remoteConversationID: "u1")
        let event = SGInboundEvent(
            message: SGMessageKey(conversation: conversation, remoteMessageID: "m1"),
            senderID: "u1", text: "hi", receivedAt: now
        )
        let summary = SGConversationSummary(key: conversation, title: "U1", lastMessageAt: now, unreadCount: 1)
        XCTAssertEqual(coordinator.handleInbound(event: event, summary: summary, customer: nil, now: now), .aiReply)
        XCTAssertEqual(coordinator.handleInbound(event: event, summary: summary, customer: nil, now: now), .ignore(reason: "duplicate"))
        XCTAssertTrue(coordinator.enqueueReply(account: account, conversation: conversation, idempotencyKey: "r1", priority: .customerWaiting, now: now))
        coordinator.flags.killSwitch = true
        XCTAssertFalse(coordinator.enqueueReply(account: account, conversation: conversation, idempotencyKey: "r2", priority: .customerWaiting, now: now))
    }

    /// Restart app (coordinator mới, cùng safety store): dedupe, trần gửi
    /// và takeover đều không được reset.
    func testCoordinatorSafetyStateSurvivesRestart() {
        let now = Date()
        let safety = SGInMemorySafetyStateStore()
        let store = SGInMemoryBusinessStore()
        store.upsertAccount(SGBusinessAccount(key: account, displayName: "Shop"))
        let flags = SGFeatureFlags(automation: true, aiAutoReply: true, zalo: true)
        let conversation = SGConversationKey(account: account, remoteConversationID: "u1")
        let event = SGInboundEvent(
            message: SGMessageKey(conversation: conversation, remoteMessageID: "m1"),
            senderID: "u1", text: "hi", receivedAt: now
        )
        let summary = SGConversationSummary(key: conversation, title: "U1", lastMessageAt: now, unreadCount: 1)

        let first = SGBusinessCoordinator(flags: flags, store: store, safetyStore: safety)
        XCTAssertEqual(first.handleInbound(event: event, summary: summary, customer: nil, now: now), .aiReply)
        // Chạm trần mặc định 6/phút.
        for i in 0..<6 {
            XCTAssertTrue(first.enqueueReply(
                account: account, conversation: conversation,
                idempotencyKey: "r\(i)", priority: .automation, now: now))
        }
        XCTAssertFalse(first.enqueueReply(
            account: account, conversation: conversation,
            idempotencyKey: "r6", priority: .automation, now: now))
        first.recordManualReply(conversation: conversation, at: now)

        // "Restart": coordinator mới hoàn toàn, chỉ dùng chung safety store.
        let restarted = SGBusinessCoordinator(flags: flags, store: store, safetyStore: safety)
        XCTAssertEqual(
            restarted.handleInbound(event: event, summary: summary, customer: nil, now: now),
            .ignore(reason: "duplicate"))
        XCTAssertFalse(restarted.enqueueReply(
            account: account, conversation: conversation,
            idempotencyKey: "r7", priority: .automation, now: now))
        XCTAssertEqual(restarted.lastManualReplyAt(for: conversation), now)
        // Tin mới trong cooldown takeover vẫn bị AI bỏ qua sau restart.
        let event2 = SGInboundEvent(
            message: SGMessageKey(conversation: conversation, remoteMessageID: "m2"),
            senderID: "u1", text: "giá sao?", receivedAt: now.addingTimeInterval(60)
        )
        XCTAssertEqual(
            restarted.handleInbound(
                event: event2, summary: summary, customer: nil,
                now: now.addingTimeInterval(60)),
            .ignore(reason: "manual-takeover"))
    }
}

extension CampaignCRMTests {
    /// Thiếu identity khớp nick thì bỏ qua; hai hồ sơ cùng người/nick dedupe.
    func testCampaignPlannerSkipsMissingIdentityAndDedupesRecipient() {
        let now = Date(timeIntervalSince1970: 100_000)
        let campaign = SGCampaign(name: "T", template: "Chào {ten}", account: account, dailyCap: 50)
        let noIdentity = SGCustomer(displayName: "Không identity")
        let wrongAccount = SGCustomer(displayName: "Sai nick", identities: [
            SGCustomerIdentity(platform: .zalo, remoteUserID: "u9",
                               account: SGAccountKey(platform: .zalo, localAccountID: "nick-khac"))
        ])
        let first = SGCustomer(displayName: "Lan", identities: [
            SGCustomerIdentity(platform: .zalo, remoteUserID: "u1", account: account)])
        let duplicate = SGCustomer(displayName: "Lan 2", identities: [
            SGCustomerIdentity(platform: .zalo, remoteUserID: "u1", account: account)])
        let all = [noIdentity, wrongAccount, first, duplicate]
        let records = all.map {
            SGConsentRecord(customerID: $0.id, purpose: .campaign, granted: true, updatedAt: now)
        }
        let plan = SGCampaignPlanner.plan(
            campaign: campaign, customers: all, consentRecords: records,
            alreadySentToday: 0, now: now)
        XCTAssertEqual(plan.jobs.count, 1)
        XCTAssertEqual(plan.jobs.first?.payload?.recipientID, "u1")
        XCTAssertEqual(plan.skippedNoIdentity, 2)
        XCTAssertEqual(plan.skippedDuplicate, 1)
    }

    /// Enqueue kiểm tra lại: opt-out/kill switch/proxy/consent đổi sau khi
    /// lập kế hoạch đều chặn job.
    func testEnqueueCampaignPlanRechecksSafety() {
        let now = Date()
        let flags = SGFeatureFlags(campaigns: true, zalo: true)
        let coordinator = SGBusinessCoordinator(flags: flags)
        coordinator.store.upsertAccount(SGBusinessAccount(key: account, displayName: "Shop"))
        var customer = SGCustomer(displayName: "Lan", identities: [
            SGCustomerIdentity(platform: .zalo, remoteUserID: "u1", account: account)])
        coordinator.store.upsertCustomer(customer)
        let campaign = SGCampaign(name: "T", template: "Chào {ten}", account: account)
        let records = [SGConsentRecord(customerID: customer.id, purpose: .campaign, granted: true, updatedAt: now)]
        let plan = SGCampaignPlanner.plan(
            campaign: campaign, customers: [customer], consentRecords: records,
            alreadySentToday: 0, now: now)
        XCTAssertEqual(plan.jobs.count, 1)

        // Proxy lỗi: chặn.
        XCTAssertEqual(coordinator.enqueueCampaignPlan(
            plan, consentRecords: records, proxyGate: { _ in false }, now: now), 0)
        // Mất consent: chặn.
        XCTAssertEqual(coordinator.enqueueCampaignPlan(
            plan, consentRecords: [], proxyGate: { _ in true }, now: now), 0)
        // Opt-out sau khi lập kế hoạch: chặn.
        customer.optedOut = true
        coordinator.store.upsertCustomer(customer)
        XCTAssertEqual(coordinator.enqueueCampaignPlan(
            plan, consentRecords: records, proxyGate: { _ in true }, now: now), 0)
        // Khôi phục đủ điều kiện: xếp được đúng 1, xếp lại không trùng.
        customer.optedOut = false
        coordinator.store.upsertCustomer(customer)
        XCTAssertEqual(coordinator.enqueueCampaignPlan(
            plan, consentRecords: records, proxyGate: { _ in true }, now: now), 1)
        XCTAssertEqual(coordinator.enqueueCampaignPlan(
            plan, consentRecords: records, proxyGate: { _ in true }, now: now), 0)
        // Kill switch: chặn campaign mới.
        coordinator.flags.killSwitch = true
        let campaign2 = SGCampaign(name: "T2", template: "Chào {ten}", account: account)
        let plan2 = SGCampaignPlanner.plan(
            campaign: campaign2, customers: [customer], consentRecords: records,
            alreadySentToday: 0, now: now)
        XCTAssertEqual(coordinator.enqueueCampaignPlan(
            plan2, consentRecords: records, proxyGate: { _ in true }, now: now), 0)
    }

    /// Restore không làm sống lại opt-out, không tắt kill switch đang bật.
    func testBackupMergeKeepsOptOutAndKillSwitch() {
        let customer = SGCustomer(displayName: "Lan", optedOut: false)
        var current = customer
        current.optedOut = true
        let backup = SGBusinessBackup(
            exportedAt: Date(), accounts: [], customers: [customer],
            flags: SGFeatureFlags(killSwitch: false, automation: true, campaigns: true))
        let merged = backup.mergedSafely(
            currentAccounts: [], currentCustomers: [current],
            currentFlags: SGFeatureFlags(killSwitch: true, automation: true, campaigns: false))
        XCTAssertTrue(merged.customers[0].optedOut)
        XCTAssertTrue(merged.flags.killSwitch)
        XCTAssertFalse(merged.flags.campaigns)
    }
}

extension CampaignCRMTests {
    func testCoordinatorConcurrentAccess() {
        let now = Date(timeIntervalSince1970: 200_000)
        let coordinator = SGBusinessCoordinator(
            flags: SGFeatureFlags(automation: true, aiAutoReply: true, zalo: true))
        coordinator.store.upsertAccount(SGBusinessAccount(key: account, displayName: "Shop"))
        let conversation = SGConversationKey(account: account, remoteConversationID: "u-concurrent")
        DispatchQueue.concurrentPerform(iterations: 100) { index in
            let event = SGInboundEvent(
                message: SGMessageKey(conversation: conversation, remoteMessageID: "m\(index)"),
                senderID: "u", text: "hi", receivedAt: now)
            let summary = SGConversationSummary(key: conversation, title: "U", lastMessageAt: now)
            _ = coordinator.handleInbound(event: event, summary: summary, customer: nil, now: now)
            _ = coordinator.flags
            coordinator.recordManualReply(conversation: conversation, at: now)
            _ = coordinator.auditTrail
        }
        XCTAssertEqual(coordinator.auditTrail.count, 100)
        XCTAssertEqual(coordinator.lastManualReplyAt(for: conversation), now)
    }
}
