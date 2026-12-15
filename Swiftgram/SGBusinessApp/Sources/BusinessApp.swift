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
    public let proxyManager = SGProxyManager()
    private let defaults: UserDefaults
    private let flagsKey = "sg.business.flags.v1"
    private let backupKey = "sg.business.backup.v1"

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
        // Coordinator tự nhận sqliteStore làm safety store; client tạo qua
        // factory dưới đây cũng vậy, không còn trạng thái an toàn chỉ ở RAM.
        self.coordinator = SGBusinessCoordinator(flags: flags, store: sqliteStore)
        restoreBackup()
    }

    public func makeZaloClient(accountKey: SGAccountKey) -> SGZaloWebClient {
        SGZaloWebClient(accountKey: accountKey, safetyStore: sqliteStore, jobStore: sqliteStore)
    }

    public func makeFacebookPageClient(page: SGFacebookPage) -> SGFacebookPageClient {
        SGFacebookPageClient(page: page, safetyStore: sqliteStore)
    }

    public var flags: SGFeatureFlags {
        get { coordinator.flags }
        set {
            coordinator.flags = newValue
            saveFlags()
        }
    }

    public func homeData() -> SGBusinessHomeData {
        SGBusinessHomeData(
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
                    accountNames: []
                )
            },
            fanpageConnection: fanpageConnectionSummary(),
            jobIssues: sqliteStore.jobs(account: nil, state: .unknown) + sqliteStore.jobs(account: nil, state: .deadLetter)
        )
    }

    public func fanpageConnectionSummary() -> SGFanpageConnectionSummary {
        let relay = defaults.string(forKey: "sg.business.fanpage.relay-url") ?? ""
        let appID = defaults.string(forKey: "sg.business.fanpage.app-id") ?? ""
        let pageName = defaults.string(forKey: "sg.business.fanpage.page-name")
        let stateRaw = defaults.string(forKey: "sg.business.fanpage.state") ?? ""
        let state = SGFanpageConnectionState(rawValue: stateRaw)
            ?? ((relay.isEmpty || appID.isEmpty) ? .notConfigured : .readyToConnect)
        return SGFanpageConnectionSummary(relayURL: relay, appID: appID, state: state, pageName: pageName)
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
                if let data = try? JSONEncoder().encode(config) {
                    self.defaults.set(data, forKey: "sg.business.ai-config.v1")
                }
                if !apiKey.isEmpty {
                    try? SGBusinessKeychain().set(Data(apiKey.utf8), account: config.apiKeyRef)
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
                let id = UUID().uuidString
                self.defaults.set([name, accountName, template], forKey: "sg.business.campaign.\(id)")
                return SGCampaignSummary(id: id, name: name, accountName: accountName, sent: 0, total: 0, replies: 0, orders: 0, failures: 0, isRunning: false)
            },
            onCampaignRunningChanged: { [weak self] id, running in
                self?.defaults.set(running, forKey: "sg.business.campaign-running.\(id)")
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
                for account in backup.accounts { self.coordinator.store.upsertAccount(account) }
                for customer in backup.customers { self.coordinator.store.upsertCustomer(customer) }
                self.flags = backup.flags
                self.persist()
                return nil
            },
            onSaveFanpageConnection: { [weak self] relayURL, appID in
                guard let self else { return "Ứng dụng chưa sẵn sàng." }
                self.defaults.set(relayURL, forKey: "sg.business.fanpage.relay-url")
                self.defaults.set(appID, forKey: "sg.business.fanpage.app-id")
                if self.defaults.string(forKey: "sg.business.fanpage.state") == nil {
                    self.defaults.set(SGFanpageConnectionState.readyToConnect.rawValue, forKey: "sg.business.fanpage.state")
                }
                return nil
            },
            onConnectFanpage: { [weak self] in
                guard let self else { return (nil, "Ứng dụng chưa sẵn sàng.") }
                var summary = self.fanpageConnectionSummary()
                guard let relay = URL(string: summary.relayURL), relay.scheme == "https", !summary.appID.isEmpty else {
                    return (summary, "Lưu địa chỉ relay https và Meta App ID trước khi kết nối.")
                }
                let state = SGFBOAuth.makeState()
                self.defaults.set(state, forKey: "sg.business.fanpage.oauth-state")
                summary.state = .readyToConnect
                summary.detail = "Đã sẵn sàng mở đăng nhập Facebook qua relay."
                self.defaults.set(summary.state.rawValue, forKey: "sg.business.fanpage.state")
                return (summary, "Cấu hình đã sẵn sàng. Màn đăng nhập Facebook sẽ mở khi relay trả địa chỉ callback; chưa đánh dấu đã kết nối để tránh báo sai.")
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

    public func persist() {
        saveFlags()
        let backup = SGBusinessBackup(
            exportedAt: Date(),
            accounts: coordinator.store.allAccounts(),
            customers: coordinator.store.allCustomers(),
            flags: coordinator.flags
        )
        if let data = try? backup.encoded() {
            defaults.set(data, forKey: backupKey)
        }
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

    private func restoreBackup() {
        guard let data = defaults.data(forKey: backupKey),
              let backup = try? SGBusinessBackup.decoded(data) else {
            return
        }
        for account in backup.accounts { coordinator.store.upsertAccount(account) }
        for customer in backup.customers { coordinator.store.upsertCustomer(customer) }
    }
}
