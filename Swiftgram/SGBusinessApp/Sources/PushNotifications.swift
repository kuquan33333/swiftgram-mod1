import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SGBusinessCore
import SGBusinessUI
import SGFacebookPage
#if canImport(UserNotifications)
import UserNotifications
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Đích mở hội thoại khi người dùng bấm thông báo Fanpage.
/// Tầng TelegramUI/UI chỉ cần nhận route này; module Business không tự
/// chiếm delegate thông báo của Swiftgram gốc.
public struct SGNotificationRoute: Codable, Equatable, Sendable {
    public var conversation: SGConversationKey
    public var messageID: String
    public var kind: String
    /// Lúc người dùng bấm thông báo. Optional để route pending ghi bởi
    /// bản cũ (chưa có trường này) vẫn decode được; route cũ không có
    /// mốc thời gian thì coi như hết hạn, không mở bất ngờ sau nâng cấp.
    public var createdAt: Date?

    public init(
        conversation: SGConversationKey, messageID: String, kind: String,
        createdAt: Date? = nil
    ) {
        self.conversation = conversation
        self.messageID = messageID
        self.kind = kind
        self.createdAt = createdAt
    }

    public init(push: SGFBRelayPush) {
        self.init(
            conversation: SGConversationKey(
                account: SGAccountKey(
                    platform: .facebookPage,
                    localAccountID: push.pageID
                        .trimmingCharacters(in: .whitespacesAndNewlines)),
                remoteConversationID: push.senderPSID
                    .trimmingCharacters(in: .whitespacesAndNewlines)),
            messageID: push.messageID,
            kind: push.kind.rawValue)
    }

    /// Route pending chỉ còn giá trị mở tự động trong thời gian ngắn
    /// sau khi bấm (mở lạnh app/root chưa sẵn sàng). Quá hạn thì bỏ,
    /// tránh app tự nhảy vào hội thoại cũ ở lần mở sau.
    public func isFresh(now: Date = Date(), maxAge: TimeInterval = 600) -> Bool {
        guard let createdAt else { return false }
        let age = now.timeIntervalSince(createdAt)
        return age >= -60 && age <= maxAge
    }
}

/// Phân giải route thông báo thành tóm tắt hội thoại để mở.
///
/// Nguyên tắc đúng tài khoản: chỉ khớp khoá đầy đủ
/// (nền tảng + tài khoản + hội thoại), không bao giờ khớp riêng mã
/// hội thoại — cùng một PSID/UID dưới hai nick là hai hội thoại khác
/// nhau. Route Fanpage phải khớp Page đang kết nối tại thời điểm mở
/// (route pending của Page đã ngắt/đổi Page bị bỏ). Tài khoản đã đăng
/// xuất/xoá thì không mở. Push Fanpage có thể tới trước khi poll relay
/// tạo tóm tắt nên trường hợp đó dựng tóm tắt tạm đúng khoá để mở
/// thẳng hội thoại, lịch sử/gửi tin vẫn theo khoá đó.
public enum SGNotificationRouteResolver {
    public static func summary(
        for route: SGNotificationRoute,
        accounts: [SGBusinessAccount],
        conversations: [SGConversationSummary],
        connectedPageID: String?,
        now: Date = Date()
    ) -> SGConversationSummary? {
        let accountID = route.conversation.account.localAccountID
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let remoteID = route.conversation.remoteConversationID
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !accountID.isEmpty, !remoteID.isEmpty else { return nil }
        let key = SGConversationKey(
            account: SGAccountKey(
                platform: route.conversation.account.platform,
                localAccountID: accountID),
            remoteConversationID: remoteID)

        if key.account.platform == .facebookPage {
            let pageID = connectedPageID?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !pageID.isEmpty, pageID == accountID else { return nil }
        }
        if key.account.platform == .telegram {
            guard let peerID = Int64(remoteID), peerID != 0 else { return nil }
        }

        let account = accounts.first(where: { $0.key == key.account })
        if let account, account.state == .loggedOut { return nil }
        if let existing = conversations.first(where: { $0.key == key }) {
            return existing
        }
        // Chưa có tóm tắt: chỉ dựng tạm khi tài khoản còn tồn tại,
        // riêng Fanpage đã kiểm chứng Page đang kết nối ở trên nên
        // push tới trước poll vẫn mở đúng hội thoại.
        guard account != nil || key.account.platform == .facebookPage else {
            return nil
        }
        let title: String
        switch key.account.platform {
        case .facebookPage, .facebookPersonal: title = "Khách Facebook"
        case .zalo: title = "Khách Zalo"
        case .telegram: title = "Khách Telegram"
        }
        return SGConversationSummary(
            key: key,
            kind: key.account.platform == .facebookPage ? .pageInbox : .direct,
            title: title,
            lastMessageAt: now,
            unreadCount: 1,
            needsReply: true)
    }
}

