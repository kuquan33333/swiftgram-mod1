import Foundation
import SGBusinessCore
import SGBusinessUI
import SGUnifiedInbox
import SGZaloWeb

extension SGBusinessApp {
    private var zaloClients: [SGAccountKey: SGZaloWebClient] {
        get { zaloRuntime.clients }
        set { zaloRuntime.clients = newValue }
    }
    private var zaloTransports: [SGAccountKey: SGZaloWebTransport] {
        get { zaloRuntime.transports }
        set { zaloRuntime.transports = newValue }
    }

    func zaloClient(for key: SGAccountKey) -> SGZaloWebClient? { zaloClients[key] }
    func zaloTransport(for key: SGAccountKey) -> SGZaloWebTransport? { zaloTransports[key] }

    /// Danh bạ/kết bạn/typing/seen của nick Zalo đang hoạt động.
    /// Nick chưa đăng nhập/bị dừng thì nil để tầng trên báo rõ, không
    /// tự mở phiên mạng ngoài cổng proxy của nick.
    public func zaloSocialTransport(for key: SGAccountKey) -> SGZaloSocialTransport? {
        guard key.platform == .zalo,
              coordinator.store.account(for: key)?.state == .active,
              let transport = zaloTransport(for: key) else { return nil }
        return transport.socialTransport()
    }

    /// Gửi media (ảnh/video/file/GIF) của nick Zalo đang hoạt động,
    /// cùng cổng proxy/cookie jar với gửi text.
    public func zaloMediaTransport(for key: SGAccountKey) -> SGZaloMediaTransport? {
        guard key.platform == .zalo,
              coordinator.store.account(for: key)?.state == .active,
              let transport = zaloTransport(for: key) else { return nil }
        return transport.mediaTransport()
    }

    public func beginZaloQR(name: String, proxyID: String?, allowsNoProxy: Bool = false) async -> (SGZaloConnectionSummary?, String?) {
        if let proxyID {
            guard let profile = proxyManager.profile(id: proxyID) else {
                return (nil, "Không tìm thấy proxy đã chọn.")
            }
            guard profile.kind == .http || profile.kind == .socks5 else {
                return (nil, "Nick Zalo cần proxy HTTP hoặc SOCKS5.")
            }
        } else if !allowsNoProxy {
            return (nil, "Chọn proxy cho nick, hoặc chọn Không dùng proxy, trước khi quét QR.")
        }
        let key = SGAccountKey(platform: .zalo, localAccountID: UUID().uuidString)
        if let proxyID {
            do { try proxyManager.assign(profileID: proxyID, to: key) }
            catch { return (nil, "Không gán được proxy cho nick.") }
        }
        let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        coordinator.store.upsertAccount(SGBusinessAccount(
            key: key, displayName: displayName.isEmpty ? "Nick Zalo" : displayName,
            state: .needsLogin, proxyID: proxyID, allowsNoProxy: allowsNoProxy && proxyID == nil))
        return await startZaloQR(key: key)
    }

    public func restartZaloQR(key: SGAccountKey) async -> (SGZaloConnectionSummary?, String?) {
        await startZaloQR(key: key)
    }

    private func startZaloQR(key: SGAccountKey) async -> (SGZaloConnectionSummary?, String?) {
        let client = makeZaloClient(accountKey: key)
        let transport = makeZaloTransport(accountKey: key, session: makeZaloSession(accountKey: key))
        zaloClients[key] = client
        zaloTransports[key] = transport
        do {
            try await client.beginQRLogin(transport: transport)
            return (zaloSummary(key: key, client: client, transport: transport), nil)
        } catch {
            return (nil, zaloErrorText(error))
        }
    }

    public func pollZaloQR(key: SGAccountKey) async -> (SGZaloConnectionSummary?, String?) {
        guard let client = zaloClients[key], let transport = zaloTransports[key] else {
            return (nil, "Phiên quét QR đã đóng. Lấy mã mới để đăng nhập lại.")
        }
        do {
            try await client.pollQRLogin(transport: transport)
        } catch {
            return (zaloSummary(key: key, client: client, transport: transport), zaloErrorText(error))
        }
        if client.qrState.isAuthorized {
            if var account = coordinator.store.account(for: key) {
                account.state = .active
                if let name = transport.displayName, !name.isEmpty { account.displayName = name }
                coordinator.store.upsertAccount(account)
            }
            var flags = coordinator.flags
            flags.enableConnectedPlatform(.zalo)
            if flags != coordinator.flags { self.flags = flags }
            startZaloListener(key: key, client: client, transport: transport)
            // Job text/media đang xếp từ trước khi đăng nhập lại
            // được drain tiếp, không nằm chờ tới lần gửi kế tiếp.
            drainZaloJobs(key: key)
            return (zaloSummary(key: key, client: client, transport: transport, listening: true), nil)
        }
        return (zaloSummary(key: key, client: client, transport: transport), nil)
    }

