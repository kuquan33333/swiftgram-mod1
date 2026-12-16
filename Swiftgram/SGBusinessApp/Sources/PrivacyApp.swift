import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif
#if canImport(UIKit)
import UIKit
#endif
import SGBusinessCore
import SGBusinessStorage
import SGBusinessUI
import SGUnifiedInbox
import SGZaloWeb

/// Quản lý quyền riêng tư Business Suite ở tầng app: cài đặt bền vững,
/// xác thực Face ID/Touch ID/mật mã (LocalAuthentication), che màn hình
/// đa nhiệm (lớp phủ UIKit). Quyết định khoá/che nằm ở SGPrivacyPolicy
/// (SGBusinessCore, test được trên Linux); file này chỉ thực thi và
/// mọi API hệ thống đều guard canImport để parse được ngoài iOS.
public final class SGBusinessPrivacyManager: @unchecked Sendable {
    private static let settingsKey = "sg.business.privacy.v1"

    private let defaults: UserDefaults
    private let lock = NSLock()
    private var _settings: SGPrivacySettings
    private var lastUnlockedAt: Date?
    private var backgroundedAt: Date?
    #if canImport(UIKit)
    private var observers: [NSObjectProtocol] = []
    private var coverView: UIView?
    #endif

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.settingsKey),
           let decoded = try? JSONDecoder().decode(SGPrivacySettings.self, from: data) {
            _settings = decoded.normalized()
        } else {
            _settings = SGPrivacySettings()
        }
        installCoverObservers()
    }

    deinit {
        #if canImport(UIKit)
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        #endif
    }

    public var settings: SGPrivacySettings {
        lock.lock(); defer { lock.unlock() }
        return _settings
    }

    /// Lưu cài đặt (đã kẹp trần cache). Bật/tắt khoá đi đường riêng
    /// setAppLockEnabled vì phải xác thực trước; hàm này giữ nguyên
    /// trạng thái khoá hiện tại để một lần lưu cài đặt khác không âm
    /// thầm tắt khoá.
    @discardableResult
    public func updateSettings(_ newSettings: SGPrivacySettings) -> SGPrivacySettings {
        lock.lock()
        var merged = newSettings.normalized()
        merged.appLockEnabled = _settings.appLockEnabled
        _settings = merged
        lock.unlock()
        persist()
        refreshCover()
        return merged
    }

    private func persist() {
        let current = settings
        if let data = try? JSONEncoder().encode(current) {
            defaults.set(data, forKey: Self.settingsKey)
        }
    }

    /// Sau xoá toàn bộ dữ liệu: cài đặt về mặc định trong bộ nhớ và
    /// không ghi lại (khoá UserDefaults đã bị xoá cùng dữ liệu).
    public func resetAfterWipe() {
        lock.lock()
        _settings = SGPrivacySettings()
        lastUnlockedAt = nil
        backgroundedAt = nil
        lock.unlock()
        refreshCover()
    }

    // MARK: - Khoá

    /// Vào Business Suite lúc này có phải xác thực không.
    public func lockRequiredAtEntry(now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return SGPrivacyPolicy.requiresUnlock(
            settings: _settings,
            lastUnlockedAt: lastUnlockedAt,
            backgroundedAt: backgroundedAt,
            now: now)
    }

    /// Ghi nhận app rời tiền cảnh để tính lockDelay từ lúc rời, không
    /// tính từ lần mở khoá (người dùng dùng lâu rồi mới rời vẫn được
    /// đủ thời gian ân hạn).
    public func noteBackgrounded(at date: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        if backgroundedAt == nil { backgroundedAt = date }
    }

    private func noteUnlocked(at date: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        lastUnlockedAt = date
        backgroundedAt = nil
    }

    /// Loại xác thực máy dùng được: "Face ID"/"Touch ID"/"mật mã máy",
    /// nil khi máy chưa đặt mật mã hoặc không xác thực được — khi đó
    /// giao diện không cho bật khoá để tránh tự khoá mình ở ngoài.
    public func authenticationLabel() -> String? {
        #if canImport(LocalAuthentication)
        let context = LAContext()
        var error: NSError?
        if context.canEvaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics, error: &error) {
            switch context.biometryType {
            case .faceID: return "Face ID"
            case .touchID: return "Touch ID"
            default: return "sinh trắc học"
            }
        }
        if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) {
            return "mật mã máy"
        }
        return nil
        #else
        return nil
        #endif
    }

    /// Xác thực mở khoá Business Suite. Trả nil khi thành công, chuỗi
    /// lỗi tiếng Việt khi thất bại/huỷ. Dùng deviceOwnerAuthentication:
    /// Face ID/Touch ID trước, sai/huỷ sinh trắc thì iOS cho nhập mật
    /// mã máy — không tự chế mã PIN riêng yếu hơn mật mã hệ thống.
    public func authenticate(reason: String) async -> String? {
        #if canImport(LocalAuthentication)
        let context = LAContext()
        context.localizedFallbackTitle = "Nhập mật mã"
        var policyError: NSError?
        guard context.canEvaluatePolicy(
            .deviceOwnerAuthentication, error: &policyError) else {
            return Self.authenticationErrorText(policyError)
        }
        let result: Result<Bool, Error> = await withCheckedContinuation { continuation in
            context.evaluatePolicy(
                .deviceOwnerAuthentication, localizedReason: reason
            ) { success, error in
                if success {
                    continuation.resume(returning: .success(true))
                } else {
                    continuation.resume(returning: .failure(
                        error ?? LAError(.authenticationFailed)))
                }
            }
        }
        switch result {
        case .success:
            noteUnlocked()
            refreshCover()
            return nil
        case .failure(let error):
            return Self.authenticationErrorText(error as NSError)
        }
        #else
        return "Máy này không hỗ trợ xác thực Face ID/mật mã cho Business Suite."
        #endif
    }

    /// Bật/tắt khoá đều phải xác thực thành công trước: bật khi máy
    /// chưa có mật mã sẽ tự khoá mình ở ngoài, tắt mà không xác thực
    /// thì ai cầm máy cũng tắt được khoá.
    public func setAppLockEnabled(_ enabled: Bool) async -> String? {
        if enabled, authenticationLabel() == nil {
            return "Hãy đặt mật mã cho máy (và bật Face ID/Touch ID nếu có) trước khi bật khoá Business Suite."
        }
        if let error = await authenticate(
            reason: enabled
                ? "Xác thực để bật khoá Business Suite"
                : "Xác thực để tắt khoá Business Suite") {
            return error
        }
        // NSLock.lock() không dùng trực tiếp trong ngữ cảnh async
        // (lỗi biên dịch warnings-as-errors): khoá trong closure đồng bộ.
        let applyLockState: () -> Void = { [self] in
            lock.lock()
            defer { lock.unlock() }
            _settings.appLockEnabled = enabled
        }
        applyLockState()
        persist()
        refreshCover()
        return nil
    }

    #if canImport(LocalAuthentication)
    private static func authenticationErrorText(_ error: NSError?) -> String {
        guard let error, error.domain == LAErrorDomain,
              let code = LAError.Code(rawValue: error.code) else {
            return "Chưa xác thực được. Thử lại."
        }
        switch code {
        case .userCancel, .systemCancel, .appCancel:
            return "Đã huỷ xác thực."
        case .authenticationFailed:
            return "Xác thực không khớp. Thử lại hoặc nhập mật mã máy."
        case .userFallback:
            return "Hãy nhập mật mã máy để mở khoá."
        case .biometryLockout:
            return "Face ID/Touch ID đang tạm khoá sau nhiều lần sai. Nhập mật mã máy để mở."
        case .biometryNotEnrolled, .biometryNotAvailable:
            return "Máy chưa bật Face ID/Touch ID. Nhập mật mã máy, hoặc bật sinh trắc học trong Cài đặt của máy."
        case .passcodeNotSet:
            return "Máy chưa đặt mật mã. Hãy đặt mật mã trong Cài đặt của máy trước."
        case .notInteractive:
            return "Chưa xác thực được lúc này. Mở lại Business Suite rồi thử lại."
        default:
            return "Chưa xác thực được. Thử lại."
        }
    }
    #endif

    // MARK: - Che màn hình đa nhiệm

    /// Cài quan sát vòng đời app một lần. Che ngay khi sắp rời tiền
    /// cảnh (willResignActive) — trước lúc iOS chụp ảnh cho màn hình
    /// đa nhiệm — và gỡ che khi quay lại tiền cảnh.
    private func installCoverObservers() {
        #if canImport(UIKit)
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.noteBackgrounded()
            self.showCoverIfNeeded(visibility: .inactive)
        })
        observers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.showCoverIfNeeded(visibility: .background)
        })
        observers.append(center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.hideCover()
        })
        #endif
    }

    /// Cài đặt đổi giữa lúc app đang bị che (hiếm) thì vẽ lại đúng
    /// quyết định mới; đang ở tiền cảnh thì không hiện che.
    private func refreshCover() {
        #if canImport(UIKit)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if UIApplication.shared.applicationState == .active {
                self.hideCover()
            } else {
                self.showCoverIfNeeded(visibility: .inactive)
            }
        }
        #endif
    }

    #if canImport(UIKit)
    private func showCoverIfNeeded(visibility: SGAppVisibility) {
        let current = settings
        // Đang bật khoá thì luôn che khi rời tiền cảnh, kể cả còn trong
        // thời gian ân hạn mở khoá: ảnh đa nhiệm không được lộ CRM.
        guard SGPrivacyPolicy.shouldCover(
            settings: current, visibility: visibility,
            isLocked: current.appLockEnabled) else {
            hideCover()
            return
        }
        guard coverView == nil,
              let window = Self.keyWindow() else { return }
        let cover = UIView(frame: window.bounds)
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.backgroundColor = .systemBackground
        cover.isAccessibilityElement = true
        cover.accessibilityLabel = "Nội dung đã được che để bảo vệ quyền riêng tư"

        let icon = UIImageView(image: UIImage(systemName: "lock.shield.fill"))
        icon.tintColor = .secondaryLabel
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.text = "Business Suite"
        label.font = .preferredFont(forTextStyle: .headline)
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        cover.addSubview(icon)
        cover.addSubview(label)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: cover.centerYAnchor, constant: -24),
            icon.widthAnchor.constraint(equalToConstant: 56),
            icon.heightAnchor.constraint(equalToConstant: 56),
            label.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
            label.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 12),
        ])
        window.addSubview(cover)
        coverView = cover
    }

    private func hideCover() {
        coverView?.removeFromSuperview()
        coverView = nil
    }

    private static func keyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            if let key = scene.windows.first(where: { $0.isKeyWindow }) {
                return key
            }
        }
        return scenes.first?.windows.first
    }
    #endif
}