/// Kết quả xin mở một hội thoại qua cổng chống push đúp.
public enum SGConversationOpenClaim: Equatable, Sendable {
    case open
    /// Cùng hội thoại vừa được mở (chạm nhanh hai lần, response thông
    /// báo bị chuyển tiếp đúp, pending + callback cùng bắn).
    case duplicateSameConversation
    /// Hội thoại khác nhưng đang trong cửa sổ chuyển cảnh của lần mở
    /// trước; thử lại sau `retryAfter` giây thay vì push chồng.
    case busy(retryAfter: TimeInterval)
}

/// Cổng chống push đúp controller khi chạm nhanh.
///
/// Chỉ dựa vào thời gian (không khoá trạng thái chờ pop) nên không
/// bao giờ kẹt vĩnh viễn: cùng hội thoại bị chặn trong
/// `sameConversationWindow`, mọi hội thoại bị chặn trong
/// `transitionWindow` ngắn của animation push. Mở lại có chủ đích sau
/// khi quay lại vẫn qua được khi hết cửa sổ. Đồng hồ hệ thống nhảy
/// lùi thì coi như hết hạn, không chặn oan.
public final class SGConversationOpenGate: @unchecked Sendable {
    private let lock = NSLock()
    private let sameConversationWindow: TimeInterval
    private let transitionWindow: TimeInterval
    private var lastKey: SGConversationKey?
    private var lastClaimedAt: Date?

    public init(
        sameConversationWindow: TimeInterval = 1.0,
        transitionWindow: TimeInterval = 0.7
    ) {
        self.sameConversationWindow = max(0, sameConversationWindow)
        self.transitionWindow = max(0, transitionWindow)
    }

    public func claim(
        _ key: SGConversationKey, now: Date = Date()
    ) -> SGConversationOpenClaim {
        lock.lock()
        defer { lock.unlock() }
        if let lastKey, let lastClaimedAt {
            let elapsed = now.timeIntervalSince(lastClaimedAt)
            if elapsed >= 0 {
                if lastKey == key, elapsed < sameConversationWindow {
                    return .duplicateSameConversation
                }
                if elapsed < transitionWindow {
                    return .busy(retryAfter: transitionWindow - elapsed)
                }
            }
        }
        lastKey = key
        lastClaimedAt = now
        return .open
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        lastKey = nil
        lastClaimedAt = nil
    }
}

public enum SGNotificationPermissionState: String, Sendable, Equatable {
    case notDetermined
    case denied
    case authorized
    case provisional
    case ephemeral
    case unavailable
}

public struct SGPushRelayConfig: Sendable, Equatable {
    public var relayBaseURL: URL
    public var relayAPIKey: String
    public var pageIDs: [String]
    public var bundleID: String
    public var appVersion: String
    public var environment: SGAPNSEnvironment

    public init(
        relayBaseURL: URL, relayAPIKey: String, pageIDs: [String],
        bundleID: String, appVersion: String, environment: SGAPNSEnvironment
    ) {
        self.relayBaseURL = relayBaseURL
        self.relayAPIKey = relayAPIKey
        self.pageIDs = pageIDs
        self.bundleID = bundleID
        self.appVersion = appVersion
        self.environment = environment
    }

