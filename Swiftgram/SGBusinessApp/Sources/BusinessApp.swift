import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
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
public final class SGBusinessApp: @unchecked Sendable {
    public static let shared = SGBusinessApp()

    public let coordinator: SGBusinessCoordinator
    /// SQLite dùng chung: dữ liệu CRM + trạng thái an toàn bền vững
    /// (rate-limit/dedupe/takeover/cửa sổ Facebook/circuit) qua restart.
    public let sqliteStore: SGBusinessSQLiteStore
    public var inboxStore = SGUnifiedInboxStore()
    let inboxLock = NSLock()
    /// Khoá đọc-sửa-ghi cho provider chat/nhóm (lịch sử tin, trần mời
    /// ngày, throttle poll Fanpage): safety_state chỉ nguyên tử từng
    /// lệnh, không nguyên tử cả vòng đọc-sửa-ghi.
    let providerLock = NSLock()
    var lastFanpageChatPollAt: Date?
    var fanpageChatPollInFlight = false
    final class SGZaloRuntime {
        var clients: [SGAccountKey: SGZaloWebClient] = [:]
        var transports: [SGAccountKey: SGZaloWebTransport] = [:]
        var draining: Set<SGAccountKey> = []
        let lock = NSLock()

        /// Gỡ nick khỏi tập đang drain dưới lock, ngữ cảnh đồng bộ
        /// (gọi từ defer trong Task async không chạm NSLock trực tiếp).
        func finishDraining(_ key: SGAccountKey) {
            lock.lock()
            defer { lock.unlock() }
            draining.remove(key)
        }
    }
    let zaloRuntime = SGZaloRuntime()
    /// Sender Telegram engine gốc do TelegramUI đăng ký + drainer dùng
    /// chung một instance (cờ in-flight theo nick chỉ có nghĩa khi
    /// mọi lượt drain đi qua cùng drainer).
    final class SGTelegramRuntime: @unchecked Sendable {
        private let lock = NSLock()
        private var _sender: (any SGTelegramMessageSender)?
        private var _groupEngine: (any SGTelegramGroupEngine)?
        private var _drainer: SGTelegramJobDrainer?
        var sender: (any SGTelegramMessageSender)? {
            lock.lock(); defer { lock.unlock() }
            return _sender
        }
        func setSender(_ sender: (any SGTelegramMessageSender)?) {
            lock.lock(); defer { lock.unlock() }
            _sender = sender
        }
        /// Chỉ huỷ khi sender đang đăng ký đúng là instance này:
        /// root nick mới có thể đăng ký trước khi root nick cũ deinit,
        /// huỷ vô điều kiện sẽ xoá sender của nick mới.
        func clearSender(ifIdenticalTo sender: any SGTelegramMessageSender) {
            lock.lock(); defer { lock.unlock() }
            if let current = _sender,
               (current as AnyObject) === (sender as AnyObject) {
                _sender = nil
            }
        }
        var groupEngine: (any SGTelegramGroupEngine)? {
            lock.lock(); defer { lock.unlock() }
            return _groupEngine
        }
        func setGroupEngine(_ engine: (any SGTelegramGroupEngine)?) {
            lock.lock(); defer { lock.unlock() }
            _groupEngine = engine
        }
        func clearGroupEngine(ifIdenticalTo engine: any SGTelegramGroupEngine) {
            lock.lock(); defer { lock.unlock() }
            if let current = _groupEngine,
               (current as AnyObject) === (engine as AnyObject) {
                _groupEngine = nil
            }
        }
        func drainer(
            jobStore: any SGJobStore,
            gate: @escaping @Sendable (SGAccountKey) -> Bool,
            jobGate: @escaping @Sendable (SGJob) -> Bool
        ) -> SGTelegramJobDrainer {
            lock.lock(); defer { lock.unlock() }
            if let _drainer { return _drainer }
            let created = SGTelegramJobDrainer(
                jobStore: jobStore, gate: gate, jobGate: jobGate)
            _drainer = created
            return created
        }
    }
    let telegramRuntime = SGTelegramRuntime()
    /// Adapter hộp thư chung tab Chat dùng chung một chủ sở hữu: mọi
    /// thay đổi tóm tắt (Telegram/Zalo/Facebook) đi qua đây dưới
    /// `inboxLock`, lớp vỏ TelegramUI chỉ đọc state/page/route qua
    /// API trong ChatTabWiring.swift.
    var chatTabAttachment = SGChatTabAttachment()
    /// Proxy profiles/assignments/health/pin IP thoát persist trong SQLite,
    /// restart không mất gắn proxy của nick (mất gắn = nguy cơ chạy IP thật).
    public let proxyManager: SGProxyManager
    /// APNs/local notification tầng app. Không chiếm delegate của
    /// Swiftgram gốc; app delegate chuyển tiếp token/response vào đây.
    public let pushNotifications: SGPushNotificationManager
    /// Executor automation dùng chung: keyword/AI -> job queue Zalo/Facebook,
    /// takeover/cooldown/chống lặp, handoff + thông báo, nhật ký bền vững.
    public private(set) var automationExecutor: SGAutomationExecutor!
    /// Khoá Face ID/mật mã + che màn hình đa nhiệm (PrivacyApp.swift).
    public let privacyManager: SGBusinessPrivacyManager
    /// Cache avatar/media có trần 100–200MB (SGMediaCacheStore).
    public let mediaCache: SGMediaCacheStore
    // Internal (không private) để PrivacyApp.swift xoá toàn bộ dữ liệu
    // chạm được defaults + Page chờ chọn trong cùng module.
    let defaults: UserDefaults
    /// Page chờ chọn sau đăng nhập Facebook. Chứa token Page nên CHỈ ở bộ nhớ,
    /// hết hạn nhanh, không bao giờ ghi UserDefaults/SQLite/log.
    var pendingPageOptions: [SGFBPageOption] = []
    var pendingPageOptionsExpiresAt: Date?
    /// Khoá avatar đang tải nền vào cache: chống tải trùng mỗi lần
    /// giao diện vẽ lại dòng hội thoại trượt cache.
    var avatarFetchInFlight: Set<String> = []
    let avatarFetchLock = NSLock()
    private var isConnectingFanpage = false
    private let flagsKey = "sg.business.flags.v1"

    /// Cập nhật inbox dưới lock trong ngữ cảnh đồng bộ: NSLock.lock()
    /// trực tiếp trong async context là warning (thành lỗi với
    /// -warnings-as-errors), nên mọi đường async đi qua helper này.
    func applyInboxUpsert(_ summary: SGConversationSummary) {
        applyInboxChanges([.upsert(summary)])
    }

    /// Một đường duy nhất cập nhật hộp thư chung: store gương
    /// `inboxStore` và adapter tab Chat không bao giờ lệch nhau, kể cả
    /// khi hội thoại bị xoá/lưu trữ (trước đây không có đường remove
    /// nên tóm tắt cũ sống mãi trong hộp thư).
    func applyInboxChanges(_ changes: [SGInboxChange]) {
        guard !changes.isEmpty else { return }
        inboxLock.lock()
        defer { inboxLock.unlock() }
        inboxStore.apply(changes)
        chatTabAttachment.apply(changes)
        chatTabAttachment.setHasExternalAccounts(hasExternalBusinessAccountsLocked())
    }