// MARK: - SGBusinessApp: quyền riêng tư, cache, retention, xoá toàn bộ

extension SGBusinessApp {
    public func privacySummary() -> SGPrivacySummary {
        SGPrivacySummary(
            settings: privacyManager.settings,
            cacheUsage: mediaCache.usage(),
            authenticationLabel: privacyManager.authenticationLabel(),
            lockRequiredAtEntry: privacyManager.lockRequiredAtEntry())
    }

    /// Lưu cài đặt quyền riêng tư và áp dụng ngay: trần cache mới dọn
    /// LRU ngay, retention mới dọn lịch sử ngay (nếu chọn 30/90).
    /// Bật/tắt khoá không đi đường này (xem setBusinessAppLock).
    @discardableResult
    public func updatePrivacySettings(
        _ newSettings: SGPrivacySettings
    ) -> SGPrivacySummary {
        let saved = privacyManager.updateSettings(newSettings)
        mediaCache.setLimitBytes(saved.mediaCacheLimitBytes)
        if let cutoff = saved.historyRetention.cutoff(now: Date()) {
            sqliteStore.pruneHistory(before: cutoff)
            reloadInboxFromStore()
        }
        return privacySummary()
    }

    public func setBusinessAppLock(enabled: Bool) async -> String? {
        await privacyManager.setAppLockEnabled(enabled)
    }

