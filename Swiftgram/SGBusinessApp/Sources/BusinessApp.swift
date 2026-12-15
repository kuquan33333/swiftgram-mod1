import Foundation
import SGBusinessCore
import SGBusinessStorage
import SGBusinessUI
import SGUnifiedInbox
import SGProxyManager
import SGZaloWeb
import SGFacebookPage
import SGAIEngine

/// Adapter tầng app: điểm duy nhất link mọi module Business vào IPA
/// và giữ coordinator dùng chung. UI không tự tạo dữ liệu mẫu.
public final class SGBusinessApp {
    public static let shared = SGBusinessApp()

    public let coordinator: SGBusinessCoordinator
    /// SQLite dùng chung: dữ liệu CRM + trạng thái an toàn bền vững
    /// (rate-limit/dedupe/takeover/cửa sổ Facebook/circuit) qua restart.
    public let sqliteStore: SGBusinessSQLiteStore
    public let inboxStore = SGUnifiedInboxStore()
    /// Proxy profiles/assignments/health/pin IP thoát persist trong SQLite,
    /// restart không mất gắn proxy của nick (mất gắn = nguy cơ chạy IP thật).
    public let proxyManager: SGProxyManager
    private let defaults: UserDefaults
    /// Page chờ chọn sau đăng nhập Facebook. Chứa token Page nên CHỈ ở bộ nhớ,
    /// hết hạn nhanh, không bao giờ ghi UserDefaults/SQLite/log.
    private var pendingPageOptions: [SGFBPageOption] = []
    private var pendingPageOptionsExpiresAt: Date?
    private var isConnectingFanpage = false
    private let flagsKey = "sg.business.flags.v1"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let flags = Self.loadFlags(defaults: defaults, key: flagsKey)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let dbPath = support?.appendingPathComponent("sg-business.sqlite").path ?? NSTemporaryDirectory() + "sg-business.sqlite"
        if let support { try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true) }
        self.sqliteStore = SGBusinessSQLiteStore(path: dbPath)
        // Mở + migration ngay lúc khởi động và dọn khoá an toàn hết hạn
        // (dedupe/takeover/cửa sổ/sự kiện rate-limit) để DB không phình.
        try? sqliteStore.openAndMigrate()
        sqliteStore.pruneExpiredSafetyData(now: Date())
        self.proxyManager = SGProxyManager(store: sqliteStore)
        // Coordinator tự nhận sqliteStore làm safety store; client tạo qua
        // factory dưới đây cũng vậy, không còn trạng thái an toàn chỉ ở RAM.
        self.coordinator = SGBusinessCoordinator(flags: flags, store: sqliteStore)
        // Snapshot plaintext cũ trong UserDefaults bị xoá hẳn: SQLite là
        // nguồn dữ liệu duy nhất, bản chụp cũ có thể làm sống lại khách
        // đã opt-out/xoá và lộ dữ liệu khách ngoài vùng bảo vệ của DB.
        defaults.removeObject(forKey: "sg.business.backup.v1")
    }

    public func makeZaloClient(accountKey: SGAccountKey) -> SGZaloWebClient {
        SGZaloWebClient(accountKey: accountKey, safetyStore: sqliteStore, jobStore: sqliteStore)
    }

    /// Factory transport Zalo duy nhất ở tầng app: proxyGate BẮT BUỘC,
    /// fail-closed. Nick Zalo phải có proxy HTTP/SOCKS5 đang gắn, healthy
    /// còn hạn mới qua cổng; chưa gắn/proxy lỗi/hết hạn/gắn MTProto/session
    /// khác nick đều bị chặn trước mọi thao tác mạng, không fallback IP thật.
    /// Cổng kiểm tra lại ở mỗi lần gọi transport, không chỉ lúc tạo.
    public func makeZaloTransport(accountKey: SGAccountKey, session: SGZaloWebSession) -> SGZaloWebTransport {
        let proxyManager = self.proxyManager
        let store = self.coordinator.store
        return SGZaloWebTransport(session: session, proxyGate: {
            guard accountKey.platform == .zalo, session.account == accountKey else {
                throw SGProxyError.proxyRequired(account: accountKey)
            }
            // Hồ sơ nick ghi proxy mà manager không có assignment khớp:
            // chặn, không tự suy diễn chạy không proxy.
            if let recordedProxyID = store.account(for: accountKey)?.proxyID,
               proxyManager.profile(for: accountKey)?.id != recordedProxyID {
                throw SGProxyError.proxyRequired(account: accountKey)
            }
            guard let profile = proxyManager.profile(for: accountKey),
                  profile.kind == .http || profile.kind == .socks5 else {
                throw SGProxyError.proxyRequired(account: accountKey)
            }
            try proxyManager.assertCanRun(account: accountKey, requiresProxy: true)
        })
    }

    public func makeFacebookPageClient(page: SGFacebookPage) -> SGFacebookPageClient {
        SGFacebookPageClient(page: page, safetyStore: sqliteStore, jobStore: sqliteStore)
    }

    public var flags: SGFeatureFlags {
        get { coordinator.flags }
        set {
            coordinator.flags = newValue
            saveFlags()
        }
    }

    public func homeData() -> SGBusinessHomeData {
        let aiConfig = loadAIConfig()
        return SGBusinessHomeData(
            flags: coordinator.flags,
            accounts: coordinator.store.allAccounts(),
            customers: coordinator.store.allCustomers(),
            proxies: proxyManager.profiles.map { profile in
                let health = proxyManager.health(id: profile.id)
                return SGProxySummary(
                    id: profile.id,
                    name: profile.name,
                    kind: profile.kind.rawValue.uppercased(),
                    isHealthy: health.status == .healthy,
                    latencyMs: health.latencyMs,
                    exitIP: health.exitIP,
                    accountNames: proxyManager.accounts(using: profile.id).map {
                        coordinator.store.account(for: $0)?.displayName ?? $0.localAccountID
                    }
                )
            },
            campaigns: loadCampaignSummaries(),
            rules: loadRules(),
            ai: SGAiSummary(
                providerName: aiConfig.map { Self.providerTitle($0.provider) } ?? "Chưa kết nối",
                modelName: aiConfig?.model ?? "",
                isConnected: aiConfig != nil
            ),
            aiConfig: aiConfig,
            fanpageConnection: fanpageConnectionSummary(),
            jobIssues: sqliteStore.jobs(account: nil, state: .unknown) + sqliteStore.jobs(account: nil, state: .deadLetter)
        )
    }

    private func loadRules() -> [SGKeywordRule] {
        guard let data = defaults.data(forKey: "sg.business.rules.v1"),
              let rules = try? JSONDecoder().decode([SGKeywordRule].self, from: data) else {
            return []
        }
        return rules
    }

    private func loadAIConfig() -> SGAIConfig? {
        guard let data = defaults.data(forKey: "sg.business.ai-config.v1") else { return nil }
        return try? JSONDecoder().decode(SGAIConfig.self, from: data)
    }

    private static func providerTitle(_ provider: SGAIProviderKind) -> String {
        switch provider {
        case .openAI: return "OpenAI"
        case .gemini: return "Gemini"
        case .openRouter: return "OpenRouter"
        case .deepSeek: return "DeepSeek"
        case .claude: return "Claude"
        case .custom: return "Tuỳ chỉnh / 9Router"
        }
    }

    private func loadCampaignSummaries() -> [SGCampaignSummary] {
        let ids = defaults.stringArray(forKey: "sg.business.campaign-index.v1") ?? []
        return ids.compactMap { id in
            guard let campaign = loadCampaign(id: id) else { return nil }
            let jobs = campaignJobs(campaignID: id)
            let accountName = coordinator.store.account(for: campaign.account)?.displayName
                ?? campaign.account.localAccountID
            return SGCampaignSummary(
                id: id, name: campaign.name, accountName: accountName,
                sent: jobs.filter { $0.state == .succeeded }.count,
                total: jobs.count,
                replies: 0, orders: 0,
                failures: jobs.filter { $0.state == .failed || $0.state == .deadLetter }.count,
                isRunning: !campaign.paused && jobs.contains { $0.state == .queued || $0.state == .running }
            )
        }
    }

    private func loadCampaign(id: String) -> SGCampaign? {
        guard let data = defaults.data(forKey: "sg.business.campaign-record.\(id)") else { return nil }
        return try? JSONDecoder().decode(SGCampaign.self, from: data)
    }

    private func saveCampaign(_ campaign: SGCampaign) {
        if let data = try? JSONEncoder().encode(campaign) {
            defaults.set(data, forKey: "sg.business.campaign-record.\(campaign.id.uuidString)")
        }
        var index = defaults.stringArray(forKey: "sg.business.campaign-index.v1") ?? []
        if !index.contains(campaign.id.uuidString) {
            index.insert(campaign.id.uuidString, at: 0)
            defaults.set(index, forKey: "sg.business.campaign-index.v1")
        }
    }

    private func campaignJobs(campaignID: String) -> [SGJob] {
        sqliteStore.jobs(account: nil, state: nil).filter {
            $0.payload?.metadata["campaignID"] == campaignID
        }
    }

    private func loadConsentRecords() -> [SGConsentRecord] {
        guard let data = defaults.data(forKey: "sg.business.consent-records.v1") else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([SGConsentRecord].self, from: data)) ?? []
    }

    /// Cổng proxy fail-closed cho campaign: nick có gắn proxy (trong hồ sơ
    /// hoặc proxy manager) thì proxy phải healthy còn hạn; hồ sơ ghi proxy
    /// mà manager không có assignment cũng chặn, không chạy IP thật.
    private func campaignProxyGate(account: SGAccountKey) -> Bool {
        let record = coordinator.store.account(for: account)
        let assigned = proxyManager.profile(for: account)
        if record?.proxyID != nil && assigned == nil { return false }
        if assigned == nil { return true }
        return proxyManager.canRun(account: account, requiresProxy: true)
    }

    /// Tạo campaign = lập kế hoạch + xếp job thật ngay, qua đủ kiểm tra
    /// kill switch/consent/opt-out/tài khoản/proxy/rate-limit ở coordinator.
    /// Không có khách đủ điều kiện thì campaign vẫn được lưu (tạm dừng)
    /// với total = 0, không giả vờ đã gửi.
    public func createCampaign(name: String, accountName: String, template: String) -> SGCampaignSummary? {
        guard let account = coordinator.store.allAccounts().first(where: { $0.displayName == accountName }) else {
            return nil
        }
        // Tạo campaign là hành động rõ ràng của người dùng: bật cờ campaign.
        // Kill switch vẫn chặn tuyệt đối ở coordinator.
        if !coordinator.flags.campaigns {
            var flags = coordinator.flags
            flags.campaigns = true
            self.flags = flags
        }
        var campaign = SGCampaign(name: name, template: template, account: account.key)
        let enqueued = planAndEnqueue(campaign: campaign)
        campaign.paused = enqueued == 0
        saveCampaign(campaign)
        return SGCampaignSummary(
            id: campaign.id.uuidString, name: name, accountName: accountName,
            sent: 0, total: enqueued, replies: 0, orders: 0, failures: 0,
            isRunning: enqueued > 0)
    }

    private func planAndEnqueue(campaign: SGCampaign) -> Int {
        let now = Date()
        let alreadyToday = campaignJobs(campaignID: campaign.id.uuidString).count
        let plan = SGCampaignPlanner.plan(
            campaign: campaign,
            customers: coordinator.store.allCustomers(),
            consentRecords: loadConsentRecords(),
            alreadySentToday: alreadyToday,
            now: now)
        return coordinator.enqueueCampaignPlan(
            plan,
            consentRecords: loadConsentRecords(),
            proxyGate: { [weak self] account in self?.campaignProxyGate(account: account) ?? false },
            now: now)
    }

    /// Bật chạy: bỏ tạm dừng rồi lập kế hoạch/xếp job lại với kiểm tra mới
    /// nhất. Dừng: tạm dừng + huỷ job campaign còn đang xếp hàng.
    public func setCampaignRunning(id: String, running: Bool) {
        guard var campaign = loadCampaign(id: id) else { return }
        if running {
            campaign.paused = false
            saveCampaign(campaign)
            _ = planAndEnqueue(campaign: campaign)
        } else {
            campaign.paused = true
            saveCampaign(campaign)
            for var job in campaignJobs(campaignID: id) where job.state == .queued {
                if job.transition(to: .cancelled) {
                    job.updatedAt = Date()
                    sqliteStore.upsertJob(job)
                }
            }
        }
    }

    public func fanpageConnectionSummary() -> SGFanpageConnectionSummary {
        let relay = defaults.string(forKey: "sg.business.fanpage.relay-url") ?? ""
        let appID = defaults.string(forKey: "sg.business.fanpage.app-id") ?? ""
        let pageID = defaults.string(forKey: "sg.business.fanpage.page-id")
        let pageName = defaults.string(forKey: "sg.business.fanpage.page-name")
        let detail = defaults.string(forKey: "sg.business.fanpage.detail")
        let stateRaw = defaults.string(forKey: "sg.business.fanpage.state") ?? ""
        let hasRelayAPIKey = ((try? SGKeychainSecretStore().secret(ref: Self.relayAPIKeyRef))??.count ?? 0) >= 32
        var state = SGFanpageConnectionState(rawValue: stateRaw)
            ?? ((relay.isEmpty || appID.isEmpty || !hasRelayAPIKey) ? .notConfigured : .readyToConnect)
        // App bị giết giữa lúc đăng nhập/chọn Page: không kẹt "đang kết nối".
        if (state == .connecting || state == .choosingPage), !isConnectingFanpage,
           livePendingPageOptions().isEmpty {
            state = pageID == nil ? .readyToConnect : .needsLogin
        }
        // Báo "đã kết nối" mà token không còn trong Keychain là báo sai.
        if state == .connected {
            let ref = pageID.map { SGFBOAuth.tokenRef(pageID: $0) }
            let hasToken = ref.flatMap { try? SGKeychainSecretStore().secret(ref: $0) } != nil
            if pageID == nil || !hasToken {
                state = .needsLogin
            }
        }
        return SGFanpageConnectionSummary(
            relayURL: relay, appID: appID, hasRelayAPIKey: hasRelayAPIKey, state: state,
            pageID: pageID, pageName: pageName, detail: detail,
            pendingPages: livePendingPageOptions().map {
                SGFanpagePageOption(id: $0.id, name: $0.name, canMessage: $0.canMessage)
            }
        )
    }

    private func livePendingPageOptions() -> [SGFBPageOption] {
        guard let expiresAt = pendingPageOptionsExpiresAt, expiresAt > Date() else {
            pendingPageOptions = []
            pendingPageOptionsExpiresAt = nil
            return []
        }
        return pendingPageOptions
    }

    private func setFanpageState(_ state: SGFanpageConnectionState, detail: String?) {
        defaults.set(state.rawValue, forKey: "sg.business.fanpage.state")
        if let detail {
            defaults.set(detail, forKey: "sg.business.fanpage.detail")
        } else {
            defaults.removeObject(forKey: "sg.business.fanpage.detail")
        }
    }

    public func uiActions() -> SGBusinessUIActions {
        SGBusinessUIActions(
            onFlagsChanged: { [weak self] flags in self?.flags = flags; self?.persist() },
            onRulesChanged: { [weak self] rules in
                guard let self, let data = try? JSONEncoder().encode(rules) else { return }
                self.defaults.set(data, forKey: "sg.business.rules.v1")
            },
            onAIConfigSaved: { [weak self] config, apiKey in
                guard let self else { return }
                var stored = config
                if stored.apiKeyRef == nil || stored.apiKeyRef?.isEmpty == true {
                    stored.apiKeyRef = "ai.\(config.provider.rawValue).api-key"
                }
                if let data = try? JSONEncoder().encode(stored) {
                    self.defaults.set(data, forKey: "sg.business.ai-config.v1")
                }
                if !apiKey.isEmpty, let ref = stored.apiKeyRef {
                    try? SGBusinessKeychain().set(Data(apiKey.utf8), account: ref)
                }
            },
            onUpsertCustomer: { [weak self] customer in
                self?.coordinator.store.upsertCustomer(customer); self?.persist()
            },
            onAccountEnabledChanged: { [weak self] account, enabled in
                var updated = account
                updated.state = enabled ? .active : .paused
                self?.coordinator.store.upsertAccount(updated); self?.persist()
            },
            onCheckProxy: { [weak self] profileID in
                guard let self else { return nil }
                let health = await self.proxyManager.checkHealth(profileID: profileID, transport: SGProxyURLSessionProbe(passwordProvider: { ref in
                    guard let ref, let data = try? SGBusinessKeychain().get(account: ref) else { return nil }
                    return String(data: data, encoding: .utf8)
                }))
                guard let profile = self.proxyManager.profile(id: profileID) else { return nil }
                return SGProxySummary(id: profile.id, name: profile.name, kind: profile.kind.rawValue.uppercased(), isHealthy: health.status == .healthy, latencyMs: health.latencyMs, exitIP: health.exitIP, accountNames: [])
            },
            onCreateCampaign: { [weak self] name, accountName, template in
                guard let self else { return nil }
                return self.createCampaign(name: name, accountName: accountName, template: template)
            },
            onCampaignRunningChanged: { [weak self] id, running in
                self?.setCampaignRunning(id: id, running: running)
            },
            onExportEncryptedBackup: { [weak self] password in
                guard let self else { return (nil, "Ứng dụng chưa sẵn sàng để xuất sao lưu.") }
                let backup = SGBusinessBackup(
                    exportedAt: Date(),
                    accounts: self.coordinator.store.allAccounts(),
                    customers: self.coordinator.store.allCustomers(),
                    flags: self.coordinator.flags
                )
                do {
                    return (try await Task.detached(priority: .userInitiated) {
                        try backup.encryptedExport(password: password)
                    }.value, nil)
                } catch {
                    return (nil, (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                }
            },
            onPreviewEncryptedBackup: { data, password in
                do {
                    return (try await Task.detached(priority: .userInitiated) {
                        try SGBusinessBackup.previewEncrypted(data, password: password)
                    }.value, nil)
                } catch {
                    return (nil, (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                }
            },
            onRestoreEncryptedBackup: { [weak self] backup in
                guard let self else { return "Ứng dụng chưa sẵn sàng để khôi phục." }
                let merged = backup.mergedSafely(
                    currentAccounts: self.coordinator.store.allAccounts(),
                    currentCustomers: self.coordinator.store.allCustomers(),
                    currentFlags: self.coordinator.flags)
                for account in merged.accounts { self.coordinator.store.upsertAccount(account) }
                for customer in merged.customers { self.coordinator.store.upsertCustomer(customer) }
                self.flags = merged.flags
                self.persist()
                return nil
            },
            onSaveFanpageConnection: { [weak self] relayURL, appID, relayAPIKey in
                guard let self else { return "Ứng dụng chưa sẵn sàng." }
                guard let relay = SGFanpageRelayConfig.normalizedRelayURL(relayURL) else {
                    return "Địa chỉ relay phải là https:// hợp lệ, không chứa tài khoản/mật khẩu hay dấu ?/#."
                }
                let cleanAppID = appID.trimmingCharacters(in: .whitespacesAndNewlines)
                guard SGFanpageRelayConfig.isValidAppID(cleanAppID) else {
                    return "Meta App ID chỉ gồm chữ số."
                }
                let cleanKey = relayAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
                let existingKey = try? SGKeychainSecretStore().secret(ref: Self.relayAPIKeyRef)
                guard cleanKey.count >= 32 || (existingKey?.count ?? 0) >= 32 else {
                    return "Nhập khoá relay từ 32 ký tự, đúng RELAY_API_KEY trên relay."
                }
                if !cleanKey.isEmpty {
                    do { try SGKeychainSecretStore().setSecret(cleanKey, ref: Self.relayAPIKeyRef) }
                    catch { return "Không cất được khoá relay vào Keychain." }
                }
                let oldRelay = self.defaults.string(forKey: "sg.business.fanpage.relay-url") ?? ""
                let oldAppID = self.defaults.string(forKey: "sg.business.fanpage.app-id") ?? ""
                self.defaults.set(relay.absoluteString, forKey: "sg.business.fanpage.relay-url")
                self.defaults.set(cleanAppID, forKey: "sg.business.fanpage.app-id")
                if oldRelay != relay.absoluteString || oldAppID != cleanAppID {
                    // Đổi relay/App ID thì kết nối cũ không còn đúng cấu hình:
                    // không giữ trạng thái "đã kết nối" gây hiểu nhầm.
                    self.pendingPageOptions = []
                    self.pendingPageOptionsExpiresAt = nil
                    let hasPage = self.defaults.string(forKey: "sg.business.fanpage.page-id") != nil
                    self.setFanpageState(
                        hasPage ? .needsLogin : .readyToConnect,
                        detail: hasPage ? "Cấu hình relay/App ID đã đổi. Đăng nhập lại để kết nối đúng Fanpage." : nil)
                }
                return nil
            },
            onConnectFanpage: { [weak self] in
                guard let self else { return (nil, "Ứng dụng chưa sẵn sàng.") }
                return await self.connectFanpage()
            },
            onSelectFanpagePage: { [weak self] pageID in
                guard let self else { return (nil, "Ứng dụng chưa sẵn sàng.") }
                return await self.selectFanpagePage(id: pageID)
            },
            onDisconnectFanpage: { [weak self] in
                guard let self else { return (nil, "Ứng dụng chưa sẵn sàng.") }
                return self.disconnectFanpage()
            },
            onResolveJobIssue: { [weak self] jobID, resolution in
                guard let self else { return "Ứng dụng chưa sẵn sàng." }
                let issues = self.sqliteStore.jobs(account: nil, state: .unknown)
                    + self.sqliteStore.jobs(account: nil, state: .deadLetter)
                guard var job = issues.first(where: { $0.id == jobID }) else {
                    return "Tác vụ không còn trong danh sách cần xử lý."
                }
                switch resolution {
                case .markSent:
                    guard job.transition(to: .succeeded) else { return "Tác vụ này không đánh dấu đã gửi được." }
                    job.updatedAt = Date()
                    self.sqliteStore.upsertJob(job)
                case .markFailed:
                    guard job.transition(to: .failed) else { return "Tác vụ này không đánh dấu chưa gửi được." }
                    job.updatedAt = Date()
                    self.sqliteStore.upsertJob(job)
                case .requeue:
                    guard let payload = job.payload else {
                        return "Tác vụ cũ thiếu nội dung nên không xếp gửi lại tự động được."
                    }
                    let retry = SGJob(
                        idempotencyKey: "\(job.idempotencyKey)#manual-\(UUID().uuidString)",
                        account: job.account,
                        conversation: job.conversation,
                        priority: job.priority,
                        state: .queued,
                        createdAt: Date(),
                        payload: payload,
                        maxAttempts: job.maxAttempts
                    )
                    guard self.sqliteStore.enqueueJob(retry) else {
                        return "Không xếp lại được tác vụ."
                    }
                    self.sqliteStore.deleteJob(id: job.id)
                case .delete:
                    self.sqliteStore.deleteJob(id: job.id)
                }
                return nil
            }
        )
    }


    // MARK: - Đăng nhập Facebook Fanpage

    /// Mở ASWebAuthenticationSession → callback qua relay → đổi code lấy user
    /// token qua relay → lấy danh sách Page → chờ người dùng chọn Page.
    /// Token Page chờ chọn chỉ ở bộ nhớ, hết hạn 10 phút.
    public func connectFanpage() async -> (SGFanpageConnectionSummary?, String?) {
        guard !isConnectingFanpage else {
            return (fanpageConnectionSummary(), "Đang có một lần đăng nhập Facebook chưa xong.")
        }
        let summary = fanpageConnectionSummary()
        guard let relay = SGFanpageRelayConfig.normalizedRelayURL(summary.relayURL),
              SGFanpageRelayConfig.isValidAppID(summary.appID),
              let relayAPIKey = try? SGKeychainSecretStore().secret(ref: Self.relayAPIKeyRef),
              relayAPIKey.count >= 32 else {
            return (summary, "Lưu địa chỉ relay https, Meta App ID và khoá relay trước khi kết nối.")
        }
        isConnectingFanpage = true
        defer { isConnectingFanpage = false }
        pendingPageOptions = []
        pendingPageOptionsExpiresAt = nil
        setFanpageState(.connecting, detail: nil)

        let state = SGFBOAuth.makeState()
        let redirectURI = SGFanpageRelayConfig.redirectURI(relayBaseURL: relay)
        do {
            let loginURL = try SGFBOAuth.loginURL(
                appID: summary.appID, redirectURI: redirectURI, state: state)
            let presenter = await SGFanpageAuthPresenter()
            let callbackURL = try await presenter.authenticate(
                url: loginURL, callbackScheme: SGFanpageRelayConfig.appCallbackScheme)
            let code = try SGFBOAuth.parseCallback(callbackURL, expectedState: state)

            let exchange = try SGFBOAuth.makeRelayExchangeRequest(
                relayBaseURL: relay, code: code, redirectURI: redirectURI, relayAPIKey: relayAPIKey)
            let (exchangeData, exchangeStatus) = try await Self.httpData(exchange)
            guard (200..<300).contains(exchangeStatus) else {
                throw SGFanpageAuthError.failed(
                    "Relay không đổi được mã đăng nhập (HTTP \(exchangeStatus)). Kiểm tra relay đã deploy và Meta App ID/App Secret trên relay.")
            }
            let userToken = try SGFBOAuth.parseTokenResponse(exchangeData).token

            let accountsRequest = try SGFBOAuth.makeAccountsRequest(userAccessToken: userToken)
            let (accountsData, accountsStatus) = try await Self.httpData(accountsRequest)
            guard (200..<300).contains(accountsStatus) else {
                throw SGFanpageAuthError.failed(
                    "Facebook không trả danh sách Fanpage (HTTP \(accountsStatus)). Kiểm tra quyền pages_show_list đã được cấp.")
            }
            let options = try SGFBOAuth.parseAccounts(accountsData)
            guard !options.isEmpty else {
                setFanpageState(.readyToConnect, detail: nil)
                return (fanpageConnectionSummary(),
                        "Tài khoản Facebook này chưa quản lý Fanpage nào, hoặc chưa cấp quyền xem danh sách Page.")
            }
            pendingPageOptions = options
            pendingPageOptionsExpiresAt = Date().addingTimeInterval(10 * 60)
            setFanpageState(.choosingPage, detail: "Chọn Fanpage để hoàn tất kết nối.")
            return (fanpageConnectionSummary(), nil)
        } catch let error as SGFanpageAuthError {
            let hasPage = defaults.string(forKey: "sg.business.fanpage.page-id") != nil
            setFanpageState(hasPage ? .needsLogin : .readyToConnect, detail: nil)
            return (fanpageConnectionSummary(), error.message)
        } catch let error as SGFBOAuthError {
            setFanpageState(.failed, detail: nil)
            return (fanpageConnectionSummary(), Self.oauthErrorMessage(error))
        } catch {
            setFanpageState(.failed, detail: nil)
            return (fanpageConnectionSummary(),
                    "Kết nối Fanpage thất bại: \(error.localizedDescription)")
        }
    }

    /// Chọn Page: cất token Keychain → subscribe webhook → ghi tài khoản CRM.
    /// Subscribe lỗi thì xoá token vừa cất, không để trạng thái nửa vời.
    public func selectFanpagePage(id pageID: String) async -> (SGFanpageConnectionSummary?, String?) {
        guard let option = livePendingPageOptions().first(where: { $0.id == pageID }) else {
            setFanpageState(.readyToConnect, detail: nil)
            return (fanpageConnectionSummary(),
                    "Danh sách Fanpage chờ chọn đã hết hạn. Đăng nhập Facebook lại để chọn.")
        }
        guard option.canMessage else {
            return (fanpageConnectionSummary(),
                    "Fanpage \(option.name) chưa cấp quyền nhắn tin cho ứng dụng nên chưa kết nối được.")
        }
        let secretStore = SGKeychainSecretStore()
        do {
            let page = try SGFBOAuth.connect(option: option, secretStore: secretStore)
            let subscribe = try SGFBOAuth.makeSubscribeRequest(
                pageID: option.id, pageAccessToken: option.accessToken)
            let (data, status) = try await Self.httpData(subscribe)
            var subscribed = (200..<300).contains(status)
            if subscribed,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let success = json["success"] as? Bool {
                subscribed = success
            }
            guard subscribed else {
                SGFBOAuth.disconnect(page: page, secretStore: secretStore)
                setFanpageState(.failed, detail: nil)
                return (fanpageConnectionSummary(),
                        "Đã lấy được Fanpage nhưng Facebook chưa cho đăng ký nhận tin (HTTP \(status)). Kiểm tra webhook trên relay/Meta App rồi kết nối lại; token chưa được giữ.")
            }
            pendingPageOptions = []
            pendingPageOptionsExpiresAt = nil
            defaults.set(option.id, forKey: "sg.business.fanpage.page-id")
            defaults.set(option.name, forKey: "sg.business.fanpage.page-name")
            setFanpageState(.connected, detail: nil)
            coordinator.store.upsertAccount(SGBusinessAccount(
                key: page.accountKey, displayName: option.name, state: .active))
            makeFacebookPageClient(page: page).markReconnected()
            persist()
            return (fanpageConnectionSummary(), nil)
        } catch {
            setFanpageState(.failed, detail: nil)
            return (fanpageConnectionSummary(),
                    "Không cất được token Fanpage vào Keychain: \(error.localizedDescription)")
        }
    }

    private static let relayAPIKeyRef = "fanpage.relay-api-key"

    /// Kéo sự kiện Fanpage đang chờ trên relay đúng Page đã kết nối, đưa vào
    /// CRM/automation rồi ack. Sự kiện trùng vẫn ack để relay dọn hàng đợi;
    /// ack lỗi thì lần poll sau dedupe bền vững chặn xử lý lại.
    public func pollFanpageEvents() async -> (Int, String?) {
        let summary = fanpageConnectionSummary()
        guard let relay = SGFanpageRelayConfig.normalizedRelayURL(summary.relayURL),
              let pageID = summary.pageID,
              let relayAPIKey = try? SGKeychainSecretStore().secret(ref: Self.relayAPIKeyRef),
              relayAPIKey.count >= 32 else {
            return (0, "Chưa đủ cấu hình relay/khoá relay/Fanpage để kéo sự kiện.")
        }
        do {
            let poll = try SGFBRelayClient.makePollRequest(
                relayBaseURL: relay, pageID: pageID, relayAPIKey: relayAPIKey)
            let (data, status) = try await Self.httpData(poll)
            guard (200..<300).contains(status) else {
                return (0, "Relay không trả sự kiện Fanpage (HTTP \(status)). Kiểm tra khoá relay.")
            }
            let queued = try SGFBRelayClient.parsePollResponse(data, pageID: pageID)
            let page = SGFacebookPage(
                id: pageID, name: summary.pageName ?? pageID,
                accountKey: SGAccountKey(platform: .facebookPage, localAccountID: pageID),
                tokenRef: SGFBOAuth.tokenRef(pageID: pageID))
            let client = makeFacebookPageClient(page: page)
            var processed = 0
            for item in queued {
                if let normalized = client.normalize(item.event) {
                    _ = coordinator.handleInbound(
                        event: normalized.event, summary: normalized.summary,
                        customer: nil, now: Date())
                    processed += 1
                }
            }
            if !queued.isEmpty {
                let ack = try SGFBRelayClient.makeAckRequest(
                    relayBaseURL: relay, pageID: pageID,
                    keys: queued.map(\.key), relayAPIKey: relayAPIKey)
                let (_, ackStatus) = try await Self.httpData(ack)
                guard (200..<300).contains(ackStatus) else {
                    return (processed, "Đã xử lý sự kiện nhưng relay chưa xác nhận dọn hàng đợi (HTTP \(ackStatus)).")
                }
            }
            persist()
            return (processed, nil)
        } catch {
            return (0, "Kéo sự kiện Fanpage thất bại: \(error.localizedDescription)")
        }
    }

    public func disconnectFanpage() -> (SGFanpageConnectionSummary?, String?) {
        pendingPageOptions = []
        pendingPageOptionsExpiresAt = nil
        if let pageID = defaults.string(forKey: "sg.business.fanpage.page-id") {
            let page = SGFacebookPage(
                id: pageID,
                name: defaults.string(forKey: "sg.business.fanpage.page-name") ?? pageID,
                accountKey: SGAccountKey(platform: .facebookPage, localAccountID: pageID),
                tokenRef: SGFBOAuth.tokenRef(pageID: pageID))
            SGFBOAuth.disconnect(page: page, secretStore: SGKeychainSecretStore())
            if var account = coordinator.store.allAccounts().first(where: { $0.key == page.accountKey }) {
                account.state = .paused
                coordinator.store.upsertAccount(account)
            }
        }
        defaults.removeObject(forKey: "sg.business.fanpage.page-id")
        defaults.removeObject(forKey: "sg.business.fanpage.page-name")
        setFanpageState(.readyToConnect, detail: nil)
        persist()
        return (fanpageConnectionSummary(), nil)
    }

    private static func oauthErrorMessage(_ error: SGFBOAuthError) -> String {
        switch error {
        case .userCancelled(let detail):
            return "Facebook báo đăng nhập chưa hoàn tất: \(detail)"
        case .stateMismatch:
            return "Phản hồi đăng nhập không khớp phiên vừa mở. Thử đăng nhập lại."
        case .missingCode:
            return "Facebook không trả mã đăng nhập. Kiểm tra Redirect URI trên Meta App phải trỏ về relay."
        case .graphError(let detail):
            return "Facebook/relay báo lỗi: \(detail)"
        case .invalidURL:
            return "Địa chỉ relay hoặc Meta App ID chưa hợp lệ."
        }
    }

    private static func httpData(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    public func persist() {
        // Chỉ lưu cờ tính năng. Dữ liệu khách/tài khoản nằm trong SQLite;
        // không chụp snapshot plaintext vào UserDefaults nữa.
        saveFlags()
        defaults.removeObject(forKey: "sg.business.backup.v1")
    }

    private func saveFlags() {
        if let data = try? JSONEncoder().encode(coordinator.flags) {
            defaults.set(data, forKey: flagsKey)
        }
    }

    private static func loadFlags(defaults: UserDefaults, key: String) -> SGFeatureFlags {
        guard let data = defaults.data(forKey: key),
              let flags = try? JSONDecoder().decode(SGFeatureFlags.self, from: data) else {
            return SGFeatureFlags()
        }
        return flags
    }

}