    public func logoutZalo(key: SGAccountKey) -> String? {
        zaloTransports[key]?.logout()
        zaloClients.removeValue(forKey: key)
        zaloTransports.removeValue(forKey: key)
        if var account = coordinator.store.account(for: key) {
            account.state = .loggedOut
            coordinator.store.upsertAccount(account)
        }
        return nil
    }

    public func deleteZaloAccount(key: SGAccountKey) -> String? {
        // File media staged của nick không sống lại sau xoá nick.
        let outbox = SGZaloMediaOutbox()
        for job in sqliteStore.jobs(account: key, state: nil)
        where job.payload?.channel == .zaloMedia {
            if let ref = job.payload?.attachmentRef {
                outbox.remove(ref: ref)
            }
        }
        _ = logoutZalo(key: key)
        proxyManager.unassign(account: key)
        coordinator.store.deleteAccount(key)
        // Lịch sử chat + trần/báo cáo mời của nick không sống lại sau xoá.
        sqliteStore.removeSafetyValues(
            withPrefix: "chat-history.v1.\(key.platform.rawValue).\(key.localAccountID).")
        sqliteStore.removeSafetyValues(
            withPrefix: "group-invited.\(key.platform.rawValue).\(key.localAccountID).")
        sqliteStore.removeSafetyValues(
            withPrefix: "group-invite-log.v1.\(key.platform.rawValue).\(key.localAccountID)")
        return nil
    }

    /// Khôi phục phiên nick Zalo đã đăng nhập và nghe tin khi app mở.
    public func restoreZaloListeners() {
        for account in coordinator.store.allAccounts() where account.key.platform == .zalo && account.state == .active {
            let key = account.key
            let client = makeZaloClient(accountKey: key)
            let transport = makeZaloTransport(accountKey: key, session: makeZaloSession(accountKey: key))
            zaloClients[key] = client
            zaloTransports[key] = transport
            Task { [weak self] in
                guard let self else { return }
                do {
                    let uid = try await transport.restoreSession()
                    _ = client.apply(.authorized(remoteAccountID: uid))
                    self.startZaloListener(key: key, client: client, transport: transport)
                    // Restart app: job text/media đang xếp gửi tiếp
                    // qua đúng cổng của nick, job unknown không tự
                    // gửi lại (chỉ job queued mới được drain).
                    self.drainZaloJobs(key: key)
                } catch {
                    if var record = self.coordinator.store.account(for: key) {
                        record.state = .needsLogin
                        self.coordinator.store.upsertAccount(record)
                    }
                }
            }
        }
    }

    private func startZaloListener(key: SGAccountKey, client: SGZaloWebClient, transport: SGZaloWebTransport) {
        do {
            try transport.startListening { [weak self] event in
                guard let self else { return }
                switch event {
                case .message(let raw):
                    self.handleZaloMessage(key: key, client: client, raw: raw)
                case .disconnected(_, let willRetry):
                    if !willRetry, var account = self.coordinator.store.account(for: key) {
                        account.state = .needsLogin
                        self.coordinator.store.upsertAccount(account)
                    }
                default:
                    break
                }
            }
        } catch {
            if var account = coordinator.store.account(for: key) {
                account.state = .needsLogin
                coordinator.store.upsertAccount(account)
            }
        }
    }

    private func handleZaloMessage(key: SGAccountKey, client: SGZaloWebClient, raw: SGZaloRawMessage) {
        guard let normalized = client.normalize(raw) else { return }
        var summary = normalized.summary
        let customer = upsertZaloCustomer(key: key, raw: raw)
        summary.customerID = customer?.id
        applyInboxUpsert(summary)
        let incoming = raw.attachments.isEmpty
            ? Self.chatContent(fromIncomingText: raw.text)
            : Self.chatContent(caption: raw.caption, attachments: raw.attachments)
        recordChatMessage(
            conversation: summary.key, messageID: raw.messageID,
            text: incoming.text, isOutgoing: raw.isFromSelf,
            senderName: raw.senderName.isEmpty ? nil : raw.senderName,
            sentAt: raw.timestamp, kind: incoming.kind)
        let event = normalized.event
        let consent = loadConsentRecords()
        Task { [weak self] in
            guard let self else { return }
            _ = await self.automationExecutor.execute(
                event: event, summary: summary, customer: customer,
                consentRecords: consent,
                route: .zalo(isGroup: raw.isGroup), now: Date())
        }
    }

    /// Xếp bong bóng automation vào job queue Zalo của nick rồi drain.
    /// Client tự giữ spacing 8-25s/circuit/trần lúc gửi; executor chỉ xếp.
    func enqueueAutomationZaloJob(
        _ request: SGAutomationSendRequest, isGroup: Bool
    ) -> SGJob? {
        guard let client = zaloClients[request.account] else { return nil }
        let job = client.enqueueSend(
            conversationID: request.recipientID, isGroup: isGroup,
            text: request.text, priority: request.priority,
            idempotencyKey: request.idempotencyKey,
            metadata: request.metadata, now: request.now)
        if job != nil { drainZaloJobs(key: request.account) }
        return job
    }