    /// Mở khoá tại cổng vào Business Suite.
    public func unlockBusinessSuite() async -> String? {
        await privacyManager.authenticate(
            reason: "Xác thực để mở Business Suite")
    }

    @discardableResult
    public func clearMediaCache() -> SGPrivacySummary {
        mediaCache.clearAll()
        return privacySummary()
    }

    /// Dọn lịch sử ngay theo retention đã chọn; trả số đã xoá để giao
    /// diện báo đúng, không báo chung chung.
    @discardableResult
    public func applyHistoryRetentionNow() -> SGHistoryPruneResult {
        guard let cutoff = privacyManager.settings.historyRetention
            .cutoff(now: Date()) else {
            return SGHistoryPruneResult()
        }
        let result = sqliteStore.pruneHistory(before: cutoff)
        if result.conversations > 0 { reloadInboxFromStore() }
        return result
    }

    /// Nạp lại hộp thư chung từ SQLite sau khi dọn/xoá lịch sử để dòng
    /// hội thoại đã xoá không sống tiếp trong bộ nhớ.
    func reloadInboxFromStore() {
        inboxLock.lock()
        defer { inboxLock.unlock() }
        inboxStore = SGUnifiedInboxStore()
        chatTabAttachment = SGChatTabAttachment()
        let summaries = coordinator.store.conversations(platform: nil)
        inboxStore.apply(summaries.map(SGInboxChange.upsert))
        chatTabAttachment.apply(summaries.map(SGInboxChange.upsert))
        chatTabAttachment.setHasExternalAccounts(hasExternalBusinessAccountsLocked())
    }