    public var isComplete: Bool {
        relayBaseURL.scheme == "https" && relayAPIKey.count >= 32 && !bundleID.isEmpty
    }
}

/// Quản lý thông báo tầng app.
///
/// Giới hạn quan trọng: class này KHÔNG tự gán
/// `UNUserNotificationCenter.current().delegate` và không thay
/// UIApplicationDelegate của Swiftgram/Telegram, vì làm vậy có thể phá
/// thông báo Telegram gốc. App delegate hiện hữu chỉ cần chuyển tiếp:
/// - didRegisterForRemoteNotificationsWithDeviceToken -> handleDeviceToken
/// - didFailToRegisterForRemoteNotificationsWithError -> handleRegistrationFailure
/// - UNUserNotificationCenter didReceive response -> handleNotificationResponse
/// - willPresent -> presentationOptions(for:) nếu muốn hiện banner khi app mở
///
/// Push thật còn phụ thuộc entitlement `aps-environment`, provisioning/
/// chứng chỉ ký thật và APNs key trên relay. Bản ESign ký lại khác team có
/// thể bị cắt entitlement hoặc token thuộc môi trường khác; khi đó iOS sẽ
/// báo lỗi đăng ký hoặc relay gửi push không tới. Local notification chỉ
/// hoạt động khi app còn sống và đã được cấp quyền.
public final class SGPushNotificationManager: @unchecked Sendable {
    private let defaults: UserDefaults
    private let lock = NSLock()
    private let tokenKey = "sg.business.push.device-token-hex.v1"
    private let pendingRouteKey = "sg.business.push.pending-route.v1"
    private let localDedupeKey = "sg.business.push.local-dedupe.v1"
    private let lastErrorKey = "sg.business.push.last-error.v1"
    private let registeredFingerprintKey = "sg.business.push.registered-fingerprint.v1"

    /// UI/TelegramUI gắn callback để mở đúng hội thoại. Nếu chưa gắn,
    /// route được lưu bền vững và lấy bằng `consumePendingRoute()`.
    /// Truy cập qua lock vì response thông báo có thể tới từ luồng
    /// khác luồng gắn callback lúc root khởi tạo.
    private var openHandler: ((SGNotificationRoute) -> Void)?
    private var openHandlerToken: UUID?

    public var onOpenConversation: ((SGNotificationRoute) -> Void)? {
        get { withLock { openHandler } }
        set {
            withLock {
                openHandler = newValue
                openHandlerToken = nil
            }
        }
    }

    /// Gắn callback kèm token sở hữu: integration cũ bị thay (đổi nick/
    /// dựng lại root) gỡ callback bằng token của nó sẽ không xoá nhầm
    /// callback integration mới vừa gắn.
    @discardableResult
    public func installOnOpenConversation(
        _ handler: @escaping (SGNotificationRoute) -> Void
    ) -> UUID {
        let token = UUID()
        withLock {
            openHandler = handler
            openHandlerToken = token
        }
        return token
    }