    /// Drain hàng đợi Zalo một vòng nền duy nhất cho mỗi nick: gửi job tới
    /// hạn, chờ spacing/circuit/backoff bằng giấc ngủ ngắn có trần, dừng
    /// khi hết job queued hoặc nick rời trạng thái active.
    func drainZaloJobs(key: SGAccountKey) {
        zaloRuntime.lock.lock()
        if zaloRuntime.draining.contains(key) {
            zaloRuntime.lock.unlock()
            return
        }
        zaloRuntime.draining.insert(key)
        zaloRuntime.lock.unlock()
        Task { [weak self] in
            defer {
                self?.zaloRuntime.finishDraining(key)
            }
            while let self,
                  let client = self.zaloClients[key],
                  let transport = self.zaloTransports[key],
                  self.coordinator.store.account(for: key)?.state == .active {
                let queued = self.sqliteStore.jobs(account: key, state: .queued)
                    .filter {
                        $0.payload?.channel == .zaloText
                            || $0.payload?.channel == .zaloMedia
                    }
                if queued.isEmpty { break }
                // Media đi qua transport của đúng nick (chung phiên,
                // cookie jar, cổng proxy fail-closed, registry
                // file_done) và cùng cổng spacing/circuit/trần của
                // client như tin chữ.
                let mediaTransport = transport.mediaTransport()
                let processed = await client.processNext(
                    transport: transport,
                    mediaSender: { conversationID, isGroup, caption, attachments in
                        try await mediaTransport.sendMedia(
                            conversationID: conversationID, isGroup: isGroup,
                            caption: caption, attachments: attachments)
                    },
                    sendGate: { [weak self] job in
                        self?.jobSendGate(job) ?? false
                    })
                if processed != nil {
                    continue
                }
                // Chưa gửi được (spacing/circuit/backoff/proxy): chờ ngắn
                // rồi thử lại, không quay vòng đốt CPU/pin.
                let nextDue = queued.compactMap(\.notBefore).min()
                let wait = nextDue.map { min(60, max(2, $0.timeIntervalSinceNow)) } ?? 5
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
        }
    }

    private func upsertZaloCustomer(key: SGAccountKey, raw: SGZaloRawMessage) -> SGCustomer? {
        guard !raw.isGroup, !raw.isFromSelf else { return nil }
        let identity = SGCustomerIdentity(platform: .zalo, remoteUserID: raw.senderID, account: key)
        if let existing = coordinator.store.allCustomers().first(where: { $0.identities.contains(identity) }) {
            return existing
        }
        let customer = SGCustomer(
            displayName: raw.senderName.isEmpty ? raw.senderID : raw.senderName,
            identities: [identity])
        coordinator.store.upsertCustomer(customer)
        return customer
    }

    private func zaloSummary(key: SGAccountKey, client: SGZaloWebClient,
                             transport: SGZaloWebTransport, listening: Bool = false) -> SGZaloConnectionSummary {
        let name = transport.displayName
            ?? coordinator.store.account(for: key)?.displayName ?? "Nick Zalo"
        switch client.qrState {
        case .idle:
            return SGZaloConnectionSummary(accountKey: key, displayName: name, state: "needsLogin")
        case .waitingScan(let payload, let expiresAt):
            return SGZaloConnectionSummary(accountKey: key, displayName: name, state: "waitingScan",
                                           qrImageBase64: payload, qrExpiresAt: expiresAt)
        case .scanned:
            return SGZaloConnectionSummary(accountKey: key, displayName: name, state: "scanned",
                                           detail: "Bấm xác nhận đăng nhập trong app Zalo.")
        case .authorized:
            return SGZaloConnectionSummary(accountKey: key, displayName: name,
                                           state: listening ? "listening" : "authorized",
                                           detail: "Phiên Zalo Web đã đăng nhập, app gốc vẫn dùng bình thường.")
        case .expired:
            return SGZaloConnectionSummary(accountKey: key, displayName: name, state: "expired")
        case .failed(let reason):
            return SGZaloConnectionSummary(accountKey: key, displayName: name, state: "failed", detail: reason)
        }
    }

    private func zaloErrorText(_ error: Error) -> String {
        switch error as? SGZaloTransportError {
        case .notConnected:
            return "Chưa kết nối được qua proxy của nick. Kiểm tra proxy đang khoẻ rồi thử lại."
        case .sessionExpired:
            return "Phiên Zalo đã hết hạn. Quét QR đăng nhập lại."
        case .rejected(let reason):
            return "Zalo từ chối đăng nhập (\(reason))."
        case .ambiguous:
            return "Mạng không ổn định khi đăng nhập. Kiểm tra proxy rồi lấy mã mới."
        case nil:
            return "Không đăng nhập được Zalo. Kiểm tra proxy rồi thử lại."
        }
    }
}