    /// API cũ chỉ có khoá, không biết avatar thuộc nick nào nên chỉ đọc
    /// cache. Tải mạng bằng IP thật có thể lộ IP của nick gắn proxy.
    public func cachedAvatarImage(key: String) -> Data? {
        mediaCache.data(key: key, kind: .avatar)
    }

    /// Avatar theo đúng hội thoại/nick: Zalo đi qua cấu hình proxy của
    /// nick hoặc lựa chọn Không dùng proxy đã ghi rõ; kênh khác dùng
    /// session ephemeral không cookie/cache. Trượt cache tải nền, giao
    /// diện hiện chữ cái đầu trong lúc chờ.
    public func cachedAvatarImage(summary: SGConversationSummary) -> Data? {
        guard let key = summary.avatarCacheKey, !key.isEmpty else { return nil }
        if let data = mediaCache.data(key: key, kind: .avatar) {
            return data
        }
        guard let url = URL(string: key), url.scheme == "https",
              url.host != nil, url.user == nil, url.password == nil else {
            return nil
        }
        fetchImageInBackground(
            cacheKey: key, kind: .avatar, url: url,
            account: summary.key.account, maxBytes: 2 * 1024 * 1024)
        return nil
    }

    /// Thumbnail media đến theo đúng nick/Page, cùng cổng proxy và trần
    /// cache như avatar. Không cấp provider thì UI hiện placeholder,
    /// không tự tải thẳng CDN bằng session hệ thống.
    public func cachedMediaThumbnail(
        summary: SGConversationSummary, url: URL
    ) -> Data? {
        guard url.scheme == "https", url.host != nil,
              url.user == nil, url.password == nil else { return nil }
        let key = "thumbnail|\(summary.key.account)|\(url.absoluteString)"
        if let data = mediaCache.data(key: key, kind: .media) {
            return data
        }
        fetchImageInBackground(
            cacheKey: key, kind: .media, url: url,
            account: summary.key.account, maxBytes: 5 * 1024 * 1024)
        return nil
    }

