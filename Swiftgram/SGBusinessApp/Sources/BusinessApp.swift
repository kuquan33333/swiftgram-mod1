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
        self.coordinator = SGBusinessCoordinator(flags: flags, store: SGBusinessSQLiteStore(path: dbPath))
        restoreBackup()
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