    /// Đã kết nối nick ngoài Telegram chưa, theo sổ tài khoản (không
    /// suy từ hội thoại): nick đã đăng xuất không tính, nick cần đăng
    /// nhập lại/proxy lỗi vẫn tính để lọc Zalo/Facebook hiện gợi ý xử lý
    /// thay vì âm thầm quay về danh sách Telegram.
    func hasExternalBusinessAccountsLocked() -> Bool {
        coordinator.store.allAccounts().contains {
            $0.key.platform != .telegram && $0.state != .loggedOut
        }
    }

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
        // Quyền riêng tư + cache có trần: cài đặt nạp từ defaults, cache
        // avatar/media ở thư mục Caches (hệ thống xoá được khi thiếu
        // dung lượng), dọn LRU + lịch sử quá retention ngay lúc mở app
        // để trần/giới hạn giữ lịch sử không chỉ đúng trên giấy.
        self.privacyManager = SGBusinessPrivacyManager(defaults: defaults)
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        let cacheDirectory = caches?.appendingPathComponent("sg-business-media", isDirectory: true)
            ?? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("sg-business-media", isDirectory: true)
        self.mediaCache = SGMediaCacheStore(
            directory: cacheDirectory,
            limitBytes: privacyManager.settings.mediaCacheLimitBytes)
        mediaCache.enforceLimit()
        if let cutoff = privacyManager.settings.historyRetention.cutoff(now: Date()) {
            sqliteStore.pruneHistory(before: cutoff)
        }
        self.proxyManager = SGProxyManager(store: sqliteStore)
        self.pushNotifications = SGPushNotificationManager(defaults: defaults)
        // Coordinator tự nhận sqliteStore làm safety store; client tạo qua
        // factory dưới đây cũng vậy, không còn trạng thái an toàn chỉ ở RAM.
        self.coordinator = SGBusinessCoordinator(flags: flags, store: sqliteStore)
        // Bản cũ có thể đã kết nối Zalo/Fanpage trong khi cờ module vẫn
        // mặc định tắt và không có công tắc UI để bật: automation và
        // campaign khi đó không bao giờ chạy. Nick/Page còn tồn tại và
        // chưa đăng xuất là bằng chứng người dùng đã kết nối rõ ràng.
        var repairedFlags = coordinator.flags
        for account in coordinator.store.allAccounts()
        where account.state != .loggedOut {
            repairedFlags.enableConnectedPlatform(account.key.platform)
        }
        if repairedFlags != coordinator.flags {
            coordinator.flags = repairedFlags
            saveFlags()
        }
        // Snapshot plaintext cũ trong UserDefaults bị xoá hẳn: SQLite là
        // nguồn dữ liệu duy nhất, bản chụp cũ có thể làm sống lại khách
        // đã opt-out/xoá và lộ dữ liệu khách ngoài vùng bảo vệ của DB.
        defaults.removeObject(forKey: "sg.business.backup.v1")
        // Nạp rules đã lưu vào coordinator ngay từ đầu (trước đây rules chỉ
        // nằm trong UserDefaults, automation không bao giờ thấy).
        var engine = coordinator.automation
        engine.rules = loadRules()
        coordinator.automation = engine
        automationExecutor = makeAutomationExecutor()
        // Nạp tóm tắt hội thoại đã lưu bền vững vào hộp thư chung ngay
        // lúc khởi động: mở app lại không thấy hộp thư rỗng chờ listener.
        applyInboxChanges(
            coordinator.store.conversations(platform: nil).map(SGInboxChange.upsert))
        restoreZaloListeners()
        installAPNSBridge()
        Task { [weak self] in
            guard let self else { return }
            await self.pushNotifications.registerForRemoteNotificationsIfAuthorized()
            _ = await self.syncPushRegistration()
            _ = await self.pollFanpageEvents()
        }
    }

    /// Cầu APNs qua NotificationCenter: AppDelegate gốc không import
    /// SGBusinessApp (tránh vòng phụ thuộc TelegramUI), chỉ post token/
    /// lỗi/response; tầng Business nhận và đăng ký relay/mở hội thoại.
    private func installAPNSBridge() {
        let center = NotificationCenter.default
        _ = center.addObserver(
            forName: Notification.Name("sg.business.apns.device-token"),
            object: nil, queue: nil
        ) { [weak self] note in
            guard let token = note.object as? Data else { return }
            Task { [weak self] in _ = await self?.handleAPNSDeviceToken(token) }
        }
        _ = center.addObserver(
            forName: Notification.Name("sg.business.apns.registration-failure"),
            object: nil, queue: nil
        ) { [weak self] note in
            let message = note.object as? String ?? "iOS không đăng ký được push."
            self?.pushNotifications.handleRegistrationFailure(
                NSError(domain: "SGAPNS", code: 1,
                        userInfo: [NSLocalizedDescriptionKey: message]))
        }
        _ = center.addObserver(
            forName: Notification.Name("sg.business.apns.notification-response"),
            object: nil, queue: nil
        ) { [weak self] note in
            guard let userInfo = note.userInfo else { return }
            _ = self?.handleNotificationResponse(userInfo: userInfo)
        }
    }

    public func makeZaloClient(accountKey: SGAccountKey) -> SGZaloWebClient {
        SGZaloWebClient(accountKey: accountKey, safetyStore: sqliteStore, jobStore: sqliteStore)
    }

    /// Factory transport Zalo duy nhất ở tầng app, fail-closed theo lựa
    /// chọn của từng nick: hoặc người dùng chọn rõ Không dùng proxy, hoặc
    /// proxy HTTP/SOCKS5 đã gắn phải healthy còn hạn. Chưa chọn, proxy
    /// lỗi/hết hạn, MTProto hoặc assignment lệch hồ sơ đều bị chặn trước
    /// mọi thao tác mạng; tuyệt đối không fallback IP thật khi đã gắn proxy.
    /// Cổng kiểm tra lại ở mỗi lần gọi transport, không chỉ lúc tạo.
    /// Phiên Web mặc định cho một nick: imei gắn userAgent, cookie/secret
    /// chỉ giữ tham chiếu Keychain. userAgent cố định theo nick sau lần đầu.
    public func makeZaloSession(
        accountKey: SGAccountKey,
        userAgent: String = "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:133.0) Gecko/20100101 Firefox/133.0"
    ) -> SGZaloWebSession {
        SGZaloWebSession(
            account: accountKey,
            imei: SGZaloSignKey.imei(userAgent: userAgent),
            userAgent: userAgent,
            cookieRef: "zalo.\(accountKey.localAccountID).cookies.v1",
            secretKeyRef: "zalo.\(accountKey.localAccountID).secret-key.v1")
    }

    public func makeZaloTransport(accountKey: SGAccountKey, session: SGZaloWebSession) -> SGZaloWebTransport {
        let proxyManager = self.proxyManager
        let store = self.coordinator.store
        // Mọi HTTP/WS đi qua URLSession gắn proxy của nick; cấu hình dựng
        // lại mỗi request để đổi proxy/mật khẩu có hiệu lực ngay và
        // không có đường nào chạy bằng IP thật.
        let urlSessionClient = SGZaloURLSessionClient(configurationProvider: {
            try Self.zaloURLSessionConfiguration(
                accountKey: accountKey, proxyManager: proxyManager, store: store)
        })
        return SGZaloWebTransport(
            session: session,
            proxyGate: {
            guard accountKey.platform == .zalo, session.account == accountKey else {
                throw SGProxyError.proxyRequired(account: accountKey)
            }
            // Hồ sơ nick ghi proxy mà manager không có assignment khớp:
            // chặn, không tự suy diễn chạy không proxy.
            if let recordedProxyID = store.account(for: accountKey)?.proxyID,
               proxyManager.profile(for: accountKey)?.id != recordedProxyID {
                throw SGProxyError.proxyRequired(account: accountKey)
            }
            // Chỉ khi người dùng chọn rõ Không dùng proxy mới qua cổng;
            // proxy đã gắn mà lỗi vẫn chặn ở dưới, không fallback IP thật.
            if store.account(for: accountKey)?.proxyID == nil,
               store.account(for: accountKey)?.allowsNoProxy == true,
               proxyManager.profile(for: accountKey) == nil {
                return
            }
            guard let profile = proxyManager.profile(for: accountKey),
                  profile.kind == .http || profile.kind == .socks5 else {
                throw SGProxyError.proxyRequired(account: accountKey)
            }
            try proxyManager.assertCanRun(account: accountKey, requiresProxy: true)
            },
            httpClient: urlSessionClient,
            webSocketClient: urlSessionClient,
            secretStore: SGZaloKeychainSecretStore())
    }

    /// Cấu hình mạng duy nhất cho mọi request thuộc nick Zalo, gồm cả
    /// avatar/thumbnail CDN. Không có đường tải phụ bằng IP thật khi
    /// nick đã gắn proxy hoặc chưa chọn rõ Không dùng proxy.
    static func zaloURLSessionConfiguration(
        accountKey: SGAccountKey,
        proxyManager: SGProxyManager,
        store: any SGBusinessStore
    ) throws -> URLSessionConfiguration {
        let record = store.account(for: accountKey)
        let assigned = proxyManager.profile(for: accountKey)
        if let recordedProxyID = record?.proxyID,
           assigned?.id != recordedProxyID {
            throw SGProxyError.proxyRequired(account: accountKey)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 65
        configuration.timeoutIntervalForResource = 120
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        if record?.proxyID == nil, record?.allowsNoProxy == true,
           assigned == nil {
            return configuration
        }
        guard let profile = assigned,
              profile.kind == .http || profile.kind == .socks5 else {
            throw SGProxyError.proxyRequired(account: accountKey)
        }
        try proxyManager.assertCanRun(account: accountKey, requiresProxy: true)
        let password = profile.secretRef.flatMap { ref in
            (try? SGBusinessKeychain().get(account: ref))
                .flatMap { String(data: $0, encoding: .utf8) }
        }
        configuration.connectionProxyDictionary =
            try SGProxyProbeBuilder.proxyDictionary(profile: profile, password: password)
        return configuration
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
        // Lịch hẹn còn hạn luôn có nhắc trên máy, kể cả khi quyền thông
        // báo được cấp sau lúc tạo lịch. Cùng mã nhắc nên không trùng.
        rescheduleAppointmentReminders()
        let aiConfig = loadAIConfig()
        let aiHasKey = aiConfig?.apiKeyRef.flatMap { ref in
            (try? SGBusinessKeychain().get(account: ref))
                .flatMap { String(data: $0, encoding: .utf8) }
        }.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        let todayLog = automationExecutor.automationLog(limit: 500).filter {
            Calendar.current.isDateInToday($0.at)
        }
        return SGBusinessHomeData(
            flags: coordinator.flags,
            accounts: coordinator.store.allAccounts(),
            customers: coordinator.store.allCustomers(),
            proxies: proxyManager.profiles.map { proxySummary($0) },
            campaigns: loadCampaignSummaries(),
            rules: loadRules(),
            ai: SGAiSummary(
                providerName: aiConfig.map { Self.providerTitle($0.provider) } ?? "Chưa kết nối",
                modelName: aiConfig?.model ?? "",
                repliedToday: todayLog.filter { $0.action == "enqueued" }.count,
                handedOffToday: todayLog.filter { $0.action == "handoff" }.count,
                isConnected: aiConfig != nil && aiHasKey
            ),
            aiConfig: aiConfig,
            revenueTodayVND: revenueTodayVND(),
            fanpageConnection: fanpageConnectionSummary(),
            jobIssues: sqliteStore.jobs(account: nil, state: .unknown) + sqliteStore.jobs(account: nil, state: .deadLetter),
            consentRecords: loadConsentRecords(),
            orders: sqliteStore.allOrders(),
            payments: sqliteStore.allPayments(),
            shipments: sqliteStore.allShipments(),
            appointments: sqliteStore.allAppointments(),
            catalog: loadShopCatalog(),
            bankAccount: loadBankAccountConfig(),
            connectors: connectorSummaries(),
            // Hộp thư trong Business Suite chỉ Zalo/Fanpage: Telegram mở
            // ở tab Chat gốc, đưa vào đây bấm sẽ không đi đâu.
            conversations: coordinator.store.conversations(platform: nil)
                .filter { $0.key.account.platform != .telegram },
            privacy: privacySummary()
        )
    }

    func loadRules() -> [SGKeywordRule] {
        guard let data = defaults.data(forKey: "sg.business.rules.v1"),
              let rules = try? JSONDecoder().decode([SGKeywordRule].self, from: data) else {
            return []
        }
        return rules
    }

    func loadAIConfig() -> SGAIConfig? {
        guard let data = defaults.data(forKey: "sg.business.ai-config.v1") else { return nil }
        return try? JSONDecoder().decode(SGAIConfig.self, from: data)
    }

    func loadWorkingHours() -> SGWorkingHours {
        guard let data = defaults.data(forKey: "sg.business.working-hours.v1"),
              let hours = try? JSONDecoder().decode(SGWorkingHours.self, from: data) else {
            return SGWorkingHours(enabled: false)
        }
        return hours
    }

    public func saveWorkingHours(_ hours: SGWorkingHours) {
        if let data = try? JSONEncoder().encode(hours) {
            defaults.set(data, forKey: "sg.business.working-hours.v1")
        }
    }

    func loadShopCatalog() -> SGShopCatalog {
        guard let data = defaults.data(forKey: "sg.business.shop-catalog.v1"),
              let catalog = try? JSONDecoder().decode(SGShopCatalog.self, from: data) else {
            return SGShopCatalog(products: [], knowledge: [])
        }
        return catalog
    }

    public func saveShopCatalog(_ catalog: SGShopCatalog) {
        if let data = try? JSONEncoder().encode(catalog) {
            defaults.set(data, forKey: "sg.business.shop-catalog.v1")
        }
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
        // Nạp job một lần rồi nhóm theo campaign: gọi campaignJobs từng
        // campaign là decode toàn bộ jobs lặp lại O(campaign x job).
        let allJobs = sqliteStore.jobs(account: nil, state: nil)
        let jobsByCampaign = Dictionary(grouping: allJobs) {
            $0.payload?.metadata["campaignID"] ?? ""
        }
        let conversations = coordinator.store.conversations(platform: nil)
        let orders = sqliteStore.allOrders().filter { $0.state != .cancelled }
        return ids.compactMap { id in
            guard let campaign = loadCampaign(id: id) else { return nil }
            let jobs = jobsByCampaign[id] ?? []
            let succeeded = jobs.filter { $0.state == .succeeded }
            var firstSentByCustomer: [UUID: Date] = [:]
            for job in succeeded {
                guard let text = job.payload?.metadata["customerID"],
                      let customerID = UUID(uuidString: text) else { continue }
                if let existing = firstSentByCustomer[customerID] {
                    firstSentByCustomer[customerID] = min(existing, job.updatedAt)
                } else {
                    firstSentByCustomer[customerID] = job.updatedAt
                }
            }
            // Chỉ tính dấu hiệu quan sát được sau khi gửi: hội thoại đúng
            // nick/khách còn cần trả lời hoặc chưa đọc và có hoạt động mới
            // hơn job; đơn của đúng khách tạo trong 30 ngày sau job đầu.
            // Đây là attribution vận hành, không khẳng định nhân quả tuyệt đối.
            let replies = firstSentByCustomer.filter { customerID, sentAt in
                conversations.contains {
                    $0.key.account == campaign.account
                        && $0.customerID == customerID
                        && $0.lastMessageAt > sentAt
                        && ($0.needsReply || $0.unreadCount > 0)
                }
            }.count
            let attributedOrders = orders.filter { order in
                guard let sentAt = firstSentByCustomer[order.customerID] else {
                    return false
                }
                return order.createdAt > sentAt
                    && order.createdAt <= sentAt.addingTimeInterval(30 * 24 * 60 * 60)
            }.count
            let accountName = coordinator.store.account(for: campaign.account)?.displayName
                ?? campaign.account.localAccountID
            return SGCampaignSummary(
                id: id, name: campaign.name, accountName: accountName,
                sent: succeeded.count,
                total: jobs.count,
                replies: replies, orders: attributedOrders,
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

    private func proxySummary(_ profile: SGProxyProfile) -> SGProxySummary {
        let health = proxyManager.health(id: profile.id)
        let assigned = proxyManager.accounts(using: profile.id)
        return SGProxySummary(
            id: profile.id,
            name: profile.name,
            kind: profile.kind.rawValue.uppercased(),
            isHealthy: health.status == .healthy,
            latencyMs: health.latencyMs,
            exitIP: health.exitIP,
            accountNames: assigned.map {
                coordinator.store.account(for: $0)?.displayName ?? $0.localAccountID
            },
            host: profile.host,
            port: profile.port,
            username: profile.username,
            hasPassword: profile.secretRef != nil,
            countryCode: profile.countryCode,
            pinnedExitIP: profile.pinnedExitIP,
            assignedAccounts: assigned
        )
    }

    private func allProxySummaries() -> [SGProxySummary] {
        proxyManager.profiles.map { proxySummary($0) }
    }

    /// Thêm/sửa proxy: mật khẩu cất Keychain theo secretRef, hồ sơ chỉ giữ
    /// tham chiếu. Đổi đường mạng thì manager tự reset health/pin.
    public func saveProxy(_ form: SGProxyFormData) -> (SGProxySummary?, String?) {
        let kind: SGProxyKind
        switch form.kind.uppercased() {
        case "HTTP": kind = .http
        case "SOCKS5": kind = .socks5
        case "MTPROTO": kind = .mtproto
        default: return (nil, "Loại proxy không hỗ trợ.")
        }
        let id = form.id ?? UUID().uuidString
        let existing = proxyManager.profile(id: id)
        var secretRef = existing?.secretRef
        if !form.password.isEmpty {
            secretRef = "proxy.\(id).password"
        }
        let profile = SGProxyProfile(
            id: id, name: form.name, kind: kind, host: form.host, port: form.port,
            username: form.username.isEmpty ? nil : form.username,
            secretRef: secretRef,
            countryCode: form.countryCode.isEmpty ? nil : form.countryCode,
            pinnedExitIP: existing?.pinnedExitIP)
        // Validate trước khi chạm Keychain: hồ sơ sai không được ghi đè
        // mật khẩu của proxy đang chạy.
        guard profile.isValid else {
            return (nil, "Hồ sơ proxy không hợp lệ. Kiểm tra máy chủ và cổng.")
        }
        let oldPassword = existing?.secretRef.flatMap { ref in
            (try? SGBusinessKeychain().get(account: ref))
                .flatMap { String(data: $0, encoding: .utf8) }
        }
        let credentialChanged = !form.password.isEmpty && form.password != oldPassword
        if credentialChanged, let secretRef {
            do {
                try SGBusinessKeychain().set(Data(form.password.utf8), account: secretRef)
                let readBack = try SGBusinessKeychain().get(account: secretRef)
                guard readBack == Data(form.password.utf8) else {
                    throw SGBusinessStorageError.keychainFailed(-1)
                }
            } catch {
                return (nil, "Không cất được mật khẩu proxy vào Keychain.")
            }
        }
        do {
            try proxyManager.upsert(profile)
        } catch {
            // Khôi phục mật khẩu cũ nếu manager từ chối sau khi đã ghi.
            if credentialChanged, let secretRef {
                if let oldPassword {
                    try? SGBusinessKeychain().set(Data(oldPassword.utf8), account: secretRef)
                } else {
                    SGBusinessKeychain().delete(account: secretRef)
                }
            }
            return (nil, "Hồ sơ proxy không hợp lệ. Kiểm tra máy chủ và cổng.")
        }
        if credentialChanged {
            // Cùng host/port/secretRef nhưng mật khẩu khác có thể là tài
            // khoản proxy/IP thoát khác: health cũ không còn bằng chứng.
            proxyManager.invalidateHealth(profileID: id)
        }
        guard let saved = proxyManager.profile(id: id) else {
            return (nil, "Không lưu được proxy.")
        }
        return (proxySummary(saved), nil)
    }

    public func deleteProxy(id: String) -> String? {
        let secretRef = proxyManager.profile(id: id)?.secretRef
        do {
            try proxyManager.removeProfile(id: id)
        } catch SGProxyError.profileInUse {
            return "Proxy đang gắn cho nick nên chưa xoá được. Gỡ gán khỏi nick trước để nick không chạy bằng IP thật."
        } catch {
            return "Không xoá được proxy."
        }
        if let secretRef { SGBusinessKeychain().delete(account: secretRef) }
        return nil
    }

    /// Gán/gỡ proxy cho nick, đồng bộ hồ sơ nick (proxyID) với manager để
    /// cổng gửi fail-closed không lệch trạng thái. Trả danh sách mới.
    public func assignProxy(profileID: String?, account: SGAccountKey) -> ([SGProxySummary]?, String?) {
        guard var record = coordinator.store.account(for: account) else {
            return (nil, "Không tìm thấy nick để gán proxy.")
        }
        if let profileID {
            guard let profile = proxyManager.profile(id: profileID) else {
                return (nil, "Không tìm thấy proxy.")
            }
            if account.platform == .zalo, profile.kind == .mtproto {
                return (nil, "MTProto chỉ dùng cho Telegram. Nick Zalo cần proxy HTTP hoặc SOCKS5.")
            }
            do { try proxyManager.assign(profileID: profileID, to: account) }
            catch { return (nil, "Không gán được proxy cho nick.") }
            record.proxyID = profileID
            record.allowsNoProxy = false
        } else {
            proxyManager.unassign(account: account)
            record.proxyID = nil
        }
        coordinator.store.upsertAccount(record)
        return (allProxySummaries(), nil)
    }

    public func resetProxyPin(id: String) -> (SGProxySummary?, String?) {
        do { try proxyManager.resetPinnedExitIP(profileID: id) }
        catch { return (nil, "Không xoá được ghim IP thoát.") }
        guard let profile = proxyManager.profile(id: id) else { return (nil, "Không tìm thấy proxy.") }
        return (proxySummary(profile), nil)
    }

    private static let consentRecordsKey = "consent.records.v1"

    /// Consent persist trong SQLite (safety_state), không còn UserDefaults:
    /// xoá nick/khách dọn được theo transaction và không lộ ngoài DB.
    /// Dữ liệu cũ ở UserDefaults được chuyển một lần rồi xoá.
    func loadConsentRecords() -> [SGConsentRecord] {
        if let records = sqliteStore.safetyValue([SGConsentRecord].self, forKey: Self.consentRecordsKey) {
            return records
        }
        guard let data = defaults.data(forKey: "sg.business.consent-records.v1") else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // Giải mã lỗi thì giữ nguyên dữ liệu cũ để còn khôi phục được:
        // xoá đi là mất cả các lần thu hồi đồng ý đã ghi.
        guard let legacy = try? decoder.decode([SGConsentRecord].self, from: data) else {
            return []
        }
        if !legacy.isEmpty {
            sqliteStore.setSafetyValue(legacy, forKey: Self.consentRecordsKey)
            // Chỉ xoá bản cũ khi bản mới đọc lại được trong SQLite.
            guard sqliteStore.safetyValue(
                [SGConsentRecord].self, forKey: Self.consentRecordsKey) != nil else {
                return legacy
            }
        }
        defaults.removeObject(forKey: "sg.business.consent-records.v1")
        return legacy
    }

    /// Ghi đồng ý/thu hồi theo khách + mục đích + nick. Khách đã opt-out
    /// thì không ghi đồng ý campaign (opt-out thắng mọi đồng ý).
    public func saveConsentRecord(_ record: SGConsentRecord) -> String? {
        guard let customer = coordinator.store.allCustomers().first(where: { $0.id == record.customerID }) else {
            return "Không tìm thấy khách hàng để ghi đồng ý."
        }
        if record.granted, customer.optedOut {
            return "Khách đã từ chối nhận tin nên không ghi đồng ý chiến dịch được."
        }
        var records = loadConsentRecords()
        records.removeAll {
            $0.customerID == record.customerID && $0.purpose == record.purpose
                && $0.account == record.account && $0.platform == record.platform
        }
        records.append(record)
        sqliteStore.setSafetyValue(records, forKey: Self.consentRecordsKey)
        guard sqliteStore.safetyValue(
            [SGConsentRecord].self, forKey: Self.consentRecordsKey) == records else {
            return "Chưa lưu được đồng ý/thu hồi vào cơ sở dữ liệu. Chưa coi thay đổi này là đã có hiệu lực; thử lại trước khi gửi chiến dịch."
        }
        return nil
    }

    /// Cổng proxy fail-closed cho campaign: nick có gắn proxy (trong hồ sơ
    /// hoặc proxy manager) thì proxy phải healthy còn hạn; hồ sơ ghi proxy
    /// mà manager không có assignment cũng chặn, không chạy IP thật.
    private func campaignProxyGate(account: SGAccountKey) -> Bool {
        let record = coordinator.store.account(for: account)
        let assigned = proxyManager.profile(for: account)
        if let recordedProxyID = record?.proxyID {
            guard assigned?.id == recordedProxyID else { return false }
            return proxyManager.canRun(account: account, requiresProxy: true)
        }
        if assigned != nil {
            // Manager có assignment nhưng hồ sơ nick không ghi: trạng thái
            // lệch, không tự suy diễn chạy không proxy hay dùng proxy đó.
            return false
        }
        if account.platform == .zalo {
            // Zalo chưa chọn proxy và chưa chọn rõ Không dùng proxy thì
            // đóng cổng ngay từ enqueue, không xếp job chờ lỗi lúc gửi.
            return record?.allowsNoProxy == true
        }
        return true
    }

    /// Cổng cuối ngay trước khi chạm mạng cho mọi kênh. Job campaign và
    /// automation có thể nằm hàng đợi lâu; consent/opt-out/kill switch/
    /// cờ module/tài khoản/proxy phải còn đúng tại thời điểm gửi.
    /// Tin người thật gửi tay không bị chặn bởi consent campaign, nhưng
    /// vẫn phải qua tài khoản/cờ nền tảng/proxy và kill switch tổng.
    func jobSendGate(_ job: SGJob) -> Bool {
        let flags = coordinator.flags
        guard !flags.killSwitch,
              flags.platformEnabled(job.account.platform),
              coordinator.store.account(for: job.account)?.canSend == true,
              campaignProxyGate(account: job.account) else {
            return false
        }
        let metadata = job.payload?.metadata ?? [:]
        if metadata["campaignID"] != nil {
            guard flags.campaigns,
                  let customerText = metadata["customerID"],
                  let customerID = UUID(uuidString: customerText),
                  let customer = coordinator.store.allCustomers().first(where: {
                      $0.id == customerID
                  }),
                  let recipientID = job.payload?.recipientID,
                  customer.identities.contains(where: {
                      $0.account == job.account && $0.remoteUserID == recipientID
                  }) else {
                return false
            }
            return SGConsentPolicy().canContact(
                customer: customer, purpose: .campaign,
                records: loadConsentRecords(), account: job.account)
        }
        if let source = metadata["automationSource"] {
            guard flags.automation else { return false }
            if source == "ai" && !flags.aiAutoReply { return false }
            if source.hasPrefix("rule-") {
                let ruleID = String(source.dropFirst("rule-".count))
                guard loadRules().contains(where: {
                    $0.id == ruleID && $0.enabled
                }) else { return false }
            }
            if let customerText = metadata["customerID"],
               let customerID = UUID(uuidString: customerText),
               !customerText.isEmpty,
               let customer = coordinator.store.allCustomers().first(where: {
                   $0.id == customerID
               }) {
                return SGConsentPolicy().canContact(
                    customer: customer, purpose: .reply,
                    records: loadConsentRecords(), account: job.account)
            }
        }
        return true
    }

    func drainCampaignAccount(_ account: SGAccountKey) {
        switch account.platform {
        case .telegram:
            drainTelegramJobs(account: account)
        case .zalo:
            drainZaloJobs(key: account)
        case .facebookPage:
            let page = SGFacebookPage(
                id: account.localAccountID,
                name: coordinator.store.account(for: account)?.displayName
                    ?? account.localAccountID,
                accountKey: account,
                tokenRef: SGFBOAuth.tokenRef(pageID: account.localAccountID))
            drainFacebookJobs(page: page)
        case .facebookPersonal:
            break
        }
    }

    /// Tạo campaign = lập kế hoạch + xếp job thật ngay, qua đủ kiểm tra
    /// kill switch/consent/opt-out/tài khoản/proxy/rate-limit ở coordinator.
    /// Không có khách đủ điều kiện thì campaign vẫn được lưu (tạm dừng)
    /// với total = 0, không giả vờ đã gửi.
    public func createCampaign(name: String, accountName: String, template: String) -> SGCampaignSummary? {
        // Tên hiển thị có thể trùng giữa các nick/nền tảng: trùng thì
        // không đoán nick gửi campaign.
        let matches = coordinator.store.allAccounts().filter { $0.displayName == accountName }
        guard matches.count == 1, let account = matches.first else {
            return nil
        }
        // Tạo campaign là hành động rõ ràng của người dùng: bật cờ campaign.
        // Kill switch vẫn chặn tuyệt đối ở coordinator.
        var flags = coordinator.flags
        flags.campaigns = true
        flags.enableConnectedPlatform(account.key.platform)
        if flags != coordinator.flags {
            self.flags = flags
        }
        var campaign = SGCampaign(name: name, template: template, account: account.key)
        let enqueued = planAndEnqueue(campaign: campaign)
        // Drain ngay mọi kênh; job giãn cách tương lai vẫn chờ tới giờ
        // hẹn ở lượt drain sau/đăng ký sender/listener.
        drainCampaignAccount(account.key)
        campaign.paused = enqueued == 0
        saveCampaign(campaign)
        return SGCampaignSummary(
            id: campaign.id.uuidString, name: name, accountName: accountName,
            sent: 0, total: enqueued, replies: 0, orders: 0, failures: 0,
            isRunning: enqueued > 0)
    }

    private func planAndEnqueue(campaign: SGCampaign) -> Int {
        let now = Date()
        let existing = campaignJobs(campaignID: campaign.id.uuidString)
        // Trần ngày chỉ tính job đã xếp/gửi hôm nay (không tính paused
        // chờ chạy tiếp hay job ngày trước), và người đã có job không
        // chiếm suất lập kế hoạch lần nữa.
        let alreadyToday = existing.filter {
            $0.state != .paused && $0.state != .cancelled
                && Calendar.current.isDate($0.createdAt, inSameDayAs: now)
        }.count
        let alreadyEnqueued = Set(existing.compactMap { $0.payload?.recipientID })
        let plan = SGCampaignPlanner.plan(
            campaign: campaign,
            customers: coordinator.store.allCustomers(),
            consentRecords: loadConsentRecords(),
            alreadySentToday: alreadyToday,
            now: now,
            alreadyEnqueuedRecipientIDs: alreadyEnqueued)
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
            // Chạy tiếp job đã tạm dừng (kiểm tra lại consent/opt-out/
            // proxy/rate-limit ở coordinator) rồi mới lập kế hoạch cho
            // khách chưa có job.
            _ = coordinator.resumePausedCampaignJobs(
                campaignID: id,
                consentRecords: loadConsentRecords(),
                proxyGate: { [weak self] account in
                    self?.campaignProxyGate(account: account) ?? false
                },
                spacingSeconds: campaign.spacingSeconds,
                now: Date())
            _ = planAndEnqueue(campaign: campaign)
            drainCampaignAccount(campaign.account)
        } else {
            campaign.paused = true
            saveCampaign(campaign)
            // Tạm dừng chứ không huỷ: huỷ làm idempotency key chết vĩnh
            // viễn và chạy tiếp không xếp lại được cho khách đó.
            for var job in campaignJobs(campaignID: id) where job.state == .queued {
                if job.transition(to: .paused) {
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
            onRefreshData: { [weak self] in self?.homeData() },
            onFlagsChanged: { [weak self] flags in self?.flags = flags; self?.persist() },
            onRulesChanged: { [weak self] rules in
                guard let self, let data = try? JSONEncoder().encode(rules) else { return }
                self.defaults.set(data, forKey: "sg.business.rules.v1")
                var engine = self.coordinator.automation
                engine.rules = rules
                self.coordinator.automation = engine
            },
            onAIConfigSaved: { [weak self] config, apiKey in
                guard let self else { return }
                var stored = config
                if stored.apiKeyRef == nil || stored.apiKeyRef?.isEmpty == true {
                    stored.apiKeyRef = "ai.\(config.provider.rawValue).api-key"
                }
                // Ghi và đọc lại key trước: Keychain lỗi thì không lưu cấu
                // hình mới rồi báo như đã kết nối.
                if !apiKey.isEmpty, let ref = stored.apiKeyRef {
                    do {
                        try SGBusinessKeychain().set(Data(apiKey.utf8), account: ref)
                        guard try SGBusinessKeychain().get(account: ref)
                            == Data(apiKey.utf8) else { return }
                    } catch {
                        return
                    }
                }
                guard let data = try? JSONEncoder().encode(stored) else { return }
                self.defaults.set(data, forKey: "sg.business.ai-config.v1")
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
                let health = await self.proxyManager.checkHealth(profileID: profileID, transport: SGProxyURLSessionProbe(passwordProvider: { profile in
                    guard let ref = profile.secretRef, let data = try? SGBusinessKeychain().get(account: ref) else { return nil }
                    return String(data: data, encoding: .utf8)
                }))
                _ = health
                guard let profile = self.proxyManager.profile(id: profileID) else { return nil }
                return self.proxySummary(profile)
            },
            onSaveProxy: { [weak self] form in
                guard let self else { return (nil, "Ứng dụng chưa sẵn sàng.") }
                return self.saveProxy(form)
            },
            onDeleteProxy: { [weak self] id in
                guard let self else { return "Ứng dụng chưa sẵn sàng." }
                return self.deleteProxy(id: id)
            },
            onAssignProxy: { [weak self] profileID, account in
                guard let self else { return (nil, "Ứng dụng chưa sẵn sàng.") }
                return self.assignProxy(profileID: profileID, account: account)
            },
            onResetProxyPin: { [weak self] id in
                guard let self else { return (nil, "Ứng dụng chưa sẵn sàng.") }
                return self.resetProxyPin(id: id)
            },
            onConsentChanged: { [weak self] record in
                guard let self else { return "Ứng dụng chưa sẵn sàng." }
                return self.saveConsentRecord(record)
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
                let backup = self.makeBusinessBackup()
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
                return self.restoreBusinessBackup(backup)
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
            onBeginZaloQR: { [weak self] name, proxyID, allowsNoProxy in
                guard let self else { return (nil, "Ứng dụng chưa sẵn sàng.") }
                return await self.beginZaloQR(name: name, proxyID: proxyID, allowsNoProxy: allowsNoProxy)
            },
            onPollZaloQR: { [weak self] key in
                guard let self else { return (nil, "Ứng dụng chưa sẵn sàng.") }
                return await self.pollZaloQR(key: key)
            },
            onRestartZaloQR: { [weak self] key in
                guard let self else { return (nil, "Ứng dụng chưa sẵn sàng.") }
                return await self.restartZaloQR(key: key)
            },
            onLogoutZalo: { [weak self] key in self?.logoutZalo(key: key) ?? "Ứng dụng chưa sẵn sàng." },
            onDeleteZaloAccount: { [weak self] key in self?.deleteZaloAccount(key: key) ?? "Ứng dụng chưa sẵn sàng." },
            onResolveJobIssue: { [weak self] jobID, resolution in
                guard let self else { return "Ứng dụng chưa sẵn sàng." }
                let issues = self.sqliteStore.jobs(account: nil, state: .unknown)
                    + self.sqliteStore.jobs(account: nil, state: .deadLetter)
                guard var job = issues.first(where: { $0.id == jobID }) else {
                    return "Tác vụ không còn trong danh sách cần xử lý."
                }
                // File media staged: đánh dấu đã gửi/xoá tác vụ thì
                // xoá file; đánh dấu chưa gửi giữ file để gửi lại tay
                // từ bong bóng chat; xếp lại chuyển ref sang job mới.
                let mediaChannel = job.payload?.channel
                let mediaRef = mediaChannel == .zaloMedia
                    || mediaChannel == .facebookMedia
                    ? job.payload?.attachmentRef : nil
                let removeStagedMedia = {
                    guard let mediaRef else { return }
                    if mediaChannel == .facebookMedia {
                        SGStagedMediaStore(
                            directoryName: "sg-facebook-media-outbox")
                            .remove(ref: mediaRef)
                    } else {
                        SGZaloMediaOutbox().remove(ref: mediaRef)
                    }
                }
                switch resolution {
                case .markSent:
                    guard job.transition(to: .succeeded) else { return "Tác vụ này không đánh dấu đã gửi được." }
                    job.updatedAt = Date()
                    self.sqliteStore.upsertJob(job)
                    removeStagedMedia()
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
                    if job.account.platform == .zalo {
                        self.drainZaloJobs(key: job.account)
                    } else if job.account.platform == .facebookPage {
                        let pageID = job.account.localAccountID
                        self.drainFacebookJobs(page: SGFacebookPage(
                            id: pageID, name: pageID,
                            accountKey: job.account,
                            tokenRef: SGFBOAuth.tokenRef(pageID: pageID)))
                    }
                case .delete:
                    self.sqliteStore.deleteJob(id: job.id)
                    removeStagedMedia()
                }
                return nil
            },
            onSaveOrder: { [weak self] order in
                self?.saveOrder(order) ?? .failure("Ứng dụng chưa sẵn sàng.")
            },
            onDeleteOrder: { [weak self] id in
                self?.deleteOrder(id: id) ?? .failure("Ứng dụng chưa sẵn sàng.")
            },
            onSavePayment: { [weak self] payment in
                self?.savePayment(payment) ?? .failure("Ứng dụng chưa sẵn sàng.")
            },
            onDeletePayment: { [weak self] id in
                self?.deletePayment(id: id) ?? .failure("Ứng dụng chưa sẵn sàng.")
            },
            onSaveShipment: { [weak self] shipment in
                self?.saveShipment(shipment) ?? .failure("Ứng dụng chưa sẵn sàng.")
            },
            onDeleteShipment: { [weak self] id in
                self?.deleteShipment(id: id) ?? .failure("Ứng dụng chưa sẵn sàng.")
            },
            onSaveAppointment: { [weak self] appointment in
                guard let self else { return .failure("Ứng dụng chưa sẵn sàng.") }
                return await self.saveAppointment(appointment)
            },
            onDeleteAppointment: { [weak self] id in
                self?.deleteAppointment(id: id) ?? .failure("Ứng dụng chưa sẵn sàng.")
            },
            onSaveCatalog: { [weak self] catalog in
                self?.saveCatalog(catalog) ?? .failure("Ứng dụng chưa sẵn sàng.")
            },
            onSaveBankAccount: { [weak self] config in
                self?.saveBankAccountConfig(config) ?? "Ứng dụng chưa sẵn sàng."
            },
            onSaveConnector: { [weak self] config, secret, webhookSecret in
                guard let self else { return ("Ứng dụng chưa sẵn sàng.", []) }
                let error = self.saveConnector(
                    config, secret: secret, webhookSecret: webhookSecret)
                return (error, self.connectorSummaries())
            },
            onDeleteConnector: { [weak self] id in
                guard let self else { return ("Ứng dụng chưa sẵn sàng.", []) }
                let error = self.deleteConnector(id: id)
                return (error, self.connectorSummaries())
            },
            onSyncConnector: { [weak self] id in
                guard let self else {
                    var summary = SGConnectorSyncSummary()
                    summary.isError = true
                    summary.message = "Ứng dụng chưa sẵn sàng."
                    return (summary, [], [], [])
                }
                let summary = await self.syncConnector(id: id)
                return (
                    summary, self.sqliteStore.allPayments(),
                    self.sqliteStore.allShipments(),
                    self.connectorSummaries())
            },
            onTestConnector: { [weak self] id, sampleTrackingCode in
                guard let self else {
                    var summary = SGConnectorSyncSummary()
                    summary.isError = true
                    summary.message = "Ứng dụng chưa sẵn sàng."
                    return summary
                }
                return await self.testConnector(
                    id: id, sampleTrackingCode: sampleTrackingCode)
            },
            onMergeCustomers: { [weak self] primaryID, secondaryID in
                self?.mergeCustomers(primaryID: primaryID, secondaryID: secondaryID)
                    ?? .failure("Ứng dụng chưa sẵn sàng.")
            },
            onImportCustomers: { [weak self] parsed in
                self?.importCustomers(parsed)
                    ?? SGCRMImportSummary(errors: ["Ứng dụng chưa sẵn sàng."])
            },
            chatActions: makeChatActions(),
            chatSendBlockedReason: { [weak self] summary in
                self?.chatSendBlockedReason(summary: summary)
            },
            groupTransportProvider: { [weak self] account in
                self?.groupTransport(for: account)
            },
            onGroupInviteReport: { [weak self] account, report in
                self?.recordGroupInviteReport(account: account, report: report)
            },
            groupConsentProvider: { [weak self] account in
                self?.groupConsentCustomerIDs(account: account) ?? []
            },
            groupCustomerIDProvider: { [weak self] account, remoteID in
                self?.groupCustomerID(account: account, remoteUserID: remoteID)
            },
            groupInvitedTodayProvider: { [weak self] account in
                self?.groupInvitedToday(account: account) ?? 0
            },
            onUnlockBusinessSuite: { [weak self] in
                guard let self else { return "Ứng dụng chưa sẵn sàng." }
                return await self.unlockBusinessSuite()
            },
            onSetAppLockEnabled: { [weak self] enabled in
                guard let self else { return "Ứng dụng chưa sẵn sàng." }
                return await self.setBusinessAppLock(enabled: enabled)
            },
            onPrivacySettingsChanged: { [weak self] settings in
                self?.updatePrivacySettings(settings)
            },
            onClearMediaCache: { [weak self] in
                self?.clearMediaCache()
            },
            onApplyHistoryRetention: { [weak self] in
                self?.applyHistoryRetentionNow()
            },
            onWipeAllBusinessData: { [weak self] confirmation in
                self?.wipeAllBusinessData(confirmation: confirmation)
                    ?? "Ứng dụng chưa sẵn sàng."
            },
            avatarImageDataProvider: { [weak self] summary in
                self?.cachedAvatarImage(summary: summary)
            },
            mediaThumbnailDataProvider: { [weak self] summary, url in
                self?.cachedMediaThumbnail(summary: summary, url: url)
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
            var flags = coordinator.flags
            flags.enableConnectedPlatform(.facebookPage)
            if flags != coordinator.flags { self.flags = flags }
            makeFacebookPageClient(page: page).markReconnected()
            persist()
            Task { [weak self] in _ = await self?.syncPushRegistration() }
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
                    var summary = normalized.summary
                    let customer = upsertFanpageCustomer(
                        page: page, psid: item.event.senderPSID,
                        name: item.event.senderName)
                    summary.customerID = customer?.id
                    applyInboxUpsert(summary)
                    let incoming = item.event.attachments.isEmpty
                        ? Self.chatContent(fromIncomingText: item.event.text)
                        : Self.chatContent(
                            caption: item.event.text,
                            attachments: item.event.attachments)
                    recordChatMessage(
                        conversation: summary.key, messageID: item.event.messageID,
                        text: incoming.text, isOutgoing: item.event.isFromPage,
                        senderName: item.event.senderName.isEmpty ? nil : item.event.senderName,
                        sentAt: normalized.event.receivedAt, kind: incoming.kind)
                    let route: SGAutomationRoute
                    if item.event.kind == .comment, let commentID = item.event.commentID,
                       !commentID.isEmpty {
                        route = .facebookPrivateReply(commentID: commentID)
                    } else {
                        route = .facebookMessage
                    }
                    _ = await automationExecutor.execute(
                        event: normalized.event, summary: summary,
                        customer: customer, consentRecords: loadConsentRecords(),
                        route: route, now: Date())
                    processed += 1
                    if !item.event.isFromPage {
                        _ = await pushNotifications.scheduleLocalNotification(
                            pageID: pageID,
                            pageName: page.name,
                            senderPSID: item.event.senderPSID,
                            senderName: item.event.senderName,
                            messageID: item.event.messageID,
                            preview: item.event.text,
                            kind: item.event.kind,
                            isFromPage: item.event.isFromPage)
                    }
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
        // Đăng ký lại với page_ids rỗng để relay ngừng push Page đã ngắt.
        Task { [weak self] in _ = await self?.syncPushRegistration() }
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
        // Relay/OAuth mang API key/token: không dùng shared session,
        // không cookie/cache, không redirect sang host khác hoặc http.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        let delegate = SGSameHostHTTPSRedirectDelegate(
            allowedHost: request.url?.host)
        let session = URLSession(
            configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard data.count <= 5 * 1024 * 1024 else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    // MARK: - APNs / thông báo

    private func pushRelayConfig() -> SGPushRelayConfig? {
        let summary = fanpageConnectionSummary()
        guard let relay = SGFanpageRelayConfig.normalizedRelayURL(summary.relayURL),
              let relayAPIKey = try? SGKeychainSecretStore().secret(ref: Self.relayAPIKeyRef),
              relayAPIKey.count >= 32 else {
            return nil
        }
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return SGPushRelayConfig(
            relayBaseURL: relay,
            relayAPIKey: relayAPIKey,
            pageIDs: summary.pageID.map { [$0] } ?? [],
            bundleID: bundleID,
            appVersion: version,
            environment: SGPushNotificationManager.currentEnvironment)
    }

    /// Xin quyền thông báo rồi đăng ký APNs. Gọi từ UI khi người dùng bật
    /// thông báo Fanpage hoặc sau khi kết nối Page thành công.
    @discardableResult
    public func requestNotificationPermissionAndRegister() async -> SGNotificationPermissionState {
        let state = await pushNotifications.requestAuthorizationAndRegister()
        if state == .authorized || state == .provisional || state == .ephemeral {
            _ = await syncPushRegistration()
        }
        return state
    }

    /// App delegate gốc chuyển tiếp device token vào đây.
    @discardableResult
    public func handleAPNSDeviceToken(_ deviceToken: Data) async -> String? {
        await pushNotifications.handleDeviceToken(deviceToken, config: pushRelayConfig())
    }

    public func handleAPNSRegistrationFailure(_ error: Error) {
        pushNotifications.handleRegistrationFailure(error)
    }

    @discardableResult
    public func syncPushRegistration() async -> String? {
        await pushNotifications.syncRegistration(config: pushRelayConfig())
    }

    /// Delegate thông báo gốc chuyển tiếp response khi người dùng bấm push.
    /// Trả route để UI mở đúng hội thoại; đồng thời kéo sự kiện relay về CRM.
    @discardableResult
    public func handleNotificationResponse(userInfo: [AnyHashable: Any]) -> SGNotificationRoute? {
        let route = pushNotifications.handleNotificationResponse(
            userInfo: userInfo,
            connectedPageID: fanpageConnectionSummary().pageID)
        if route != nil {
            Task { [weak self] in _ = await self?.pollFanpageEvents() }
        }
        return route
    }

    public func persist() {
        // Chỉ lưu cờ tính năng. Dữ liệu khách/tài khoản nằm trong SQLite;
        // không chụp snapshot plaintext vào UserDefaults nữa.
        saveFlags()
        defaults.removeObject(forKey: "sg.business.backup.v1")
        // Nạp rules đã lưu vào coordinator ngay từ đầu (trước đây rules chỉ
        // nằm trong UserDefaults, automation không bao giờ thấy).
        var engine = coordinator.automation
        engine.rules = loadRules()
        coordinator.automation = engine
        // Không tạo lại executor: rules/giờ làm việc/AI đều đọc qua
        // provider động, tạo lại chỉ làm mất hàng đợi theo hội thoại và
        // đua với lần thực thi đang chạy dở.
        restoreZaloListeners()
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


/// Chặn redirect đổi host hoặc hạ https xuống http cho request mang
/// API key/token. Delegate chỉ dùng trong một session ephemeral ngắn.
final class SGSameHostHTTPSRedirectDelegate: NSObject, URLSessionTaskDelegate {
    private let allowedHost: String?
    init(allowedHost: String?) { self.allowedHost = allowedHost }
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url,
              url.scheme == "https",
              let allowedHost,
              url.host == allowedHost else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

/// Avatar/thumbnail CDN có thể redirect sang host CDN khác nhưng
/// tuyệt đối không hạ https xuống http. Session vẫn giữ proxy của nick.
final class SGHTTPSRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(request.url?.scheme == "https" ? request : nil)
    }
}

/// Adapter Keychain cho cookie/secretKey/session metadata của nick Zalo.
public struct SGZaloKeychainSecretStore: SGZaloSecretStore {
    private let keychain = SGBusinessKeychain()
    public init() {}
    public func zaloSecret(forRef ref: String) throws -> Data? {
        try keychain.get(account: ref)
    }
    public func setZaloSecret(_ data: Data, forRef ref: String) throws {
        try keychain.set(data, account: ref)
    }
    public func deleteZaloSecret(forRef ref: String) {
        keychain.delete(account: ref)
    }
}