    private func fetchImageInBackground(
        cacheKey: String, kind: SGMediaCacheKind, url: URL,
        account: SGAccountKey, maxBytes: Int
    ) {
        let fetchKey = "\(kind.rawValue)|\(account)|\(cacheKey)"
        avatarFetchLock.lock()
        let alreadyFetching = avatarFetchInFlight.contains(fetchKey)
        if !alreadyFetching { avatarFetchInFlight.insert(fetchKey) }
        avatarFetchLock.unlock()
        guard !alreadyFetching else { return }
        let cache = mediaCache
        let proxyManager = self.proxyManager
        let store = coordinator.store
        Task.detached(priority: .utility) { [weak self] in
            defer { self?.finishAvatarFetch(key: fetchKey) }
            let configuration: URLSessionConfiguration
            if account.platform == .zalo {
                guard let zaloConfiguration = try? Self.zaloURLSessionConfiguration(
                    accountKey: account, proxyManager: proxyManager, store: store)
                else { return }
                configuration = zaloConfiguration
            } else {
                configuration = URLSessionConfiguration.ephemeral
                configuration.httpCookieStorage = nil
                configuration.httpShouldSetCookies = false
                configuration.urlCache = nil
                configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
                configuration.timeoutIntervalForRequest = 30
                configuration.timeoutIntervalForResource = 60
            }
            let session = URLSession(
                configuration: configuration,
                delegate: SGHTTPSRedirectDelegate(),
                delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            guard let (fileURL, response) = try? await session.download(from: url),
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else { return }
            if let contentType = http.value(forHTTPHeaderField: "Content-Type")?
                .lowercased(),
               !contentType.hasPrefix("image/") {
                return
            }
            let size = (try? FileManager.default.attributesOfItem(
                atPath: fileURL.path)[.size] as? NSNumber)?.intValue ?? 0
            guard size > 0, size <= maxBytes,
                  let data = try? Data(contentsOf: fileURL),
                  !data.isEmpty, data.count <= maxBytes else { return }
            cache.store(data, key: cacheKey, kind: kind)
        }
    }

    /// Gỡ khoá avatar khỏi tập đang tải dưới lock, ngữ cảnh đồng bộ
    /// (gọi từ defer trong Task async không chạm NSLock trực tiếp).
    func finishAvatarFetch(key: String) {
        avatarFetchLock.lock()
        defer { avatarFetchLock.unlock() }
        avatarFetchInFlight.remove(key)
    }

    /// Xoá TOÀN BỘ dữ liệu Business Suite trên máy này: dừng listener,
    /// xoá SQLite (secure_delete + VACUUM), mọi khoá UserDefaults
    /// sg.business.*, mọi bí mật Keychain của Business, cache
    /// avatar/media, và trạng thái trong bộ nhớ (hộp thư, proxy, cờ,
    /// luật tự động hoá, cài đặt quyền riêng tư về mặc định).
    ///
    /// Không xoá: tài khoản/dữ liệu Telegram gốc, dữ liệu trên
    /// Zalo/Facebook/relay/AI, tệp sao lưu người dùng tự lưu nơi khác.
    /// Trả nil khi xong, chuỗi lỗi khi chưa xoá được (không báo xong giả).
    public func wipeAllBusinessData(confirmation: String) -> String? {
        guard SGBusinessDataWipe.isConfirmationValid(confirmation) else {
            return "Gõ đúng \(SGBusinessDataWipe.confirmationPhrase) để xác nhận xoá toàn bộ dữ liệu Business."
        }
        // Dừng tự động hoá trước: kill switch chặn lượt chạy mới trong
        // lúc xoá, tránh ghi ngược dữ liệu sau khi đã xoá.
        var stoppedFlags = coordinator.flags
        stoppedFlags.killSwitch = true
        coordinator.flags = stoppedFlags

        // Dừng phiên/listener Zalo và xoá bí mật phiên của từng nick.
        for (key, transport) in zaloRuntime.transports {
            transport.logout()
            zaloRuntime.finishDraining(key)
        }
        zaloRuntime.clients.removeAll()
        zaloRuntime.transports.removeAll()
        pendingPageOptions = []
        pendingPageOptionsExpiresAt = nil

        // Proxy trong bộ nhớ: gỡ gán rồi xoá hồ sơ (snapshot ghi xuống
        // SQLite sẽ bị xoá cùng DB ngay sau đó).
        for profile in proxyManager.profiles {
            for account in proxyManager.accounts(using: profile.id) {
                proxyManager.unassign(account: account)
            }
            try? proxyManager.removeProfile(id: profile.id)
        }

        guard sqliteStore.wipeAllBusinessData() else {
            return "Chưa xoá được cơ sở dữ liệu Business trên máy. Thử lại; nếu vẫn lỗi, xoá ứng dụng sẽ xoá dữ liệu cục bộ theo cơ chế iOS."
        }

        for key in SGBusinessDataWipe.defaultsKeysToRemove(
            from: Array(defaults.dictionaryRepresentation().keys)) {
            defaults.removeObject(forKey: key)
        }
        SGBusinessKeychain().deleteAll()
        mediaCache.clearAll()
        // File media staged chờ gửi cũng là dữ liệu Business trên máy.
        SGZaloMediaOutbox().removeAll()
        SGStagedMediaStore(directoryName: "sg-facebook-media-outbox")
            .removeAll()

        // Trạng thái trong bộ nhớ về như mới: không để khách/hội thoại
        // cũ hiện tiếp từ RAM sau khi đĩa đã sạch.
        coordinator.flags = SGFeatureFlags()
        var engine = coordinator.automation
        engine.rules = []
        coordinator.automation = engine
        privacyManager.resetAfterWipe()
        reloadInboxFromStore()
        return nil
    }
}
