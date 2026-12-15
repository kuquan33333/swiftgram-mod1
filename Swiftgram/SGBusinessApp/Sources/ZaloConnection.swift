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

    public func beginZaloQR(name: String, proxyID: String?) async -> (SGZaloConnectionSummary?, String?) {
        guard let proxyID, let profile = proxyManager.profile(id: proxyID) else {
            return (nil, "Chọn proxy cho nick trước khi quét QR.")
        }
        guard profile.kind == .http || profile.kind == .socks5 else {
            return (nil, "Nick Zalo cần proxy HTTP hoặc SOCKS5.")
        }
        let key = SGAccountKey(platform: .zalo, localAccountID: UUID().uuidString)
        do { try proxyManager.assign(profileID: proxyID, to: key) }
        catch { return (nil, "Không gán được proxy cho nick.") }
        let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        coordinator.store.upsertAccount(SGBusinessAccount(
            key: key, displayName: displayName.isEmpty ? "Nick Zalo" : displayName,
            state: .needsLogin, proxyID: proxyID))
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
            startZaloListener(key: key, client: client, transport: transport)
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
        _ = logoutZalo(key: key)
        proxyManager.unassign(account: key)
        coordinator.store.deleteAccount(key)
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
        inboxLock.lock()
        inboxStore.apply([.upsert(summary)])
        inboxLock.unlock()
        _ = coordinator.handleInbound(
            event: normalized.event, summary: summary, customer: customer,
            consentRecords: loadConsentRecords(), now: Date())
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
