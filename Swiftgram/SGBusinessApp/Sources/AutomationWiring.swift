import Foundation
import SGBusinessCore
import SGBusinessStorage
import SGFacebookPage
import SGAIEngine

extension SGBusinessApp {
    /// Dựng executor automation với sender thật của từng kênh.
    /// Mọi reply đều đi qua job queue bền vững của Zalo/Facebook client
    /// (claim nguyên tử, retry backoff, ambiguous -> unknown), executor
    /// không gửi thẳng qua transport.
    func makeAutomationExecutor() -> SGAutomationExecutor {
        SGAutomationExecutor(
            coordinator: coordinator,
            safetyStore: sqliteStore,
            rulesProvider: { [weak self] in self?.loadRules() ?? [] },
            workingHoursProvider: { [weak self] in
                self?.loadWorkingHours() ?? SGWorkingHours(enabled: false)
            },
            aiReplyProvider: { [weak self] event, customer in
                guard let self else {
                    return .needsHuman(reason: "ai-not-configured", draft: "")
                }
                return await self.automationAIReply(event: event, customer: customer)
            },
            sender: { [weak self] request in
                guard let self else { return nil }
                let job = await self.enqueueAutomationJob(request)
                if let job {
                    self.recordChatMessage(
                        conversation: request.conversation, messageID: job.id.uuidString,
                        text: request.text, isOutgoing: true,
                        sentAt: request.now, state: .queued)
                }
                return job
            },
            handoffNotifier: { [weak self] task in
                guard let self else { return }
                _ = await self.pushNotifications.scheduleAutomationHandoffNotification(
                    task: task,
                    accountName: self.coordinator.store.account(for: task.conversation.account)?.displayName
                        ?? task.conversation.account.localAccountID)
            })
    }

    /// AI reply thật: cấu hình + khoá Keychain + catalog đã lưu.
    /// Thiếu cấu hình/khoá/model -> chuyển người thật, không bịa câu trả lời.
    func automationAIReply(
        event: SGInboundEvent, customer: SGCustomer?
    ) async -> SGAIReplyOutcome {
        guard let config = loadAIConfig(),
              !config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let keyRef = config.apiKeyRef, !keyRef.isEmpty else {
            return .needsHuman(reason: "ai-not-configured", draft: "")
        }
        let transport = SGAIHTTPTransport(apiKeyProvider: { _ in
            (try? SGBusinessKeychain().get(account: keyRef))
                .flatMap { String(data: $0, encoding: .utf8) }
        })
        let engine = SGAIEngine(config: config, catalog: loadShopCatalog())
        var context: [String] = []
        if let customer, !customer.tags.isEmpty {
            context.append("Nhãn khách: \(customer.tags.prefix(8).joined(separator: ", "))")
        }
        return await engine.suggestReply(
            customerMessage: event.text, recentContext: context, transport: transport)
    }

    /// Xếp một bong bóng automation vào job queue của đúng kênh rồi
    /// khởi động drain. Trả job đã xếp; nil = không xếp được (executor
    /// sẽ tạo việc handoff, không coi là đã gửi).
    func enqueueAutomationJob(_ request: SGAutomationSendRequest) async -> SGJob? {
        switch request.route {
        case .zalo(let isGroup):
            return enqueueAutomationZaloJob(request, isGroup: isGroup)
        case .telegram:
            return enqueueAutomationTelegramJob(request)
        case .facebookMessage, .facebookPrivateReply:
            return await enqueueAutomationFacebookJob(request)
        case .unsupported:
            return nil
        }
    }

    private func enqueueAutomationFacebookJob(_ request: SGAutomationSendRequest) async -> SGJob? {
        let pageID = request.account.localAccountID
        let pageName = coordinator.store.account(for: request.account)?.displayName ?? pageID
        let page = SGFacebookPage(
            id: pageID, name: pageName, accountKey: request.account,
            tokenRef: SGFBOAuth.tokenRef(pageID: pageID))
        let client = makeFacebookPageClient(page: page)
        // Trần automation riêng cho Fanpage (client lo cửa sổ 24h/token/
        // private-reply-once lúc gửi). Chiếm suất nguyên tử trong SQLite
        // trước khi xếp; job trùng idempotency không tốn suất mới.
        var acquiredSlot = false
        if sqliteStore.job(idempotencyKey: request.idempotencyKey) == nil {
            guard sqliteStore.acquireRateLimitSlot(
                scope: "facebook-automation", account: request.account,
                perMinute: coordinator.rateLimiter.perMinute,
                perDay: coordinator.rateLimiter.perDay,
                now: request.now) else { return nil }
            acquiredSlot = true
        }
        let job: SGJob?
        switch request.route {
        case .facebookMessage:
            job = client.enqueueSend(
                toPSID: request.recipientID, text: request.text,
                idempotencyKey: request.idempotencyKey, priority: request.priority,
                metadata: request.metadata, now: request.now)
        case .facebookPrivateReply:
            job = client.enqueuePrivateReply(
                commentID: request.recipientID, text: request.text,
                idempotencyKey: request.idempotencyKey, priority: request.priority,
                conversationID: request.conversation.remoteConversationID,
                metadata: request.metadata, now: request.now)
        case .zalo, .telegram, .unsupported:
            job = nil
        }
        guard let job else {
            // Xếp thất bại: nhả suất đã chiếm, không đốt trần oan.
            if acquiredSlot {
                sqliteStore.releaseRateLimitSlot(
                    scope: "facebook-automation", account: request.account,
                    at: request.now)
            }
            return nil
        }
        drainFacebookJobs(page: page)
        return job
    }

    /// Gửi dần job Facebook tới hạn; job retry hẹn tương lai thì dừng,
    /// lần poll/execute sau sẽ drain tiếp. Không vòng lặp vô hạn.
    func drainFacebookJobs(page: SGFacebookPage) {
        let client = makeFacebookPageClient(page: page)
        let transport = SGFacebookGraphTransport(tokenProvider: { pageID in
            try? SGKeychainSecretStore().secret(ref: SGFBOAuth.tokenRef(pageID: pageID))
        })
        Task {
            for _ in 0..<30 {
                guard await client.processNext(
                    transport: transport,
                    mediaSender: { pageID, psid, caption, attachments in
                        try await transport.sendMedia(
                            pageID: pageID, recipientPSID: psid,
                            caption: caption, attachments: attachments)
                    },
                    sendGate: { [weak self] job in
                        self?.jobSendGate(job) ?? false
                    }) != nil else { break }
            }
        }
    }

    /// Khách Fanpage theo PSID + Page; tạo mới nếu chưa có để consent/
    /// handoff/CRM gắn đúng người, không còn customer nil.
    func upsertFanpageCustomer(page: SGFacebookPage, psid: String, name: String) -> SGCustomer? {
        guard !psid.isEmpty else { return nil }
        let identity = SGCustomerIdentity(
            platform: .facebookPage, remoteUserID: psid, account: page.accountKey)
        if let existing = coordinator.store.allCustomers().first(where: {
            $0.identities.contains(identity)
        }) {
            return existing
        }
        let customer = SGCustomer(
            displayName: name.isEmpty ? psid : name,
            identities: [identity])
        coordinator.store.upsertCustomer(customer)
        return customer
    }
}