    public func removeOnOpenConversation(token: UUID) {
        withLock {
            guard openHandlerToken == token else { return }
            openHandler = nil
            openHandlerToken = nil
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    public static var currentEnvironment: SGAPNSEnvironment {
        #if DEBUG
        return .sandbox
        #else
        return .production
        #endif
    }

    public var lastError: String? {
        lock.lock(); defer { lock.unlock() }
        return defaults.string(forKey: lastErrorKey)
    }

    public var storedDeviceTokenHex: String? {
        lock.lock(); defer { lock.unlock() }
        return defaults.string(forKey: tokenKey)
    }

    // MARK: - Xin quyền + đăng ký APNs

    public func permissionState() async -> SGNotificationPermissionState {
        #if canImport(UserNotifications)
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .authorized: return .authorized
        case .provisional: return .provisional
        case .ephemeral: return .ephemeral
        @unknown default: return .unavailable
        }
        #else
        return .unavailable
        #endif
    }

    /// Xin quyền alert/badge/sound; được cấp thì gọi
    /// `registerForRemoteNotifications()` trên main actor. Từ chối quyền
    /// không chặn CRM/automation, chỉ không có banner/push hiển thị.
    @discardableResult
    public func requestAuthorizationAndRegister() async -> SGNotificationPermissionState {
        #if canImport(UserNotifications) && canImport(UIKit)
        do {
            let granted = try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .badge, .sound])
            guard granted else {
                setLastError("Người dùng chưa cấp quyền thông báo.")
                return await permissionState()
            }
            await MainActor.run {
                UIApplication.shared.registerForRemoteNotifications()
            }
            return await permissionState()
        } catch {
            setLastError("Không xin được quyền thông báo: \(error.localizedDescription)")
            return .unavailable
        }
        #else
        setLastError("Thông báo đẩy chỉ đăng ký được trong ứng dụng iOS.")
        return .unavailable
        #endif
    }

    /// Đăng ký lại token APNs khi app đã có quyền. Gọi lúc mở app sau khi
    /// Fanpage/relay đã cấu hình để token mới nhất luôn được iOS trả về.
    public func registerForRemoteNotificationsIfAuthorized() async {
        let state = await permissionState()
        guard state == .authorized || state == .provisional || state == .ephemeral else { return }
        #if canImport(UIKit)
        await MainActor.run {
            UIApplication.shared.registerForRemoteNotifications()
        }
        #endif
    }

    // MARK: - Device token -> relay

    /// App delegate chuyển tiếp device token vào đây. Token được lưu để
    /// đăng ký lại khi relay/Page thay đổi; chưa đủ cấu hình thì giữ pending,
    /// không báo đã đăng ký giả.
    @discardableResult
    public func handleDeviceToken(_ deviceToken: Data, config: SGPushRelayConfig?) async -> String? {
        let hex = SGAPNSRegistration.hexToken(deviceToken)
        guard !hex.isEmpty else {
            let message = "iOS trả device token rỗng."
            setLastError(message)
            return message
        }
        withLock { defaults.set(hex, forKey: tokenKey) }
        guard let config, config.isComplete else {
            setLastError("Đã nhận device token nhưng chưa đủ cấu hình relay/Fanpage để đăng ký push.")
            return lastError
        }
        return await registerStoredToken(config: config, force: true)
    }

    /// Đồng bộ đăng ký relay sau khi lưu cấu hình, chọn/ngắt Fanpage.
    /// Fingerprint tránh gọi relay lặp lại cùng token/Page/bundle/môi trường.
    @discardableResult
    public func syncRegistration(config: SGPushRelayConfig?) async -> String? {
        guard let config, config.isComplete else {
            return "Chưa đủ cấu hình relay để đăng ký push."
        }
        guard storedDeviceTokenHex != nil else {
            return "Chưa có device token APNs. Cần cấp quyền thông báo và đăng ký với iOS trước."
        }
        return await registerStoredToken(config: config, force: false)
    }

    private func registerStoredToken(config: SGPushRelayConfig, force: Bool) async -> String? {
        guard let hex = storedDeviceTokenHex, let token = Self.data(fromHex: hex) else {
            return "Device token đã lưu không hợp lệ."
        }
        let fingerprint = [
            hex, config.relayBaseURL.absoluteString, config.pageIDs.sorted().joined(separator: ","),
            config.bundleID, config.environment.rawValue, config.appVersion,
        ].joined(separator: "|")
        let previous = withLock { defaults.string(forKey: registeredFingerprintKey) }
        if !force, previous == fingerprint { return nil }
        do {
            let request = try SGAPNSRegistration.makeRegisterRequest(
                relayBaseURL: config.relayBaseURL,
                deviceToken: token,
                bundleID: config.bundleID,
                environment: config.environment,
                pageIDs: config.pageIDs,
                appVersion: config.appVersion,
                relayAPIKey: config.relayAPIKey)
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = 30
            configuration.timeoutIntervalForResource = 60
            let session = URLSession(
                configuration: configuration,
                delegate: SGSameHostHTTPSRedirectDelegate(
                    allowedHost: request.url?.host),
                delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            let (data, response) = try await session.data(for: request)
            guard data.count <= 1024 * 1024 else {
                throw URLError(.dataLengthExceedsMaximum)
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                let message = "Relay không nhận đăng ký push (HTTP \(status)). Kiểm tra khoá relay và cấu hình APNs trên relay."
                setLastError(message)
                return message
            }
            withLock {
                defaults.set(fingerprint, forKey: registeredFingerprintKey)
                defaults.removeObject(forKey: lastErrorKey)
            }
            return nil
        } catch {
            let message = "Đăng ký push với relay thất bại: \(error.localizedDescription)"
            setLastError(message)
            return message
        }
    }

    public func handleRegistrationFailure(_ error: Error) {
        // Lỗi thường gặp khi ESign cắt entitlement/provisioning không khớp:
        // giữ nguyên văn lỗi iOS để chẩn đoán, không hứa push sẽ chạy.
        setLastError("iOS không đăng ký được push: \(error.localizedDescription)")
    }

    // MARK: - Nhận push / mở hội thoại

    /// Parse push relay, kiểm tra đúng Page đang kết nối (nếu biết), lưu
    /// pending route và gọi callback mở hội thoại. Push lạ/Page khác trả nil.
    @discardableResult
    public func handleNotificationResponse(
        userInfo: [AnyHashable: Any], connectedPageID: String?
    ) -> SGNotificationRoute? {
        var route: SGNotificationRoute
        if let handoff = Self.automationHandoffRoute(userInfo: userInfo) {
            route = handoff
        } else {
            guard let push = SGFBRelayPush.parse(userInfo: userInfo) else { return nil }
            let pageID = push.pageID.trimmingCharacters(in: .whitespacesAndNewlines)
            if let connectedPageID,
               !connectedPageID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               pageID != connectedPageID.trimmingCharacters(in: .whitespacesAndNewlines) {
                return nil
            }
            route = SGNotificationRoute(push: push)
        }
        // Cắt về giây nguyên: route lưu JSON rồi đọc lại phải bằng
        // đúng route đã phát cho callback (không lệch phần lẻ Date).
        route.createdAt = Date(
            timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        // Lưu pending trước rồi mới gọi callback: root chưa sẵn sàng
        // (mở lạnh) thì route còn đó để integration tiêu thụ lúc gắn;
        // mở thành công thì phía mở gọi `consumePendingRoute(matching:)`
        // để lần mở app sau không tự mở lại hội thoại cũ.
        storePendingRoute(route)
        // Chụp handler dưới lock, gọi ngoài lock: handler được phép
        // gọi ngược vào manager (tiêu thụ pending) không deadlock.
        let handler = withLock { openHandler }
        handler?(route)
        return route
    }

    public func pendingRoute() -> SGNotificationRoute? {
        lock.lock(); defer { lock.unlock() }
        guard let data = defaults.data(forKey: pendingRouteKey) else { return nil }
        return try? JSONDecoder().decode(SGNotificationRoute.self, from: data)
    }

    /// Lấy và xoá pending trong cùng một khoá: hai nơi cùng tiêu thụ
    /// (callback + lúc integration gắn) chỉ một nơi nhận được route,
    /// nơi còn lại nhận nil thay vì mở đúp cùng hội thoại.
    @discardableResult
    public func consumePendingRoute() -> SGNotificationRoute? {
        withLock {
            guard let data = defaults.data(forKey: pendingRouteKey),
                  let route = try? JSONDecoder().decode(
                    SGNotificationRoute.self, from: data) else {
                defaults.removeObject(forKey: pendingRouteKey)
                return nil
            }
            defaults.removeObject(forKey: pendingRouteKey)
            return route
        }
    }

    /// Xoá pending chỉ khi nó đúng route vừa xử lý xong (mở thành
    /// công, trùng lần mở trước, hoặc route đã cũ/sai tài khoản).
    /// Pending của thông báo mới hơn đến trong lúc đang mở được giữ
    /// nguyên, không bị xoá oan.
    @discardableResult
    public func consumePendingRoute(matching route: SGNotificationRoute) -> Bool {
        withLock {
            guard let data = defaults.data(forKey: pendingRouteKey),
                  let pending = try? JSONDecoder().decode(
                    SGNotificationRoute.self, from: data),
                  pending.conversation == route.conversation,
                  pending.messageID == route.messageID,
                  pending.kind == route.kind else {
                return false
            }
            defaults.removeObject(forKey: pendingRouteKey)
            return true
        }
    }

    private func storePendingRoute(_ route: SGNotificationRoute) {
        guard let data = try? JSONEncoder().encode(route) else { return }
        lock.lock()
        defaults.set(data, forKey: pendingRouteKey)
        lock.unlock()
    }

    #if canImport(UserNotifications)
    /// Tùy chọn hiển thị khi app đang mở. Delegate gốc của Swiftgram gọi
    /// hàm này cho push Fanpage; push Telegram giữ logic gốc.
    public func presentationOptions(
        for userInfo: [AnyHashable: Any]
    ) -> UNNotificationPresentationOptions {
        let isBusiness = SGFBRelayPush.parse(userInfo: userInfo) != nil
            || Self.automationHandoffRoute(userInfo: userInfo) != nil
        return isBusiness ? [.banner, .list, .badge, .sound] : []
    }
    #endif

    // MARK: - Local notification khi app còn sống

    /// Hiện thông báo local cho tin Fanpage mới khi app còn sống/listener
    /// hoặc poll relay nhận tin. Chống trùng theo Page+messageID bền vững,
    /// giữ tối đa 200 mã gần nhất. Không hiện tin của chính Page.
    @discardableResult
    public func scheduleLocalNotification(
        pageID: String,
        pageName: String,
        senderPSID: String,
        senderName: String,
        messageID: String,
        preview: String,
        kind: SGFBWebhookKind = .message,
        isFromPage: Bool = false
    ) async -> Bool {
        guard !isFromPage, !pageID.isEmpty, !senderPSID.isEmpty, !messageID.isEmpty else {
            return false
        }
        let dedupeID = "\(pageID)|\(messageID)"
        let alreadySeen: Bool = withLock {
            var seen = defaults.stringArray(forKey: localDedupeKey) ?? []
            if seen.contains(dedupeID) { return true }
            seen.append(dedupeID)
            if seen.count > 200 { seen.removeFirst(seen.count - 200) }
            defaults.set(seen, forKey: localDedupeKey)
            return false
        }
        if alreadySeen { return false }

        #if canImport(UserNotifications)
        let state = await permissionState()
        guard state == .authorized || state == .provisional || state == .ephemeral else {
            return false
        }
        let content = UNMutableNotificationContent()
        content.title = senderName.isEmpty ? pageName : senderName
        content.subtitle = pageName
        let cleanPreview = preview.trimmingCharacters(in: .whitespacesAndNewlines)
        content.body = cleanPreview.isEmpty ? "Bạn có tin nhắn Fanpage mới." : String(cleanPreview.prefix(160))
        content.sound = .default
        content.userInfo = [
            "sg_type": "facebook_message",
            "page_id": pageID,
            "sender_psid": senderPSID,
            "message_id": messageID,
            "kind": kind.rawValue,
        ]
        let request = UNNotificationRequest(
            identifier: "sg-fanpage-\(dedupeID)",
            content: content,
            trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
            return true
        } catch {
            setLastError("Không hiện được thông báo Fanpage: \(error.localizedDescription)")
            return false
        }
        #else
        return false
        #endif
    }

    /// Route từ thông báo handoff automation (Zalo/Facebook đều mở đúng
    /// hội thoại + tài khoản gửi). Nil nếu không phải loại thông báo này.
    public static func automationHandoffRoute(
        userInfo: [AnyHashable: Any]
    ) -> SGNotificationRoute? {
        guard userInfo["sg_type"] as? String == "automation_handoff",
              let platformRaw = userInfo["platform"] as? String,
              let platform = SGPlatform(rawValue: platformRaw),
              let rawAccountID = userInfo["account_id"] as? String,
              let rawConversationID = userInfo["conversation_id"] as? String
        else { return nil }
        let accountID = rawAccountID.trimmingCharacters(in: .whitespacesAndNewlines)
        let conversationID = rawConversationID
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !accountID.isEmpty, !conversationID.isEmpty else { return nil }
        return SGNotificationRoute(
            conversation: SGConversationKey(
                account: SGAccountKey(platform: platform, localAccountID: accountID),
                remoteConversationID: conversationID),
            messageID: userInfo["message_id"] as? String ?? "",
            kind: "automation_handoff")
    }

    /// Thông báo local khi automation chuyển việc cho người thật.
    /// Chống trùng theo task + số lần thông báo: handoff gộp trong cửa sổ
    /// không reo lại, quá cửa sổ mới nhắc lại một lần.
    @discardableResult
    public func scheduleAutomationHandoffNotification(
        task: SGAutomationHandoffTask, accountName: String
    ) async -> Bool {
        let dedupeID = "handoff|\(task.id.uuidString)|\(task.notificationCount)"
        let alreadySeen: Bool = withLock {
            var seen = defaults.stringArray(forKey: localDedupeKey) ?? []
            if seen.contains(dedupeID) { return true }
            seen.append(dedupeID)
            if seen.count > 200 { seen.removeFirst(seen.count - 200) }
            defaults.set(seen, forKey: localDedupeKey)
            return false
        }
        if alreadySeen { return false }
        #if canImport(UserNotifications)
        let state = await permissionState()
        guard state == .authorized || state == .provisional || state == .ephemeral else {
            return false
        }
        let content = UNMutableNotificationContent()
        content.title = "Khách đang chờ người thật"
        content.subtitle = accountName
        let preview = task.inboundPreview.trimmingCharacters(in: .whitespacesAndNewlines)
        content.body = preview.isEmpty
            ? "Automation đã chuyển một hội thoại cho bạn xử lý."
            : String(preview.prefix(160))
        content.sound = .default
        content.userInfo = [
            "sg_type": "automation_handoff",
            "task_id": task.id.uuidString,
            "platform": task.conversation.account.platform.rawValue,
            "account_id": task.conversation.account.localAccountID,
            "conversation_id": task.conversation.remoteConversationID,
            "message_id": task.inboundMessageID,
            "reason": task.reason,
        ]
        let request = UNNotificationRequest(
            identifier: "sg-handoff-\(dedupeID)", content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
            return true
        } catch {
            setLastError("Không hiện được thông báo chuyển việc: \(error.localizedDescription)")
            return false
        }
        #else
        return false
        #endif
    }

    private func setLastError(_ message: String?) {
        lock.lock()
        if let message {
            defaults.set(message, forKey: lastErrorKey)
        } else {
            defaults.removeObject(forKey: lastErrorKey)
        }
        lock.unlock()
    }

    static func data(fromHex hex: String) -> Data? {
        let clean = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.count % 2 == 0 else { return nil }
        var data = Data(capacity: clean.count / 2)
        var index = clean.startIndex
        while index < clean.endIndex {
            let next = clean.index(index, offsetBy: 2)
            guard let byte = UInt8(clean[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }
}

extension SGBusinessApp {
    /// Tóm tắt để mở đúng hội thoại/tài khoản của một route thông báo
    /// theo dữ liệu thật hiện tại (sổ tài khoản, hộp thư đã lưu, Page
    /// đang kết nối). Nil nghĩa là route đã cũ/sai tài khoản: phía mở
    /// bỏ pending thay vì mở nhầm nick hoặc giữ route treo mãi.
    public func summaryForNotificationRoute(
        _ route: SGNotificationRoute
    ) -> SGConversationSummary? {
        SGNotificationRouteResolver.summary(
            for: route,
            accounts: coordinator.store.allAccounts(),
            conversations: coordinator.store.conversations(platform: nil),
            connectedPageID: fanpageConnectionSummary().pageID)
    }
}
