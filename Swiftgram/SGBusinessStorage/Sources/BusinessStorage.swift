import Foundation
import SGBusinessCore

#if canImport(SQLite3)
import SQLite3
#endif

#if canImport(Security)
import Security
#endif

public enum SGBusinessStorageError: Error, Equatable {
    case sqliteUnavailable
    case openFailed
    case statementFailed(String)
    case integrityFailed(String)
    /// DB được tạo bởi bản app mới hơn: không tự hạ cấp/mở mù quáng.
    case unsupportedSchemaVersion(Int)
    case closed
    case keychainFailed(Int32)
}

/// Lưu trữ SQLite thật cho Business Suite, không ORM.
///
/// - Tuân `SGBusinessStore` (accounts/customers/conversations) và thêm CRUD
///   jobs bền vững cho hàng đợi gửi.
/// - Mỗi bản ghi lưu cột khóa/truy vấn riêng + cột `payload` JSON đầy đủ,
///   nên thêm trường vào model không cần migration ngay, vẫn truy vấn nhanh
///   theo khóa/nền tảng/trạng thái bằng chỉ mục sẵn có.
/// - Mọi thao tác chạy trên một serial queue: ghi/đọc không tranh chấp,
///   gọi từ bất kỳ luồng nào cũng an toàn.
/// - Protocol `SGBusinessStore` không ném lỗi nên lỗi ghi/đọc được ghi vào
///   `lastError` thay vì nuốt im lặng; `openAndMigrate()` ném lỗi rõ ràng.
/// - Sau `close()` tường minh, thao tác tiếp theo sẽ ghi `lastError = .closed`
///   và không tự mở lại; gọi `openAndMigrate()` để mở lại. Nếu chưa từng mở,
///   thao tác đầu tiên tự mở + migration.
public final class SGBusinessSQLiteStore: SGBusinessStore, SGSafetyStateStore, SGJobStore, @unchecked Sendable {
    public let path: String

    private let queue = DispatchQueue(label: "sg.business.sqlite")
    private let errorLock = NSLock()
    private var _lastError: SGBusinessStorageError?
    public var lastError: SGBusinessStorageError? {
        errorLock.lock(); defer { errorLock.unlock() }
        return _lastError
    }
    private func record(_ error: Error?) {
        errorLock.lock(); defer { errorLock.unlock() }
        _lastError = error as? SGBusinessStorageError
            ?? error.map { .statementFailed(String(describing: $0)) }
    }

    #if canImport(SQLite3)
    private var db: OpaquePointer?
    #endif
    private var explicitlyClosed = false

    public init(path: String) {
        self.path = path
    }

    deinit { close() }

    // MARK: - Vòng đời

    public func openAndMigrate() throws {
        try queue.sync { try openLocked() }
    }

    /// Đóng kết nối; gọi nhiều lần vẫn an toàn (idempotent).
    public func close() {
        queue.sync {
            explicitlyClosed = true
            #if canImport(SQLite3)
            if let db {
                sqlite3_close(db)
                self.db = nil
            }
            #endif
        }
    }

    private func openLocked() throws {
        #if canImport(SQLite3)
        explicitlyClosed = false
        if db != nil { return }
        let directory = (path as NSString).deletingLastPathComponent
        if !directory.isEmpty {
            try? FileManager.default.createDirectory(
                atPath: directory, withIntermediateDirectories: true)
        }
        var handle: OpaquePointer?
        guard sqlite3_open(path, &handle) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            throw SGBusinessStorageError.openFailed
        }
        db = handle
        do {
            sqlite3_busy_timeout(handle, 5000)
            try executeLocked("PRAGMA busy_timeout=5000")
            try executeLocked("PRAGMA journal_mode=WAL")
            try executeLocked("PRAGMA synchronous=NORMAL")
            try executeLocked("PRAGMA foreign_keys=ON")
            // LIKE theo tiền tố namespace phải phân biệt hoa/thường và
            // dùng được chỉ mục khoá chính.
            try executeLocked("PRAGMA case_sensitive_like=ON")
            let version = try userVersionLocked()
            if version > SGBusinessSchema.currentVersion {
                throw SGBusinessStorageError.unsupportedSchemaVersion(version)
            }
            if version > 0, version < SGBusinessSchema.currentVersion {
                // Sao lưu là điều kiện tiên quyết của migration: backup
                // lỗi thì dừng, không nâng cấp mù trên dữ liệu khách thật.
                try executeLocked("PRAGMA wal_checkpoint(TRUNCATE)")
                let backupPath = path + ".pre-v\(SGBusinessSchema.currentVersion).bak"
                if FileManager.default.fileExists(atPath: backupPath) {
                    let size = (try? FileManager.default.attributesOfItem(
                        atPath: backupPath)[.size] as? NSNumber)?.int64Value ?? 0
                    guard size > 0 else {
                        throw SGBusinessStorageError.statementFailed(
                            "migration-backup-empty")
                    }
                } else {
                    try FileManager.default.copyItem(atPath: path, toPath: backupPath)
                    let size = (try? FileManager.default.attributesOfItem(
                        atPath: backupPath)[.size] as? NSNumber)?.int64Value ?? 0
                    guard size > 0 else {
                        throw SGBusinessStorageError.statementFailed(
                            "migration-backup-empty")
                    }
                }
            }
            if version < SGBusinessSchema.currentVersion {
                try executeLocked("BEGIN IMMEDIATE")
                do {
                    for statement in SGBusinessSchema.statements(fromVersion: version) {
                        try executeLocked(statement)
                    }
                    try executeLocked("PRAGMA user_version=\(SGBusinessSchema.currentVersion)")
                    try executeLocked("COMMIT")
                } catch {
                    try? executeLocked("ROLLBACK")
                    throw error
                }
            }
            try ensurePayloadColumnsLocked()
            try backfillLegacyPayloadsLocked()
            // DB tạo bởi bản dev đã ghi user_version=2 nhưng thiếu bảng,
            // hoặc DB v1 nâng cấp dở: đảm bảo bảng an toàn luôn tồn tại.
            try executeLocked("""
                CREATE TABLE IF NOT EXISTS safety_state (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL,
                    created_at REAL NOT NULL DEFAULT 0,
                    updated_at REAL NOT NULL,
                    expires_at REAL
                )
                """)
            try ensureSafetyStateColumnsLocked()
            try ensurePaymentShipmentTablesLocked()
            try integrityCheckLocked()
            applyFileProtection()
        } catch {
            sqlite3_close(handle)
            db = nil
            throw error
        }
        #else
        throw SGBusinessStorageError.sqliteUnavailable
        #endif
    }

    private func ensureOpenLocked() throws {
        #if canImport(SQLite3)
        if db != nil { return }
        if explicitlyClosed { throw SGBusinessStorageError.closed }
        try openLocked()
        #else
        throw SGBusinessStorageError.sqliteUnavailable
        #endif
    }

    /// Chạy một thao tác trên serial queue, ghi lỗi vào `lastError`.
    private func perform<T>(_ fallback: T, _ body: () throws -> T) -> T {
        queue.sync {
            do {
                try ensureOpenLocked()
                let result = try body()
                record(nil)
                return result
            } catch {
                record(error)
                return fallback
            }
        }
    }

    private func migrationBackupPaths() -> [String] {
        let directory = (path as NSString).deletingLastPathComponent
        let base = (path as NSString).lastPathComponent
        let names = (try? FileManager.default.contentsOfDirectory(
            atPath: directory.isEmpty ? "." : directory)) ?? []
        return names.filter {
            $0.hasPrefix(base + ".pre-v") && $0.hasSuffix(".bak")
        }.map {
            directory.isEmpty ? $0 : (directory as NSString).appendingPathComponent($0)
        }
    }

    private func applyFileProtection() {
        #if canImport(Darwin)
        // completeUntilFirstUserAuthentication: đọc được sau lần mở khoá đầu
        // tiên (automation nền), vẫn mã hoá khi máy chưa mở khoá sau khởi động.
        var files = ["", "-wal", "-shm"].map { path + $0 }
        files.append(contentsOf: migrationBackupPaths())
        for file in files where FileManager.default.fileExists(atPath: file) {
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: file)
        }
        #endif
    }

    // MARK: - SGBusinessStore: tài khoản

    public func upsertAccount(_ account: SGBusinessAccount) {
        perform(()) {
            try runLocked(
                """
                INSERT INTO accounts (platform, local_account_id, display_name, state, proxy_id, daily_send_limit, payload)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(platform, local_account_id) DO UPDATE SET
                    display_name=excluded.display_name, state=excluded.state,
                    proxy_id=excluded.proxy_id, daily_send_limit=excluded.daily_send_limit,
                    payload=excluded.payload
                """,
                [.text(account.key.platform.rawValue), .text(account.key.localAccountID),
                 .text(account.displayName), .text(account.state.rawValue),
                 .textOrNull(account.proxyID), .int(Int64(account.dailySendLimit)),
                 .text(try encode(account))])
        }
    }

    public func account(for key: SGAccountKey) -> SGBusinessAccount? {
        perform(nil) {
            try payloadsLocked(
                "SELECT payload FROM accounts WHERE platform=? AND local_account_id=?",
                [.text(key.platform.rawValue), .text(key.localAccountID)])
                .first.flatMap { decode(SGBusinessAccount.self, $0) }
        }
    }

    public func allAccounts() -> [SGBusinessAccount] {
        perform([]) {
            try payloadsLocked("SELECT payload FROM accounts ORDER BY display_name", [])
                .compactMap { decode(SGBusinessAccount.self, $0) }
        }
    }

    /// Xoá nick trong một giao dịch: jobs (kể cả queued), hội thoại,
    /// identities của khách gắn nick này và mọi trạng thái an toàn theo
    /// namespace của nick. Payload khách được cập nhật bỏ identity đã xoá
    /// để không sống lại từ JSON. Bí mật Keychain do tầng app xoá theo ref.
    public func deleteAccount(_ key: SGAccountKey) {
        perform(()) {
            try transactionLocked {
                let platform = key.platform.rawValue
                let localID = key.localAccountID
                // Cập nhật payload khách trước khi xoá bảng identities.
                let customerRows = try payloadsLocked("SELECT payload FROM customers", [])
                for row in customerRows {
                    guard var customer = decode(SGCustomer.self, row),
                          customer.identities.contains(where: { $0.account == key }) else { continue }
                    customer.identities.removeAll { $0.account == key }
                    try runLocked("UPDATE customers SET payload=? WHERE id=?",
                                  [.text(try encode(customer)), .text(customer.id.uuidString)])
                }
                try runLocked("DELETE FROM jobs WHERE platform=? AND local_account_id=?",
                              [.text(platform), .text(localID)])
                try runLocked("DELETE FROM conversations WHERE platform=? AND local_account_id=?",
                              [.text(platform), .text(localID)])
                try runLocked("DELETE FROM customer_identities WHERE platform=? AND local_account_id=?",
                              [.text(platform), .text(localID)])
                // Snapshot coordinator cũng chứa mục theo nick: lọc bỏ để
                // restart không khôi phục rate-limit/dedupe/takeover đã xoá.
                try scrubCoordinatorSnapshotsLocked(account: key)
                try scrubAutomationBlobsLocked(
                    account: key, customerID: nil,
                    conversationDescriptions: [])
                try scrubConsentRecordsLocked { $0.filter { $0.account != key } }
                for prefix in Self.safetyPrefixes(for: key) {
                    try runLocked(
                        "DELETE FROM safety_state WHERE key LIKE ? ESCAPE '\\'",
                        [.text(Self.escapedLikePrefix(prefix) + "%")])
                }
                try runLocked(
                    "DELETE FROM accounts WHERE platform=? AND local_account_id=?",
                    [.text(platform), .text(localID)])
            }
        }
    }


    /// Lọc bản ghi consent trong safety_state khi xoá nick/khách để đồng ý
    /// của đối tượng đã xoá không sống lại sau restart.
    private func scrubConsentRecordsLocked(
        remove: ([SGConsentRecord]) -> [SGConsentRecord]
    ) throws {
        let raw = try payloadsLocked(
            "SELECT value FROM safety_state WHERE key=?", [.text("consent.records.v1")])
        guard let encoded = raw.first.flatMap({ $0 }),
              let data = Data(base64Encoded: encoded),
              let records = try? JSONDecoder().decode([SGConsentRecord].self, from: data)
        else { return }
        let kept = remove(records)
        // So sánh nội dung, không chỉ số lượng: gộp khách đổi customerID
        // của bản ghi nhưng giữ nguyên số lượng vẫn phải lưu lại.
        guard kept != records else { return }
        let encodedKept = try JSONEncoder().encode(kept)
        try runLocked(
            "UPDATE safety_state SET value=? WHERE key=?",
            [.text(encodedKept.base64EncodedString()), .text("consent.records.v1")])
    }

    private func scrubCoordinatorSnapshotsLocked(account key: SGAccountKey) throws {
        func load<T: Decodable>(_ type: T.Type, _ safetyKey: String) -> T? {
            guard let raw = try? payloadsLocked(
                "SELECT value FROM safety_state WHERE key=?", [.text(safetyKey)]),
                  let encoded = raw.first.flatMap({ $0 }),
                  let data = Data(base64Encoded: encoded) else { return nil }
            return try? JSONDecoder().decode(type, from: data)
        }
        func save<T: Encodable>(_ value: T, _ safetyKey: String) throws {
            let data = try JSONEncoder().encode(value)
            try runLocked(
                "UPDATE safety_state SET value=? WHERE key=?",
                [.text(data.base64EncodedString()), .text(safetyKey)])
        }
        if var snapshot = load(SGRateLimiterSnapshot.self, "coordinator.rateLimiter.v1") {
            snapshot.entries.removeAll { $0.account == key }
            try save(snapshot, "coordinator.rateLimiter.v1")
        }
        if var snapshot = load(SGDedupeSnapshot.self, "coordinator.dedupe.v1") {
            snapshot.keys.removeAll { $0.hasPrefix("\(key)/") }
            try save(snapshot, "coordinator.dedupe.v1")
        }
        if var snapshot = load(SGTakeoverSnapshot.self, "coordinator.takeover.v1") {
            snapshot.entries.removeAll { $0.conversation.account == key }
            try save(snapshot, "coordinator.takeover.v1")
        }
    }

    private static func chatHistoryKey(_ conversation: SGConversationKey) -> String {
        let encoded = Data(conversation.remoteConversationID.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "chat-history.v1.\(conversation.account.platform.rawValue)"
            + ".\(conversation.account.localAccountID).\(encoded)"
    }

    /// Automation state/tasks/log là blob JSON dùng chung nhiều nick/khách.
    /// Lọc đúng phần của nick/khách bị xoá, giữ phần còn lại; blob hỏng
    /// thì xoá hẳn thay vì giữ preview tin của người đã yêu cầu xoá.
    private func scrubAutomationBlobsLocked(
        account: SGAccountKey?, customerID: UUID?,
        conversationDescriptions: Set<String>
    ) throws {
        func loadObject(_ key: String) -> Any? {
            guard let raw = try? payloadsLocked(
                "SELECT value FROM safety_state WHERE key=?", [.text(key)]),
                  let encoded = raw.first.flatMap({ $0 }),
                  let data = Data(base64Encoded: encoded) else { return nil }
            return try? JSONSerialization.jsonObject(with: data)
        }
        func saveObject(_ object: Any, _ key: String) throws {
            let data = try JSONSerialization.data(withJSONObject: object)
            try runLocked(
                "UPDATE safety_state SET value=? WHERE key=?",
                [.text(data.base64EncodedString()), .text(key)])
        }
        func matchesConversation(_ value: Any?) -> Bool {
            guard let dict = value as? [String: Any],
                  let accountDict = dict["account"] as? [String: Any],
                  let platform = accountDict["platform"] as? String,
                  let localID = accountDict["localAccountID"] as? String,
                  let remoteID = dict["remoteConversationID"] as? String else {
                return false
            }
            if let account,
               platform == account.platform.rawValue,
               localID == account.localAccountID {
                return true
            }
            let description = "\(platform):\(localID)/\(remoteID)"
            return conversationDescriptions.contains(description)
        }

        let stateKey = "automation.executor.state.v1"
        if let object = loadObject(stateKey) {
            if var dict = object as? [String: Any],
               var conversations = dict["conversations"] as? [String: Any] {
                conversations = conversations.filter { key, _ in
                    if let account, key.hasPrefix("\(account)/") { return false }
                    return !conversationDescriptions.contains(key)
                }
                dict["conversations"] = conversations
                try saveObject(dict, stateKey)
            } else {
                try runLocked(
                    "DELETE FROM safety_state WHERE key=?", [.text(stateKey)])
            }
        }
        for key in ["automation.handoff.tasks.v1", "automation.log.v1"] {
            guard let object = loadObject(key) else { continue }
            guard let rows = object as? [[String: Any]] else {
                try runLocked(
                    "DELETE FROM safety_state WHERE key=?", [.text(key)])
                continue
            }
            let kept = rows.filter { row in
                if matchesConversation(row["conversation"]) { return false }
                if let customerID,
                   (row["customerID"] as? String) == customerID.uuidString {
                    return false
                }
                return true
            }
            if kept.count != rows.count {
                try saveObject(kept, key)
            }
        }
    }

    private static func safetyPrefixes(for key: SGAccountKey) -> [String] {
        let account = key.description
        return [
            "zalo.\(key.localAccountID).",
            "facebookPage.\(key.localAccountID).",
            "takeover.\(account)/",
            "dedupe.coordinator.\(account)/",
            "dedupe.zalo.\(account)/",
            "rateLimit.coordinator.\(account).",
            "rateLimit.zalo.\(account).",
            "rateLimit.facebook-automation.\(account).",
            "rateLimit.telegram-automation.\(account).",
            "chat-history.v1.\(key.platform.rawValue).\(key.localAccountID).",
            "group-invited.\(key.platform.rawValue).\(key.localAccountID).",
            "group-invite-log.v1.\(key.platform.rawValue).\(key.localAccountID)",
        ]
    }

    // MARK: - SGBusinessStore: hội thoại

    public func upsertConversation(_ summary: SGConversationSummary) {
        perform(()) {
            try runLocked(
                """
                INSERT INTO conversations (platform, local_account_id, remote_conversation_id, kind, title,
                    avatar_cache_key, last_preview, last_message_at, unread_count, is_pinned, is_muted,
                    customer_id, needs_reply, payload)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(platform, local_account_id, remote_conversation_id) DO UPDATE SET
                    kind=excluded.kind, title=excluded.title, avatar_cache_key=excluded.avatar_cache_key,
                    last_preview=excluded.last_preview, last_message_at=excluded.last_message_at,
                    unread_count=excluded.unread_count, is_pinned=excluded.is_pinned,
                    is_muted=excluded.is_muted, customer_id=excluded.customer_id,
                    needs_reply=excluded.needs_reply, payload=excluded.payload
                """,
                [.text(summary.key.account.platform.rawValue),
                 .text(summary.key.account.localAccountID),
                 .text(summary.key.remoteConversationID),
                 .text(summary.kind.rawValue), .text(summary.title),
                 .textOrNull(summary.avatarCacheKey), .text(summary.lastMessagePreview),
                 .double(summary.lastMessageAt.timeIntervalSince1970),
                 .int(Int64(summary.unreadCount)), .int(summary.isPinned ? 1 : 0),
                 .int(summary.isMuted ? 1 : 0), .textOrNull(summary.customerID?.uuidString),
                 .int(summary.needsReply ? 1 : 0), .text(try encode(summary))])
        }
    }

    public func conversations(platform: SGPlatform?) -> [SGConversationSummary] {
        perform([]) {
            let sql = """
                SELECT payload FROM conversations
                \(platform == nil ? "" : "WHERE platform=?")
                ORDER BY is_pinned DESC, last_message_at DESC
                """
            let binds: [Bind] = platform.map { [.text($0.rawValue)] } ?? []
            return try payloadsLocked(sql, binds)
                .compactMap { decode(SGConversationSummary.self, $0) }
        }
    }

    public func deleteConversation(_ key: SGConversationKey) {
        perform(()) {
            try runLocked(
                """
                DELETE FROM conversations
                WHERE platform=? AND local_account_id=? AND remote_conversation_id=?
                """,
                [.text(key.account.platform.rawValue), .text(key.account.localAccountID),
                 .text(key.remoteConversationID)])
        }
    }

    // MARK: - SGBusinessStore: khách hàng

    public func upsertCustomer(_ customer: SGCustomer) {
        perform(()) {
            try transactionLocked {
                try runLocked(
                    """
                    INSERT INTO customers (id, display_name, phone, stage, score, opted_out, next_follow_up_at, payload)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        display_name=excluded.display_name, phone=excluded.phone, stage=excluded.stage,
                        score=excluded.score, opted_out=excluded.opted_out,
                        next_follow_up_at=excluded.next_follow_up_at, payload=excluded.payload
                    """,
                    [.text(customer.id.uuidString), .text(customer.displayName),
                     .textOrNull(customer.phone), .text(customer.stage.rawValue),
                     .int(Int64(customer.score)), .int(customer.optedOut ? 1 : 0),
                     .doubleOrNull(customer.nextFollowUpAt?.timeIntervalSince1970),
                     .text(try encode(customer))])
                // Một identity chỉ thuộc một khách: nếu identity đang gắn
                // khách khác, gỡ khỏi payload khách cũ trước khi chuyển,
                // tránh hai hồ sơ cùng claim một người nhận.
                for identity in customer.identities {
                    let owners = try rowsLocked(
                        """
                        SELECT customer_id FROM customer_identities
                        WHERE platform=? AND remote_user_id=? AND local_account_id=?
                          AND customer_id<>?
                        """,
                        [.text(identity.platform.rawValue), .text(identity.remoteUserID),
                         .text(identity.account.localAccountID),
                         .text(customer.id.uuidString)])
                    for owner in owners {
                        guard let ownerID = owner.first.flatMap({ $0 }) else { continue }
                        let payloads = try payloadsLocked(
                            "SELECT payload FROM customers WHERE id=?", [.text(ownerID)])
                        if var other = payloads.first.flatMap({ decode(SGCustomer.self, $0) }) {
                            other.identities.removeAll { $0 == identity }
                            try runLocked(
                                "UPDATE customers SET payload=? WHERE id=?",
                                [.text(try encode(other)), .text(ownerID)])
                        }
                    }
                }
                // Đồng bộ bảng định danh để tra khách theo nền tảng/nick.
                try runLocked("DELETE FROM customer_identities WHERE customer_id=?",
                              [.text(customer.id.uuidString)])
                for identity in customer.identities {
                    try runLocked(
                        """
                        INSERT OR REPLACE INTO customer_identities
                            (customer_id, platform, remote_user_id, local_account_id)
                        VALUES (?, ?, ?, ?)
                        """,
                        [.text(customer.id.uuidString), .text(identity.platform.rawValue),
                         .text(identity.remoteUserID), .text(identity.account.localAccountID)])
                }
            }
        }
    }

    public func customer(id: UUID) -> SGCustomer? {
        perform(nil) {
            try payloadsLocked("SELECT payload FROM customers WHERE id=?",
                               [.text(id.uuidString)])
                .first.flatMap { decode(SGCustomer.self, $0) }
        }
    }

    public func allCustomers() -> [SGCustomer] {
        perform([]) {
            try payloadsLocked("SELECT payload FROM customers ORDER BY score DESC", [])
                .compactMap { decode(SGCustomer.self, $0) }
        }
    }

    /// Xoá khách trong một giao dịch: jobs nhắm tới khách/identity của
    /// khách, hội thoại đã gắn khách, identities, thẻ/ghi chú/lịch hẹn/
    /// đơn/consent và trạng thái an toàn của các hội thoại đó.
    public func deleteCustomer(id: UUID) {
        perform(()) {
            try transactionLocked {
                let customerID = id.uuidString
                // Hội thoại của khách: xoá safety takeover/dedupe theo khoá.
                let conversationRows = try payloadsLocked(
                    "SELECT payload FROM conversations WHERE customer_id=?", [.text(customerID)])
                for row in conversationRows {
                    guard let summary = decode(SGConversationSummary.self, row) else { continue }
                    // Khoá takeover là khoá chính xác: xoá theo tiền tố sẽ
                    // xoá lan hội thoại có ID bắt đầu giống nhau (u1 -> u12).
                    try runLocked(
                        "DELETE FROM safety_state WHERE key=?",
                        [.text("takeover.\(summary.key.description)")])
                    for prefix in [
                        "dedupe.coordinator.\(summary.key.description)/",
                        "dedupe.zalo.\(summary.key.description)/",
                    ] {
                        try runLocked(
                            "DELETE FROM safety_state WHERE key LIKE ? ESCAPE '\\'",
                            [.text(Self.escapedLikePrefix(prefix) + "%")])
                    }
                    try runLocked(
                        "DELETE FROM safety_state WHERE key=?",
                        [.text(Self.chatHistoryKey(summary.key))])
                }
                try scrubAutomationBlobsLocked(
                    account: nil, customerID: id,
                    conversationDescriptions: Set(conversationRows.compactMap {
                        decode(SGConversationSummary.self, $0)?.key.description
                    }))
                // Cửa sổ Facebook theo PSID của identity khách.
                let identityRows = try rowsLocked(
                    "SELECT platform, remote_user_id, local_account_id FROM customer_identities WHERE customer_id=?",
                    [.text(customerID)])
                for row in identityRows where row.count == 3 {
                    guard let remote = row[1], let local = row[2] else { continue }
                    try runLocked(
                        "DELETE FROM safety_state WHERE key LIKE ? ESCAPE '\\'",
                        [.text(Self.escapedLikePrefix("facebookPage.\(local).window.\(remote)") + "%")])
                }
                // Jobs: theo metadata customerID hoặc người nhận khớp identity.
                try runLocked(
                    "DELETE FROM jobs WHERE payload LIKE ? ESCAPE '\\'",
                    [.text("%\"customerID\":\"\(customerID)\"%")])
                try runLocked(
                    """
                    DELETE FROM jobs WHERE EXISTS (
                        SELECT 1 FROM customer_identities ci
                        WHERE ci.customer_id=?
                          AND ci.platform=jobs.platform
                          AND ci.local_account_id=jobs.local_account_id
                          AND ci.remote_user_id=jobs.remote_conversation_id)
                    """, [.text(customerID)])
                try runLocked("DELETE FROM conversations WHERE customer_id=?", [.text(customerID)])
                // Tiền đối soát/vận đơn gắn theo đơn: xoá cùng khách,
                // không để bản ghi tiền mồ côi trỏ đơn đã mất. Khoản
                // tiền chưa gán đơn (order_id NULL) không thuộc khách
                // nào nên giữ lại trong hộp chờ đối soát.
                for table in ["payments", "shipments"] {
                    try runLocked(
                        "DELETE FROM \(table) WHERE order_id IN (SELECT id FROM orders WHERE customer_id=?)",
                        [.text(customerID)])
                }
                for table in ["customer_identities", "customer_tags", "notes",
                              "appointments", "orders", "consent"] {
                    try runLocked("DELETE FROM \(table) WHERE customer_id=?", [.text(customerID)])
                }
                try scrubConsentRecordsLocked { $0.filter { $0.customerID != id } }
                try runLocked("DELETE FROM customers WHERE id=?", [.text(customerID)])
            }
        }
    }

    // MARK: - CRM: đơn hàng, lịch hẹn, sản phẩm, gộp khách

    /// Lưu đơn vào bảng `orders` (cột truy vấn + payload JSON đầy đủ).
    /// Khách không còn tồn tại thì không tạo đơn mồ côi.
    @discardableResult
    public func upsertOrder(_ order: SGOrder) -> Bool {
        perform(false) {
            try transactionLockedResult {
                let owners = try payloadsLocked(
                    "SELECT payload FROM customers WHERE id=?",
                    [.text(order.customerID.uuidString)])
                guard !owners.isEmpty else { return false }
                try runLocked(
                    """
                    INSERT INTO orders (id, customer_id, total_vnd, state, created_at, payload)
                    VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        customer_id=excluded.customer_id, total_vnd=excluded.total_vnd,
                        state=excluded.state, created_at=excluded.created_at,
                        payload=excluded.payload
                    """,
                    [.text(order.id.uuidString), .text(order.customerID.uuidString),
                     .int(Int64(order.totalVND)), .text(order.state.rawValue),
                     .double(order.createdAt.timeIntervalSince1970),
                     .text(try encode(order))])
                return true
            }
        }
    }

    public func order(id: UUID) -> SGOrder? {
        perform(nil) {
            try payloadsLocked("SELECT payload FROM orders WHERE id=?",
                               [.text(id.uuidString)])
                .first.flatMap { decode(SGOrder.self, $0) }
        }
    }

    public func allOrders() -> [SGOrder] {
        perform([]) {
            try payloadsLocked(
                "SELECT payload FROM orders ORDER BY created_at DESC", [])
                .compactMap { decode(SGOrder.self, $0) }
        }
    }

    public func orders(customerID: UUID) -> [SGOrder] {
        perform([]) {
            try payloadsLocked(
                """
                SELECT payload FROM orders WHERE customer_id=?
                ORDER BY created_at DESC
                """, [.text(customerID.uuidString)])
                .compactMap { decode(SGOrder.self, $0) }
        }
    }

    @discardableResult
    public func deleteOrder(id: UUID) -> Bool {
        perform(false) {
            try transactionLockedResult {
                // Vận đơn của đơn xoá theo đơn (tầng app đã chặn xoá
                // đơn còn bản ghi tiền, nên tiền không mất lặng lẽ;
                // ở tầng lưu trữ vẫn xoá kèm để không còn mồ côi).
                try runLocked(
                    "DELETE FROM shipments WHERE order_id=?", [.text(id.uuidString)])
                try runLocked(
                    "DELETE FROM payments WHERE order_id=?", [.text(id.uuidString)])
                return try runLockedReturningChanges(
                    "DELETE FROM orders WHERE id=?", [.text(id.uuidString)]) > 0
            }
        }
    }

    // MARK: - CRM: đối soát thanh toán & vận chuyển (bảng v3)

    /// Lưu bản ghi tiền. Gán vào đơn không tồn tại thì từ chối (không
    /// tạo tiền mồ côi); chưa gán đơn (orderID nil) là hộp chờ đối
    /// soát hợp lệ. Trùng mã giao dịch do tầng app/báo cáo xử lý,
    /// tầng lưu trữ không chặn cứng để khôi phục sao lưu không hỏng.
    @discardableResult
    public func upsertPayment(_ payment: SGPaymentRecord) -> Bool {
        perform(false) {
            try transactionLockedResult {
                if let orderID = payment.orderID {
                    let owners = try payloadsLocked(
                        "SELECT payload FROM orders WHERE id=?",
                        [.text(orderID.uuidString)])
                    guard !owners.isEmpty else { return false }
                }
                try runLocked(
                    """
                    INSERT INTO payments (id, order_id, amount_vnd, method, direction,
                        reference_key, received_at, payload)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        order_id=excluded.order_id, amount_vnd=excluded.amount_vnd,
                        method=excluded.method, direction=excluded.direction,
                        reference_key=excluded.reference_key,
                        received_at=excluded.received_at, payload=excluded.payload
                    """,
                    [.text(payment.id.uuidString),
                     .textOrNull(payment.orderID?.uuidString),
                     .int(Int64(payment.amountVND)), .text(payment.method.rawValue),
                     .text(payment.direction.rawValue), .text(payment.referenceKey),
                     .double(payment.receivedAt.timeIntervalSince1970),
                     .text(try encode(payment))])
                return true
            }
        }
    }

    public func payment(id: UUID) -> SGPaymentRecord? {
        perform(nil) {
            try payloadsLocked("SELECT payload FROM payments WHERE id=?",
                               [.text(id.uuidString)])
                .first.flatMap { decode(SGPaymentRecord.self, $0) }
        }
    }

    /// Mới nhất trước; khoản chưa gán đơn nằm lẫn theo thời gian để
    /// hộp chờ đối soát thấy ngay khoản vừa vào.
    public func allPayments() -> [SGPaymentRecord] {
        perform([]) {
            try payloadsLocked(
                "SELECT payload FROM payments ORDER BY received_at DESC", [])
                .compactMap { decode(SGPaymentRecord.self, $0) }
        }
    }

    public func payments(orderID: UUID) -> [SGPaymentRecord] {
        perform([]) {
            try payloadsLocked(
                """
                SELECT payload FROM payments WHERE order_id=?
                ORDER BY received_at ASC
                """, [.text(orderID.uuidString)])
                .compactMap { decode(SGPaymentRecord.self, $0) }
        }
    }

    @discardableResult
    public func deletePayment(id: UUID) -> Bool {
        perform(false) {
            try runLockedReturningChanges(
                "DELETE FROM payments WHERE id=?", [.text(id.uuidString)]) > 0
        }
    }

    /// Lưu vận đơn. Đơn không tồn tại thì từ chối, không tạo kiện
    /// mồ côi không biết thuộc đơn nào.
    @discardableResult
    public func upsertShipment(_ shipment: SGShipment) -> Bool {
        perform(false) {
            try transactionLockedResult {
                let owners = try payloadsLocked(
                    "SELECT payload FROM orders WHERE id=?",
                    [.text(shipment.orderID.uuidString)])
                guard !owners.isEmpty else { return false }
                try runLocked(
                    """
                    INSERT INTO shipments (id, order_id, carrier, tracking_code,
                        status, cod_amount_vnd, created_at, payload)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        order_id=excluded.order_id, carrier=excluded.carrier,
                        tracking_code=excluded.tracking_code,
                        status=excluded.status,
                        cod_amount_vnd=excluded.cod_amount_vnd,
                        created_at=excluded.created_at, payload=excluded.payload
                    """,
                    [.text(shipment.id.uuidString),
                     .text(shipment.orderID.uuidString),
                     .text(shipment.carrier.rawValue), .text(shipment.trackingCode),
                     .text(shipment.status.rawValue),
                     .int(Int64(shipment.codAmountVND)),
                     .double(shipment.createdAt.timeIntervalSince1970),
                     .text(try encode(shipment))])
                return true
            }
        }
    }

    public func shipment(id: UUID) -> SGShipment? {
        perform(nil) {
            try payloadsLocked("SELECT payload FROM shipments WHERE id=?",
                               [.text(id.uuidString)])
                .first.flatMap { decode(SGShipment.self, $0) }
        }
    }

    public func allShipments() -> [SGShipment] {
        perform([]) {
            try payloadsLocked(
                "SELECT payload FROM shipments ORDER BY created_at DESC", [])
                .compactMap { decode(SGShipment.self, $0) }
        }
    }

    public func shipments(orderID: UUID) -> [SGShipment] {
        perform([]) {
            try payloadsLocked(
                """
                SELECT payload FROM shipments WHERE order_id=?
                ORDER BY created_at ASC
                """, [.text(orderID.uuidString)])
                .compactMap { decode(SGShipment.self, $0) }
        }
    }

    @discardableResult
    public func deleteShipment(id: UUID) -> Bool {
        perform(false) {
            try runLockedReturningChanges(
                "DELETE FROM shipments WHERE id=?", [.text(id.uuidString)]) > 0
        }
    }

    /// Lưu lịch hẹn vào bảng `appointments`. Khách không còn tồn tại
    /// thì không tạo lịch mồ côi.
    @discardableResult
    public func upsertAppointment(_ appointment: SGAppointment) -> Bool {
        perform(false) {
            try transactionLockedResult {
                let owners = try payloadsLocked(
                    "SELECT payload FROM customers WHERE id=?",
                    [.text(appointment.customerID.uuidString)])
                guard !owners.isEmpty else { return false }
                try runLocked(
                    """
                    INSERT INTO appointments (id, customer_id, title, due_at, done, payload)
                    VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        customer_id=excluded.customer_id, title=excluded.title,
                        due_at=excluded.due_at, done=excluded.done,
                        payload=excluded.payload
                    """,
                    [.text(appointment.id.uuidString),
                     .text(appointment.customerID.uuidString),
                     .text(appointment.title),
                     .double(appointment.dueAt.timeIntervalSince1970),
                     .int(appointment.isDone ? 1 : 0),
                     .text(try encode(appointment))])
                return true
            }
        }
    }

    public func appointment(id: UUID) -> SGAppointment? {
        perform(nil) {
            try payloadsLocked("SELECT payload FROM appointments WHERE id=?",
                               [.text(id.uuidString)])
                .first.flatMap { decode(SGAppointment.self, $0) }
        }
    }

    /// Lịch chưa xong trước (gần nhất trước), lịch đã xong ở cuối.
    public func allAppointments() -> [SGAppointment] {
        perform([]) {
            try payloadsLocked(
                "SELECT payload FROM appointments ORDER BY done ASC, due_at ASC", [])
                .compactMap { decode(SGAppointment.self, $0) }
        }
    }

    @discardableResult
    public func deleteAppointment(id: UUID) -> Bool {
        perform(false) {
            try runLockedReturningChanges(
                "DELETE FROM appointments WHERE id=?", [.text(id.uuidString)]) > 0
        }
    }

    /// Đồng bộ catalog sản phẩm vào bảng `products`: sản phẩm không còn
    /// trong catalog bị xoá khỏi bảng (đơn cũ giữ tên/giá chụp trong
    /// payload đơn nên không mất lịch sử).
    @discardableResult
    public func syncCatalogProducts(_ products: [SGCRMProductRecord]) -> Bool {
        perform(false) {
            try transactionLocked {
                let ids = Set(products.map(\.id))
                let existing = try rowsLocked("SELECT id FROM products", [])
                for row in existing {
                    guard let id = row.first.flatMap({ $0 }), !ids.contains(id)
                    else { continue }
                    try runLocked("DELETE FROM products WHERE id=?", [.text(id)])
                }
                for product in products where !product.id.isEmpty {
                    try runLocked(
                        """
                        INSERT INTO products (id, name, price_vnd, stock, active)
                        VALUES (?, ?, ?, ?, ?)
                        ON CONFLICT(id) DO UPDATE SET
                            name=excluded.name, price_vnd=excluded.price_vnd,
                            stock=excluded.stock, active=excluded.active
                        """,
                        [.text(product.id), .text(product.name),
                         .int(Int64(product.priceVND)),
                         product.stock.map { Bind.int(Int64($0)) } ?? .null,
                         .int(product.isActive ? 1 : 0)])
                }
            }
            return true
        }
    }

    public func catalogProducts() -> [SGCRMProductRecord] {
        perform([]) {
            // SQLite ORDER BY name dùng collation nhị phân nên "Áo" xếp
            // sau "Quần"; sắp theo locale tiếng Việt ở tầng Swift.
            try rowsLocked(
                "SELECT id, name, price_vnd, stock, active FROM products",
                []).compactMap { row in
                    guard row.count == 5, let id = row[0], let name = row[1]
                    else { return nil }
                    return SGCRMProductRecord(
                        id: id, name: name,
                        priceVND: row[2].flatMap(Int.init) ?? 0,
                        stock: row[3].flatMap(Int.init),
                        isActive: (row[4].flatMap(Int.init) ?? 1) != 0)
                }.sorted {
                    let order = $0.name.localizedStandardCompare($1.name)
                    return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
                }
        }
    }

    /// Gộp hồ sơ phụ vào hồ sơ chính trong một giao dịch: đơn hàng, lịch
    /// hẹn, hội thoại, ghi chú, nhãn, đồng ý và job đang chờ đều chuyển
    /// sang hồ sơ chính rồi mới xoá hồ sơ phụ. Đồng ý trùng khoá sau khi
    /// gộp: thu hồi thắng đồng ý. Trả hồ sơ đã gộp, nil nếu không gộp được.
    @discardableResult
    public func mergeCustomers(primaryID: UUID, secondaryID: UUID) -> SGCustomer? {
        guard primaryID != secondaryID else { return nil }
        return perform(nil) {
            try transactionLockedResult { () -> SGCustomer? in
                let primaryRows = try payloadsLocked(
                    "SELECT payload FROM customers WHERE id=?", [.text(primaryID.uuidString)])
                let secondaryRows = try payloadsLocked(
                    "SELECT payload FROM customers WHERE id=?", [.text(secondaryID.uuidString)])
                guard let primary = primaryRows.first.flatMap({ decode(SGCustomer.self, $0) }),
                      let secondary = secondaryRows.first.flatMap({ decode(SGCustomer.self, $0) })
                else { return nil }
                let merged = SGCustomerMerger.preview(
                    primary: primary, secondary: secondary).merged
                let primaryText = primaryID.uuidString
                let secondaryText = secondaryID.uuidString

                // Đơn + lịch hẹn: đổi cột và payload.
                for row in try payloadsLocked(
                    "SELECT payload FROM orders WHERE customer_id=?", [.text(secondaryText)]) {
                    guard var order = decode(SGOrder.self, row) else { continue }
                    order.customerID = primaryID
                    try runLocked(
                        "UPDATE orders SET customer_id=?, payload=? WHERE id=?",
                        [.text(primaryText), .text(try encode(order)),
                         .text(order.id.uuidString)])
                }
                for row in try payloadsLocked(
                    "SELECT payload FROM appointments WHERE customer_id=?",
                    [.text(secondaryText)]) {
                    guard var appointment = decode(SGAppointment.self, row) else { continue }
                    appointment.customerID = primaryID
                    try runLocked(
                        "UPDATE appointments SET customer_id=?, payload=? WHERE id=?",
                        [.text(primaryText), .text(try encode(appointment)),
                         .text(appointment.id.uuidString)])
                }
                // Hội thoại đã gắn khách phụ chuyển sang khách chính.
                for row in try payloadsLocked(
                    "SELECT payload FROM conversations WHERE customer_id=?",
                    [.text(secondaryText)]) {
                    guard var summary = decode(SGConversationSummary.self, row) else { continue }
                    summary.customerID = primaryID
                    try runLocked(
                        """
                        UPDATE conversations SET customer_id=?, payload=?
                        WHERE platform=? AND local_account_id=?
                          AND remote_conversation_id=?
                        """,
                        [.text(primaryText), .text(try encode(summary)),
                         .text(summary.key.account.platform.rawValue),
                         .text(summary.key.account.localAccountID),
                         .text(summary.key.remoteConversationID)])
                }
                // Job đang chờ: metadata customerID trỏ sang hồ sơ chính để
                // kiểm tra consent/opt-out lúc gửi dùng đúng hồ sơ gộp.
                for row in try payloadsLocked(
                    "SELECT payload FROM jobs WHERE payload LIKE ? ESCAPE '\\'",
                    [.text("%\"customerID\":\"\(secondaryText)\"%")]) {
                    guard var job = decode(SGJob.self, row),
                          job.payload?.metadata["customerID"] == secondaryText
                    else { continue }
                    job.payload?.metadata["customerID"] = primaryText
                    try runLocked(
                        "UPDATE jobs SET payload=? WHERE id=?",
                        [.text(try encode(job)), .text(job.id.uuidString)])
                }
                try runLocked(
                    "UPDATE notes SET customer_id=? WHERE customer_id=?",
                    [.text(primaryText), .text(secondaryText)])
                try runLocked(
                    """
                    INSERT OR IGNORE INTO customer_tags (customer_id, tag_id)
                    SELECT ?, tag_id FROM customer_tags WHERE customer_id=?
                    """, [.text(primaryText), .text(secondaryText)])
                try runLocked(
                    "DELETE FROM customer_tags WHERE customer_id=?", [.text(secondaryText)])
                try runLocked(
                    """
                    INSERT OR IGNORE INTO consent
                        (customer_id, purpose, granted, updated_at)
                    SELECT ?, purpose, granted, updated_at FROM consent
                    WHERE customer_id=?
                    """, [.text(primaryText), .text(secondaryText)])
                // Thu hồi của hồ sơ phụ thắng đồng ý sẵn có của hồ sơ chính.
                try runLocked(
                    """
                    UPDATE consent SET granted=0
                    WHERE customer_id=? AND purpose IN (
                        SELECT purpose FROM consent
                        WHERE customer_id=? AND granted=0)
                    """, [.text(primaryText), .text(secondaryText)])
                try runLocked(
                    "DELETE FROM consent WHERE customer_id=?", [.text(secondaryText)])
                try scrubConsentRecordsLocked { records in
                    var remapped = records.map { record -> SGConsentRecord in
                        var record = record
                        if record.customerID == secondaryID {
                            record.customerID = primaryID
                        }
                        return record
                    }
                    // Trùng khoá sau gộp: bản thu hồi thắng, còn lại giữ
                    // bản mới nhất.
                    var byKey: [String: SGConsentRecord] = [:]
                    for record in remapped {
                        let key = "\(record.customerID)|\(record.purpose.rawValue)|"
                            + "\(record.platform?.rawValue ?? "")|\(record.account?.description ?? "")"
                        if let existing = byKey[key] {
                            if existing.granted, !record.granted {
                                byKey[key] = record
                            } else if existing.granted == record.granted,
                                      record.updatedAt > existing.updatedAt {
                                byKey[key] = record
                            }
                        } else {
                            byKey[key] = record
                        }
                    }
                    remapped = Array(byKey.values)
                    return remapped
                }
                // Hồ sơ chính nhận toàn bộ danh tính; xoá hồ sơ phụ sau cùng.
                try runLocked(
                    """
                    UPDATE customers SET display_name=?, phone=?, stage=?,
                        score=?, opted_out=?, next_follow_up_at=?, payload=?
                    WHERE id=?
                    """,
                    [.text(merged.displayName), .textOrNull(merged.phone),
                     .text(merged.stage.rawValue), .int(Int64(merged.score)),
                     .int(merged.optedOut ? 1 : 0),
                     .doubleOrNull(merged.nextFollowUpAt?.timeIntervalSince1970),
                     .text(try encode(merged)), .text(primaryText)])
                try runLocked(
                    "DELETE FROM customer_identities WHERE customer_id IN (?, ?)",
                    [.text(primaryText), .text(secondaryText)])
                for identity in merged.identities {
                    try runLocked(
                        """
                        INSERT OR REPLACE INTO customer_identities
                            (customer_id, platform, remote_user_id, local_account_id)
                        VALUES (?, ?, ?, ?)
                        """,
                        [.text(primaryText), .text(identity.platform.rawValue),
                         .text(identity.remoteUserID),
                         .text(identity.account.localAccountID)])
                }
                try runLocked(
                    "DELETE FROM customers WHERE id=?", [.text(secondaryText)])
                return merged
            }
        }
    }

    // MARK: - Jobs bền vững (hàng đợi gửi)

    /// Lưu/cập nhật job có kiểm tra an toàn:
    /// - job mới trùng `idempotency_key` với job khác bị bỏ qua (không
    ///   INSERT OR REPLACE xoá job cũ rồi xếp lại gửi trùng);
    /// - cập nhật phải là chuyển trạng thái hợp lệ từ trạng thái đã lưu
    ///   (bản sao cũ của worker không ghi đè unknown/terminal thành
    ///   queued để gửi lại), khoá idempotency không đổi được;
    /// - cập nhật cùng trạng thái nhưng cũ hơn bản đã lưu bị bỏ qua.
    public func upsertJob(_ job: SGJob) {
        perform(()) {
            #if canImport(SQLite3)
            try transactionLocked {
                let existingRows = try payloadsLocked(
                    "SELECT payload FROM jobs WHERE id=?", [.text(job.id.uuidString)])
                if let existing = existingRows.first.flatMap({ decode(SGJob.self, $0) }) {
                    guard existing.idempotencyKey == job.idempotencyKey else { return }
                    if existing.state == job.state {
                        guard job.updatedAt >= existing.updatedAt else { return }
                    } else {
                        guard existing.state.canTransition(to: job.state) else { return }
                    }
                    try insertJobLocked(job, replace: true)
                    return
                }
                if !existingRows.isEmpty {
                    // Hàng cũ payload hỏng/thiếu: không ghi đè mù quáng.
                    return
                }
                let keyRows = try payloadsLocked(
                    "SELECT payload FROM jobs WHERE idempotency_key=?",
                    [.text(job.idempotencyKey)])
                guard keyRows.isEmpty else { return }
                try insertJobLocked(job, replace: false)
            }
            #else
            throw SGBusinessStorageError.sqliteUnavailable
            #endif
        }
    }

    public func job(id: UUID) -> SGJob? {
        perform(nil) {
            try payloadsLocked("SELECT payload FROM jobs WHERE id=?", [.text(id.uuidString)])
                .first.flatMap { decode(SGJob.self, $0) }
        }
    }

    public func job(idempotencyKey: String) -> SGJob? {
        perform(nil) {
            try payloadsLocked("SELECT payload FROM jobs WHERE idempotency_key=?",
                               [.text(idempotencyKey)])
                .first.flatMap { decode(SGJob.self, $0) }
        }
    }

    public func jobs(account: SGAccountKey? = nil, state: SGJobState? = nil) -> [SGJob] {
        perform([]) {
            var conditions: [String] = []
            var binds: [Bind] = []
            if let account {
                conditions.append("platform=? AND local_account_id=?")
                binds += [.text(account.platform.rawValue), .text(account.localAccountID)]
            }
            if let state {
                conditions.append("state=?")
                binds.append(.text(state.rawValue))
            }
            let sql = """
                SELECT payload FROM jobs
                \(conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND "))
                ORDER BY priority DESC, created_at ASC
                """
            return try payloadsLocked(sql, binds).compactMap { decode(SGJob.self, $0) }
        }
    }

    /// Job tới hạn gửi của một nick, ưu tiên cao trước, cũ trước.
    public func readyJobs(account: SGAccountKey, now: Date = Date()) -> [SGJob] {
        perform([]) {
            try payloadsLocked(
                """
                SELECT payload FROM jobs
                WHERE platform=? AND local_account_id=? AND state=? AND not_before<=?
                ORDER BY priority DESC, created_at ASC
                """,
                [.text(account.platform.rawValue), .text(account.localAccountID),
                 .text(SGJobState.queued.rawValue),
                 .double(now.timeIntervalSince1970)])
                .compactMap { decode(SGJob.self, $0) }
        }
    }

    // MARK: - SGJobStore: hàng đợi bền vững

    /// Xếp job mới với idempotency vĩnh viễn: khoá đã từng tồn tại
    /// (kể cả job terminal) thì trả false, không ghi đè job cũ.
    @discardableResult
    public func enqueueJob(_ job: SGJob) -> Bool {
        perform(false) {
            #if canImport(SQLite3)
            return try transactionLockedResult {
                if try !payloadsLocked(
                    "SELECT payload FROM jobs WHERE idempotency_key=?",
                    [.text(job.idempotencyKey)]).isEmpty {
                    return false
                }
                try insertJobLocked(job, replace: false)
                return true
            }
            #else
            throw SGBusinessStorageError.sqliteUnavailable
            #endif
        }
    }


    /// Claim nguyên tử: BEGIN IMMEDIATE + chọn job queued tới hạn ưu tiên
    /// cao nhất + chuyển running/gắn lease trong cùng giao dịch, nên hai
    /// worker (kể cả hai tiến trình cùng file DB) không claim trùng.
    public func claimNextJob(account: SGAccountKey, owner: String, now: Date,
                             leaseDuration: TimeInterval) -> SGJob? {
        claimNextJob(account: account, channels: nil, owner: owner,
                     now: now, leaseDuration: leaseDuration)
    }

    /// Claim chỉ job thuộc `channels`: job kênh khác cùng tài khoản bị
    /// bỏ qua nguyên trạng (không claim, không unknown), quét theo lô
    /// trong cùng giao dịch để job kênh khác đứng đầu không chặn hàng.
    public func claimNextJob(account: SGAccountKey, channels: Set<SGJobChannel>,
                             owner: String, now: Date,
                             leaseDuration: TimeInterval) -> SGJob? {
        claimNextJob(account: account, channels: Optional(channels), owner: owner,
                     now: now, leaseDuration: leaseDuration)
    }

    private func claimNextJob(account: SGAccountKey, channels: Set<SGJobChannel>?,
                              owner: String, now: Date,
                              leaseDuration: TimeInterval) -> SGJob? {
        perform(nil) {
            #if canImport(SQLite3)
            return try transactionLockedResult { () -> SGJob? in
                // Recovery lười: lease hết hạn của nick này sang unknown
                // trước khi claim, không để job kẹt running vĩnh viễn.
                _ = try recoverExpiredLeasesLocked(account: account, now: now)
                var claimed: SGJob?
                var offset = 0
                // Quét tối đa 20 lô x 50: đủ vượt qua job kênh khác/hỏng
                // đứng đầu mà vẫn có trần trong một giao dịch.
                for _ in 0..<20 where claimed == nil {
                let rows = try rowsLocked(
                    """
                    SELECT id, payload FROM jobs
                    WHERE platform=? AND local_account_id=? AND state=? AND not_before<=?
                    ORDER BY priority DESC, created_at ASC LIMIT 50 OFFSET ?
                    """,
                    [.text(account.platform.rawValue), .text(account.localAccountID),
                     .text(SGJobState.queued.rawValue),
                     .double(now.timeIntervalSince1970), .int(Int64(offset))])
                if rows.isEmpty { break }
                offset += rows.count
                for row in rows {
                    guard row.count == 2, let jobID = row[0] else { continue }
                    guard var job = decode(SGJob.self, row[1]) else {
                        // Job payload hỏng đứng đầu hàng không được chặn
                        // mọi job sau: đánh dấu unknown ở cột trạng thái
                        // (không tự gửi lại) rồi xét job kế tiếp.
                        try runLocked(
                            "UPDATE jobs SET state=?, last_error=? WHERE id=?",
                            [.text(SGJobState.unknown.rawValue),
                             .text("corrupt-payload"), .text(jobID)])
                        continue
                    }
                    if let channels,
                       !(job.payload.map { channels.contains($0.channel) } ?? false) {
                        continue
                    }
                    guard job.transition(to: .running) else { continue }
                    claimed = job
                    break
                }
                }
                guard var job = claimed else { return nil }
                job.attempts += 1
                job.leaseOwner = owner
                job.leaseExpiresAt = now.addingTimeInterval(min(3600, max(10, leaseDuration)))
                job.updatedAt = now
                try insertJobLocked(job, replace: true)
                return job
            }
            #else
            throw SGBusinessStorageError.sqliteUnavailable
            #endif
        }
    }

    public func updateJob(_ job: SGJob) { upsertJob(job) }

    @discardableResult
    public func recoverExpiredJobLeases(now: Date) -> [SGJob] {
        perform([]) {
            #if canImport(SQLite3)
            return try transactionLockedResult {
                try recoverExpiredLeasesLocked(account: nil, now: now)
            }
            #else
            throw SGBusinessStorageError.sqliteUnavailable
            #endif
        }
    }

    #if canImport(SQLite3)
    private func insertJobLocked(_ job: SGJob, replace: Bool) throws {
        try runLocked(
            """
            INSERT \(replace ? "OR REPLACE" : "") INTO jobs (id, idempotency_key, platform, local_account_id,
                remote_conversation_id, priority, state, attempts, created_at, not_before,
                last_error, payload)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [.text(job.id.uuidString), .text(job.idempotencyKey),
             .text(job.account.platform.rawValue), .text(job.account.localAccountID),
             .textOrNull(job.conversation?.remoteConversationID),
             .int(Int64(job.priority.rawValue)), .text(job.state.rawValue),
             .int(Int64(job.attempts)), .double(job.createdAt.timeIntervalSince1970),
             .double(job.notBefore.timeIntervalSince1970), .textOrNull(job.lastError),
             .text(try encode(job))])
    }

    private func recoverExpiredLeasesLocked(account: SGAccountKey?, now: Date) throws -> [SGJob] {
        var sql = "SELECT payload FROM jobs WHERE state=?"
        var binds: [Bind] = [.text(SGJobState.running.rawValue)]
        if let account {
            sql += " AND platform=? AND local_account_id=?"
            binds += [.text(account.platform.rawValue), .text(account.localAccountID)]
        }
        var recovered: [SGJob] = []
        // Lấy cả id để job payload hỏng cũng rời trạng thái running.
        let idSQL = sql.replacingOccurrences(
            of: "SELECT payload FROM jobs", with: "SELECT id, payload FROM jobs")
        for row in try rowsLocked(idSQL, binds) {
            guard row.count == 2, let jobID = row[0] else { continue }
            guard var job = decode(SGJob.self, row[1]) else {
                try runLocked(
                    "UPDATE jobs SET state=?, last_error=? WHERE id=?",
                    [.text(SGJobState.unknown.rawValue),
                     .text("corrupt-payload"), .text(jobID)])
                continue
            }
            guard (job.leaseExpiresAt ?? .distantPast) <= now else { continue }
            _ = job.transition(to: .unknown)
            job.lastError = "lease-expired"
            job.updatedAt = now
            try insertJobLocked(job, replace: true)
            recovered.append(job)
        }
        return recovered
    }
    #endif

    public func deleteJob(id: UUID) {
        perform(()) {
            try runLocked("DELETE FROM jobs WHERE id=?", [.text(id.uuidString)])
        }
    }

    // MARK: - Trạng thái an toàn bền vững (SGSafetyStateStore, bảng v2)

    /// Chỉ cho test migration (@testable): hạ file DB xuống schema cũ
    /// (bỏ bảng safety_state, đặt lại user_version) trong khi giữ nguyên
    /// dữ liệu nghiệp vụ, để chứng minh mở lại nâng cấp không mất dữ liệu.
    static func simulateLegacySchemaForTesting(path: String, version: Int) {
        #if canImport(SQLite3)
        var handle: OpaquePointer?
        guard sqlite3_open(path, &handle) == SQLITE_OK, let handle else { return }
        sqlite3_exec(handle, "DROP TABLE IF EXISTS safety_state", nil, nil, nil)
        if version < 3 {
            sqlite3_exec(handle, "DROP TABLE IF EXISTS payments", nil, nil, nil)
            sqlite3_exec(handle, "DROP TABLE IF EXISTS shipments", nil, nil, nil)
        }
        // Hình dạng v1 gốc chưa có cột payload: null hoá để chứng minh
        // backfill từ cột rời khôi phục được dữ liệu.
        for table in ["accounts", "conversations", "customers", "jobs"] {
            sqlite3_exec(handle, "UPDATE \(table) SET payload=NULL", nil, nil, nil)
        }
        sqlite3_exec(handle, "PRAGMA user_version=\(version)", nil, nil, nil)
        sqlite3_close(handle)
        #endif
    }

    /// Chỉ cho test (@testable): làm hỏng payload một job để chứng minh
    /// claim/recovery không bị job hỏng chặn đầu hàng.
    static func simulateCorruptJobPayloadForTesting(path: String, jobID: UUID) {
        #if canImport(SQLite3)
        var handle: OpaquePointer?
        guard sqlite3_open(path, &handle) == SQLITE_OK, let handle else { return }
        var statement: OpaquePointer?
        if sqlite3_prepare_v2(
            handle, "UPDATE jobs SET payload='{corrupt' WHERE id=?", -1,
            &statement, nil) == SQLITE_OK, let statement {
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(statement, 1, jobID.uuidString, -1, transient)
            sqlite3_step(statement)
            sqlite3_finalize(statement)
        }
        sqlite3_close(handle)
        #endif
    }

    /// Phiên bản schema hiện tại của file DB (để test/chẩn đoán migration).
    public func schemaVersion() -> Int {
        #if canImport(SQLite3)
        return perform(0) { try userVersionLocked() }
        #else
        return 0
        #endif
    }

    public func safetyData(forKey key: String) -> Data? {
        perform(nil) {
            try payloadsLocked(
                """
                SELECT value FROM safety_state
                WHERE key=? AND (expires_at IS NULL OR expires_at>?)
                """,
                [.text(key), .double(Date().timeIntervalSince1970)])
                .first.flatMap { $0 }
                .flatMap { Data(base64Encoded: $0) }
        }
    }

    public func setSafetyData(_ data: Data?, forKey key: String) {
        setSafetyData(data, forKey: key, expiresAt: nil)
    }

    public func setSafetyData(_ data: Data?, forKey key: String, expiresAt: Date?) {
        perform(()) {
            if let data {
                let now = Date().timeIntervalSince1970
                try runLocked(
                    """
                    INSERT INTO safety_state (key, value, created_at, updated_at, expires_at)
                    VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT(key) DO UPDATE SET
                        value=excluded.value, updated_at=excluded.updated_at,
                        expires_at=excluded.expires_at
                    """,
                    [.text(key), .text(data.base64EncodedString()),
                     .double(now), .double(now),
                     .doubleOrNull(expiresAt?.timeIntervalSince1970)])
            } else {
                try runLocked("DELETE FROM safety_state WHERE key=?", [.text(key)])
            }
        }
    }

    /// Chiếm khoá nguyên tử bằng một lệnh upsert có điều kiện: chỉ ghi
    /// khi khoá chưa có hoặc đã hết hạn. Hai kết nối/instance cùng DB
    /// cũng chỉ một bên nhận `changes == 1`.
    public func claimSafetyData(
        _ data: Data, forKey key: String, expiresAt: Date?, now: Date
    ) -> Bool {
        perform(false) {
            #if canImport(SQLite3)
            let epoch = now.timeIntervalSince1970
            return try runLockedReturningChanges(
                """
                INSERT INTO safety_state (key, value, created_at, updated_at, expires_at)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(key) DO UPDATE SET
                    value=excluded.value, created_at=excluded.created_at,
                    updated_at=excluded.updated_at, expires_at=excluded.expires_at
                WHERE safety_state.expires_at IS NOT NULL
                    AND safety_state.expires_at <= ?
                """,
                [.text(key), .text(data.base64EncodedString()),
                 .double(epoch), .double(epoch),
                 .doubleOrNull(expiresAt?.timeIntervalSince1970),
                 .double(epoch)]) == 1
            #else
            throw SGBusinessStorageError.sqliteUnavailable
            #endif
        }
    }

    /// CAS nguyên tử: một lệnh UPDATE/DELETE có điều kiện giá trị cũ.
    public func compareAndSwapSafetyData(
        forKey key: String, expected: Data?, newValue: Data?,
        expiresAt: Date?, now: Date
    ) -> Bool {
        perform(false) {
            #if canImport(SQLite3)
            let epoch = now.timeIntervalSince1970
            switch (expected, newValue) {
            case (nil, nil):
                return safetyDataLocked(forKey: key, now: now) == nil
            case (nil, let newValue?):
                return try runLockedReturningChanges(
                    """
                    INSERT INTO safety_state (key, value, created_at, updated_at, expires_at)
                    VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT(key) DO UPDATE SET
                        value=excluded.value, created_at=excluded.created_at,
                        updated_at=excluded.updated_at, expires_at=excluded.expires_at
                    WHERE safety_state.expires_at IS NOT NULL
                        AND safety_state.expires_at <= ?
                    """,
                    [.text(key), .text(newValue.base64EncodedString()),
                     .double(epoch), .double(epoch),
                     .doubleOrNull(expiresAt?.timeIntervalSince1970),
                     .double(epoch)]) == 1
            case (let expected?, nil):
                return try runLockedReturningChanges(
                    """
                    DELETE FROM safety_state
                    WHERE key=? AND value=?
                        AND (expires_at IS NULL OR expires_at>?)
                    """,
                    [.text(key), .text(expected.base64EncodedString()),
                     .double(epoch)]) == 1
            case (let expected?, let newValue?):
                return try runLockedReturningChanges(
                    """
                    UPDATE safety_state
                    SET value=?, updated_at=?, expires_at=?
                    WHERE key=? AND value=?
                        AND (expires_at IS NULL OR expires_at>?)
                    """,
                    [.text(newValue.base64EncodedString()), .double(epoch),
                     .doubleOrNull(expiresAt?.timeIntervalSince1970),
                     .text(key), .text(expected.base64EncodedString()),
                     .double(epoch)]) == 1
            }
            #else
            throw SGBusinessStorageError.sqliteUnavailable
            #endif
        }
    }

    public func safetyEntries(
        withPrefix prefix: String, now: Date
    ) -> [(key: String, data: Data)] {
        perform([]) {
            #if canImport(SQLite3)
            return try rowsLocked(
                """
                SELECT key, value FROM safety_state
                WHERE key LIKE ? ESCAPE '\\'
                    AND (expires_at IS NULL OR expires_at>?)
                ORDER BY key
                """,
                [.text(Self.escapedLikePrefix(prefix) + "%"),
                 .double(now.timeIntervalSince1970)])
                .compactMap { row in
                    guard row.count == 2, let key = row[0], let value = row[1],
                          let data = Data(base64Encoded: value) else { return nil }
                    return (key: key, data: data)
                }
            #else
            throw SGBusinessStorageError.sqliteUnavailable
            #endif
        }
    }

    /// Chiếm suất gửi nguyên tử: BEGIN IMMEDIATE, dọn sự kiện hết hạn của
    /// namespace, đếm cửa sổ 60 giây/24 giờ, ghi sự kiện mới nếu còn trần.
    /// Hai instance cùng file DB không vượt trần được.
    public func acquireSafetyRateLimitSlot(
        namespace: String, perMinute: Int, perDay: Int, now: Date
    ) -> Bool {
        perform(false) {
            #if canImport(SQLite3)
            return try transactionLockedResult {
                let epoch = now.timeIntervalSince1970
                let prefix = Self.escapedLikePrefix(namespace + ".") + "%"
                // `now` có thể là giờ hẹn tương lai (campaign giãn cách):
                // chỉ dọn sự kiện hết hạn theo giờ thật, không xoá sự kiện
                // vẫn còn tính cho gửi ngay hôm nay.
                let pruneEpoch = min(epoch, Date().timeIntervalSince1970)
                try runLocked(
                    """
                    DELETE FROM safety_state
                    WHERE key LIKE ? ESCAPE '\\'
                        AND expires_at IS NOT NULL AND expires_at<=?
                    """,
                    [.text(prefix), .double(pruneEpoch)])
                func count(since cutoff: Double) throws -> Int {
                    // Chỉ đếm (cutoff, epoch]: suất hẹn tương lai chưa tính
                    // cho lần chiếm hiện tại, tới giờ hẹn mới tính.
                    let rows = try payloadsLocked(
                        """
                        SELECT COUNT(*) FROM safety_state
                        WHERE key LIKE ? ESCAPE '\\' AND created_at>? AND created_at<=?
                        """,
                        [.text(prefix), .double(cutoff), .double(epoch)])
                    return rows.first.flatMap { $0 }.flatMap { Int($0) } ?? 0
                }
                guard try count(since: epoch - 60) < perMinute,
                      try count(since: epoch - 24 * 60 * 60) < perDay
                else { return false }
                try runLocked(
                    """
                    INSERT INTO safety_state (key, value, created_at, updated_at, expires_at)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                    [.text(namespace + "." + UUID().uuidString),
                     .text(Data("1".utf8).base64EncodedString()),
                     .double(epoch), .double(epoch),
                     .double(epoch + 24 * 60 * 60)])
                return true
            }
            #else
            throw SGBusinessStorageError.sqliteUnavailable
            #endif
        }
    }

    /// Nhả một suất đã chiếm tại đúng `date` trong namespace.
    public func releaseSafetyRateLimitSlot(namespace: String, at date: Date) {
        perform(()) {
            #if canImport(SQLite3)
            try runLocked(
                """
                DELETE FROM safety_state
                WHERE rowid = (
                    SELECT rowid FROM safety_state
                    WHERE key LIKE ? ESCAPE '\\' AND created_at=?
                    LIMIT 1)
                """,
                [.text(Self.escapedLikePrefix(namespace + ".") + "%"),
                 .double(date.timeIntervalSince1970)])
            #else
            throw SGBusinessStorageError.sqliteUnavailable
            #endif
        }
    }

    @discardableResult
    public func pruneExpiredSafetyData(now: Date) -> Int {
        perform(0) {
            #if canImport(SQLite3)
            return try runLockedReturningChanges(
                """
                DELETE FROM safety_state
                WHERE expires_at IS NOT NULL AND expires_at<=?
                """,
                [.double(now.timeIntervalSince1970)])
            #else
            throw SGBusinessStorageError.sqliteUnavailable
            #endif
        }
    }

    /// Dọn lịch sử cũ hơn mốc retention (30/90 ngày do người dùng chọn).
    ///
    /// Chỉ xoá lịch sử vận hành: tóm tắt hội thoại không ghim, tác vụ đã
    /// kết thúc (succeeded/failed/cancelled), nhật ký kiểm toán. KHÔNG
    /// xoá hồ sơ khách, đơn hàng, lịch hẹn, đồng ý nhận tin, tài khoản,
    /// proxy — đó là dữ liệu kinh doanh, chỉ mất khi xoá toàn bộ.
    /// Tác vụ unknown/deadLetter giữ lại: còn cần người vận hành xử lý,
    /// retention không được âm thầm chôn bằng chứng gửi chưa rõ kết quả.
    /// Hội thoại ghim giữ lại: ghim là ý muốn giữ của người dùng.
    @discardableResult
    public func pruneHistory(before cutoff: Date) -> SGHistoryPruneResult {
        perform(SGHistoryPruneResult()) {
            #if canImport(SQLite3)
            let epoch = cutoff.timeIntervalSince1970
            return try transactionLockedResult {
                let conversations = try runLockedReturningChanges(
                    "DELETE FROM conversations WHERE last_message_at<? AND is_pinned=0",
                    [.double(epoch)])
                // Job terminal cũ: scrub nội dung/người nhận/lỗi nhưng GIỮ
                // hàng + idempotency_key vĩnh viễn. Xoá hàng sẽ mất khoá
                // chống trùng, lập lại campaign sau retention có thể gửi
                // lại cho khách cũ.
                var jobs = 0
                let oldJobPayloads = try payloadsLocked(
                    """
                    SELECT payload FROM jobs
                    WHERE created_at<? AND state IN ('succeeded', 'failed', 'cancelled')
                    """,
                    [.double(epoch)])
                for raw in oldJobPayloads {
                    guard var job = decode(SGJob.self, raw) else { continue }
                    if job.payload == nil && job.lastError == nil { continue }
                    if var payload = job.payload {
                        payload.recipientID = ""
                        payload.text = nil
                        payload.attachmentRef = nil
                        payload.metadata = [:]
                        job.payload = payload
                    }
                    job.lastError = nil
                    job.leaseOwner = nil
                    job.leaseExpiresAt = nil
                    jobs += try runLockedReturningChanges(
                        "UPDATE jobs SET payload=?, last_error=NULL WHERE idempotency_key=?",
                        [.text(try encode(job)), .text(job.idempotencyKey)])
                }
                // Lịch sử chat đầy đủ và nhật ký mời nhóm cũng là lịch sử:
                // khoá không cập nhật từ trước cutoff thì xoá. Hội thoại
                // còn hoạt động gần đây giữ nguyên theo lựa chọn retention.
                _ = try runLockedReturningChanges(
                    """
                    DELETE FROM safety_state
                    WHERE updated_at<? AND (
                        key LIKE 'chat-history.v1.%'
                        OR key LIKE 'group-invite-log.v1.%'
                        OR key LIKE 'group-invited.%')
                    """,
                    [.double(epoch)])
                // audit_log chỉ có ở schema v1 đầy đủ; DB dev thiếu bảng
                // thì bỏ qua thay vì làm hỏng cả lượt dọn.
                var audit = 0
                if try tableExistsLocked("audit_log") {
                    audit = try runLockedReturningChanges(
                        "DELETE FROM audit_log WHERE created_at<?",
                        [.double(epoch)])
                }
                return SGHistoryPruneResult(
                    conversations: conversations, jobs: jobs, auditEntries: audit)
            }
            #else
            throw SGBusinessStorageError.sqliteUnavailable
            #endif
        }
    }

    /// Xoá TOÀN BỘ dữ liệu Business trong SQLite: mọi bảng, một giao
    /// dịch, secure_delete + VACUUM để nội dung cũ không nằm lại trong
    /// trang trống của tệp DB. Trả false nếu có lỗi (lastError ghi rõ);
    /// tầng app chỉ báo xoá xong khi hàm này trả true và đã xoá tiếp
    /// UserDefaults/Keychain/cache. Schema + user_version giữ nguyên để
    /// app dùng tiếp ngay như mới cài phần Business.
    @discardableResult
    public func wipeAllBusinessData() -> Bool {
        perform(false) {
            #if canImport(SQLite3)
            // Danh sách trắng cố định: chỉ bảng Business, không suy từ
            // sqlite_master để không bao giờ xoá nhầm bảng lạ.
            let tables = [
                "accounts", "proxies", "conversations", "customers",
                "customer_identities", "tags", "customer_tags", "notes",
                "appointments", "products", "orders", "payments", "shipments",
                "jobs", "consent",
                "audit_log", "safety_state",
            ]
            try executeLocked("PRAGMA secure_delete=ON")
            try transactionLocked {
                for table in tables {
                    if try tableExistsLocked(table) {
                        try runLocked("DELETE FROM \(table)", [])
                    }
                }
            }
            // VACUUM không chạy trong giao dịch; checkpoint trước để WAL
            // không giữ bản sao trang dữ liệu cũ sau khi xoá.
            try executeLocked("PRAGMA wal_checkpoint(TRUNCATE)")
            try executeLocked("VACUUM")
            try executeLocked("PRAGMA wal_checkpoint(TRUNCATE)")
            // Mọi bản sao lưu trước migration đều chứa dữ liệu cũ: giữ
            // lại bất kỳ bản nào cũng làm xoá toàn bộ thành giả.
            for backup in migrationBackupPaths() {
                try FileManager.default.removeItem(atPath: backup)
                guard !FileManager.default.fileExists(atPath: backup) else {
                    throw SGBusinessStorageError.statementFailed(
                        "migration-backup-delete-failed")
                }
            }
            applyFileProtection()
            return true
            #else
            throw SGBusinessStorageError.sqliteUnavailable
            #endif
        }
    }

    #if canImport(SQLite3)
    private func tableExistsLocked(_ table: String) throws -> Bool {
        let rows = try rowsLocked(
            "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
            [.text(table)])
        return !rows.isEmpty
    }
    #endif

    private static func escapedLikePrefix(_ prefix: String) -> String {
        prefix
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    #if canImport(SQLite3)
    private func safetyDataLocked(forKey key: String, now: Date) -> Data? {
        (try? payloadsLocked(
            """
            SELECT value FROM safety_state
            WHERE key=? AND (expires_at IS NULL OR expires_at>?)
            """,
            [.text(key), .double(now.timeIntervalSince1970)]))?
            .first.flatMap { $0 }
            .flatMap { Data(base64Encoded: $0) }
    }
    #endif

    /// Xoá mọi trạng thái an toàn theo tiền tố (vd khi xoá một nick/Page:
    /// `zalo.<nick>.`, `facebookPage.<page>.`).
    public func removeSafetyValues(withPrefix prefix: String) {
        perform(()) {
            // Escape ký tự đặc biệt của LIKE để tiền tố chứa %/_ không xoá lan.
            try runLocked(
                "DELETE FROM safety_state WHERE key LIKE ? ESCAPE '\\'",
                [.text(Self.escapedLikePrefix(prefix) + "%")])
        }
    }

    // MARK: - SQLite nội bộ (chỉ gọi trên serial queue)

    private enum Bind {
        case text(String)
        case int(Int64)
        case double(Double)
        case null

        static func textOrNull(_ value: String?) -> Bind { value.map(Bind.text) ?? .null }
        static func doubleOrNull(_ value: Double?) -> Bind { value.map(Bind.double) ?? .null }
    }

    private func encode<T: Encodable>(_ value: T) throws -> String {
        let data = try JSONEncoder().encode(value)
        guard let text = String(data: data, encoding: .utf8) else {
            throw SGBusinessStorageError.statementFailed("encode payload failed")
        }
        return text
    }

    private func decode<T: Decodable>(_ type: T.Type, _ payload: String?) -> T? {
        guard let payload, let data = payload.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    #if canImport(SQLite3)
    private func executeLocked(_ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(db, sql, nil, nil, &errorMessage)
        if result != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? "sqlite error \(result)"
            sqlite3_free(errorMessage)
            throw SGBusinessStorageError.statementFailed(message)
        }
    }

    private func prepareLocked(_ sql: String, _ binds: [Bind]) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw SGBusinessStorageError.statementFailed(
                db.map { String(cString: sqlite3_errmsg($0)) } ?? "prepare failed")
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, bind) in binds.enumerated() {
            let position = Int32(index + 1)
            switch bind {
            case .text(let value):
                sqlite3_bind_text(statement, position, value, -1, transient)
            case .int(let value):
                sqlite3_bind_int64(statement, position, value)
            case .double(let value):
                sqlite3_bind_double(statement, position, value)
            case .null:
                sqlite3_bind_null(statement, position)
            }
        }
        return statement
    }

    private func runLocked(_ sql: String, _ binds: [Bind]) throws {
        let statement = try prepareLocked(sql, binds)
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        guard result == SQLITE_DONE || result == SQLITE_ROW else {
            throw SGBusinessStorageError.statementFailed(
                db.map { String(cString: sqlite3_errmsg($0)) } ?? "step failed \(result)")
        }
    }

    /// Chạy lệnh ghi và trả số dòng bị ảnh hưởng (claim/CAS/prune).
    private func runLockedReturningChanges(_ sql: String, _ binds: [Bind]) throws -> Int {
        let statement = try prepareLocked(sql, binds)
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        guard result == SQLITE_DONE || result == SQLITE_ROW else {
            throw SGBusinessStorageError.statementFailed(
                db.map { String(cString: sqlite3_errmsg($0)) } ?? "step failed \(result)")
        }
        return Int(sqlite3_changes(db))
    }

    /// Đọc mọi cột dạng text của mọi dòng; NULL giữ nguyên nil.
    private func rowsLocked(_ sql: String, _ binds: [Bind]) throws -> [[String?]] {
        let statement = try prepareLocked(sql, binds)
        defer { sqlite3_finalize(statement) }
        var rows: [[String?]] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else {
                throw SGBusinessStorageError.statementFailed(
                    db.map { String(cString: sqlite3_errmsg($0)) } ?? "step failed \(result)")
            }
            var row: [String?] = []
            for column in 0..<sqlite3_column_count(statement) {
                if sqlite3_column_type(statement, column) == SQLITE_NULL {
                    row.append(nil)
                } else if let text = sqlite3_column_text(statement, column) {
                    row.append(String(cString: text))
                } else {
                    row.append(nil)
                }
            }
            rows.append(row)
        }
        return rows
    }

    /// Đọc cột payload (cột đầu tiên) của mọi dòng; NULL giữ nguyên nil.
    private func payloadsLocked(_ sql: String, _ binds: [Bind]) throws -> [String?] {
        let statement = try prepareLocked(sql, binds)
        defer { sqlite3_finalize(statement) }
        var rows: [String?] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else {
                throw SGBusinessStorageError.statementFailed(
                    db.map { String(cString: sqlite3_errmsg($0)) } ?? "step failed \(result)")
            }
            if sqlite3_column_type(statement, 0) == SQLITE_NULL {
                rows.append(nil)
            } else if let text = sqlite3_column_text(statement, 0) {
                rows.append(String(cString: text))
            } else {
                rows.append(nil)
            }
        }
        return rows
    }

    private func transactionLocked(_ body: () throws -> Void) throws {
        try executeLocked("BEGIN IMMEDIATE")
        do {
            try body()
            try executeLocked("COMMIT")
        } catch {
            try? executeLocked("ROLLBACK")
            throw error
        }
    }

    private func transactionLockedResult<T>(_ body: () throws -> T) throws -> T {
        try executeLocked("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try executeLocked("COMMIT")
            return result
        } catch {
            try? executeLocked("ROLLBACK")
            throw error
        }
    }

    private func userVersionLocked() throws -> Int {
        let statement = try prepareLocked("PRAGMA user_version", [])
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int(statement, 0))
    }

    /// Schema v1 chưa có cột payload; thêm cột nếu thiếu, không phá dữ liệu cũ.
    private func ensurePayloadColumnsLocked() throws {
        for table in ["accounts", "conversations", "customers", "jobs",
                      "appointments", "orders"] {
            let statement = try prepareLocked("PRAGMA table_info(\(table))", [])
            var columns: Set<String> = []
            while sqlite3_step(statement) == SQLITE_ROW {
                if let name = sqlite3_column_text(statement, 1) {
                    columns.insert(String(cString: name))
                }
            }
            sqlite3_finalize(statement)
            if !columns.contains("payload") {
                try executeLocked("ALTER TABLE \(table) ADD COLUMN payload TEXT")
            }
        }
    }

    /// DB schema v1 gốc chỉ có cột rời, chưa có cột payload: dựng lại
    /// payload JSON từ cột cho hàng payload NULL, nếu không mọi lần đọc
    /// (decode payload) đều bỏ qua và dữ liệu cũ coi như mất.
    private func backfillLegacyPayloadsLocked() throws {
        func double(_ value: String?) -> Double { value.flatMap(Double.init) ?? 0 }
        func int(_ value: String?) -> Int { value.flatMap(Int.init) ?? 0 }

        for row in try rowsLocked(
            """
            SELECT platform, local_account_id, display_name, state, proxy_id,
                   daily_send_limit
            FROM accounts WHERE payload IS NULL
            """, []) {
            guard row.count == 6, let platformRaw = row[0],
                  let platform = SGPlatform(rawValue: platformRaw),
                  let localID = row[1] else { continue }
            let account = SGBusinessAccount(
                key: SGAccountKey(platform: platform, localAccountID: localID),
                displayName: row[2] ?? localID,
                state: SGAccountState(rawValue: row[3] ?? "") ?? .needsLogin,
                proxyID: row[4],
                dailySendLimit: int(row[5]))
            try runLocked(
                "UPDATE accounts SET payload=? WHERE platform=? AND local_account_id=?",
                [.text(try encode(account)), .text(platformRaw), .text(localID)])
        }

        for row in try rowsLocked(
            """
            SELECT id, display_name, phone, stage, score, opted_out,
                   next_follow_up_at
            FROM customers WHERE payload IS NULL
            """, []) {
            guard row.count == 7, let idText = row[0],
                  let id = UUID(uuidString: idText) else { continue }
            let identityRows = try rowsLocked(
                """
                SELECT platform, remote_user_id, local_account_id
                FROM customer_identities WHERE customer_id=?
                """, [.text(idText)])
            let identities: [SGCustomerIdentity] = identityRows.compactMap { identity in
                guard identity.count == 3, let platformRaw = identity[0],
                      let platform = SGPlatform(rawValue: platformRaw),
                      let remote = identity[1], let localID = identity[2]
                else { return nil }
                return SGCustomerIdentity(
                    platform: platform, remoteUserID: remote,
                    account: SGAccountKey(platform: platform, localAccountID: localID))
            }
            let customer = SGCustomer(
                id: id,
                displayName: row[1] ?? "",
                phone: row[2],
                stage: SGCrmStage(rawValue: row[3] ?? "") ?? .new,
                score: int(row[4]),
                identities: identities,
                optedOut: int(row[5]) != 0,
                nextFollowUpAt: row[6].map { Date(timeIntervalSince1970: double($0)) })
            try runLocked(
                "UPDATE customers SET payload=? WHERE id=?",
                [.text(try encode(customer)), .text(idText)])
        }

        for row in try rowsLocked(
            """
            SELECT platform, local_account_id, remote_conversation_id, kind,
                   title, avatar_cache_key, last_preview, last_message_at,
                   unread_count, is_pinned, is_muted, customer_id, needs_reply
            FROM conversations WHERE payload IS NULL
            """, []) {
            guard row.count == 13, let platformRaw = row[0],
                  let platform = SGPlatform(rawValue: platformRaw),
                  let localID = row[1], let remoteID = row[2] else { continue }
            let summary = SGConversationSummary(
                key: SGConversationKey(
                    account: SGAccountKey(platform: platform, localAccountID: localID),
                    remoteConversationID: remoteID),
                kind: SGConversationKind(rawValue: row[3] ?? "") ?? .direct,
                title: row[4] ?? "",
                avatarCacheKey: row[5],
                lastMessagePreview: row[6] ?? "",
                lastMessageAt: Date(timeIntervalSince1970: double(row[7])),
                unreadCount: int(row[8]),
                isPinned: int(row[9]) != 0,
                isMuted: int(row[10]) != 0,
                customerID: row[11].flatMap(UUID.init(uuidString:)),
                needsReply: int(row[12]) != 0)
            try runLocked(
                """
                UPDATE conversations SET payload=?
                WHERE platform=? AND local_account_id=? AND remote_conversation_id=?
                """,
                [.text(try encode(summary)), .text(platformRaw),
                 .text(localID), .text(remoteID)])
        }

        for row in try rowsLocked(
            """
            SELECT id, idempotency_key, platform, local_account_id,
                   remote_conversation_id, priority, state, attempts,
                   created_at, not_before, last_error
            FROM jobs WHERE payload IS NULL
            """, []) {
            guard row.count == 11, let idText = row[0],
                  let id = UUID(uuidString: idText),
                  let idempotencyKey = row[1], let platformRaw = row[2],
                  let platform = SGPlatform(rawValue: platformRaw),
                  let localID = row[3] else { continue }
            let account = SGAccountKey(platform: platform, localAccountID: localID)
            // Job cũ không có payload nội dung: giữ nguyên state cột,
            // worker sẽ chuyển unknown vì thiếu payload thay vì đoán.
            let job = SGJob(
                id: id,
                idempotencyKey: idempotencyKey,
                account: account,
                conversation: row[4].map {
                    SGConversationKey(account: account, remoteConversationID: $0)
                },
                priority: SGJobPriority(rawValue: int(row[5])) ?? .automation,
                state: SGJobState(rawValue: row[6] ?? "") ?? .unknown,
                attempts: int(row[7]),
                createdAt: Date(timeIntervalSince1970: double(row[8])),
                notBefore: Date(timeIntervalSince1970: double(row[9])),
                lastError: row[10])
            try runLocked(
                "UPDATE jobs SET payload=? WHERE id=?",
                [.text(try encode(job)), .text(idText)])
        }

        // Lịch hẹn/đơn cũ chỉ có cột rời (schema v1): dựng payload để
        // màn hình CRM đọc được, giữ nguyên tổng tiền/trạng thái đã ghi.
        for row in try rowsLocked(
            """
            SELECT id, customer_id, title, due_at, done
            FROM appointments WHERE payload IS NULL
            """, []) {
            guard row.count == 5, let idText = row[0],
                  let id = UUID(uuidString: idText),
                  let customerText = row[1],
                  let customerID = UUID(uuidString: customerText) else { continue }
            let dueAt = Date(timeIntervalSince1970: double(row[3]))
            let appointment = SGAppointment(
                id: id, customerID: customerID, title: row[2] ?? "",
                dueAt: dueAt, isDone: int(row[4]) != 0,
                createdAt: dueAt, updatedAt: dueAt)
            try runLocked(
                "UPDATE appointments SET payload=? WHERE id=?",
                [.text(try encode(appointment)), .text(idText)])
        }

        for row in try rowsLocked(
            """
            SELECT id, customer_id, total_vnd, state, created_at
            FROM orders WHERE payload IS NULL
            """, []) {
            guard row.count == 5, let idText = row[0],
                  let id = UUID(uuidString: idText),
                  let customerText = row[1],
                  let customerID = UUID(uuidString: customerText) else { continue }
            let total = max(0, int(row[2]))
            let createdAt = Date(timeIntervalSince1970: double(row[4]))
            let order = SGOrder(
                id: id, customerID: customerID,
                items: total > 0
                    ? [SGOrderItem(productID: "", name: "Đơn hàng",
                                   unitPriceVND: total, quantity: 1)]
                    : [],
                state: SGOrderState(rawValue: row[3] ?? "") ?? .draft,
                createdAt: createdAt, updatedAt: createdAt)
            try runLocked(
                "UPDATE orders SET payload=? WHERE id=?",
                [.text(try encode(order)), .text(idText)])
        }
    }

    /// DB dev tạo trước khi safety_state có created_at/expires_at:
    /// thêm cột thiếu tại chỗ, không phá dữ liệu đã lưu.
    private func ensureSafetyStateColumnsLocked() throws {
        let statement = try prepareLocked("PRAGMA table_info(safety_state)", [])
        var columns: Set<String> = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let name = sqlite3_column_text(statement, 1) {
                columns.insert(String(cString: name))
            }
        }
        sqlite3_finalize(statement)
        if !columns.contains("created_at") {
            try executeLocked(
                "ALTER TABLE safety_state ADD COLUMN created_at REAL NOT NULL DEFAULT 0")
        }
        if !columns.contains("expires_at") {
            try executeLocked("ALTER TABLE safety_state ADD COLUMN expires_at REAL")
        }
        try executeLocked(
            "CREATE INDEX IF NOT EXISTS idx_safety_state_expires ON safety_state (expires_at)")
    }

    /// DB dev ghi user_version=3 nhưng thiếu bảng tiền/vận đơn (hoặc
    /// nâng cấp dở): tạo bổ sung tại chỗ, không phá dữ liệu đã lưu.
    /// Lệnh tạo lấy từ chính migration v3 để không lệch schema.
    private func ensurePaymentShipmentTablesLocked() throws {
        for statement in SGBusinessSchema.statements(fromVersion: 2) {
            try executeLocked(statement)
        }
    }

    private func integrityCheckLocked() throws {
        let rows = try payloadsLocked("PRAGMA integrity_check", [])
        guard rows.first == "ok" else {
            throw SGBusinessStorageError.integrityFailed(rows.compactMap { $0 }.joined(separator: "; "))
        }
    }
    #else
    private func runLocked(_ sql: String, _ binds: [Bind]) throws {
        throw SGBusinessStorageError.sqliteUnavailable
    }
    private func payloadsLocked(_ sql: String, _ binds: [Bind]) throws -> [String?] {
        throw SGBusinessStorageError.sqliteUnavailable
    }
    private func rowsLocked(_ sql: String, _ binds: [Bind]) throws -> [[String?]] {
        throw SGBusinessStorageError.sqliteUnavailable
    }
    private func transactionLocked(_ body: () throws -> Void) throws {
        throw SGBusinessStorageError.sqliteUnavailable
    }
    private func transactionLockedResult<T>(_ body: () throws -> T) throws -> T {
        throw SGBusinessStorageError.sqliteUnavailable
    }
    private func runLockedReturningChanges(_ sql: String, _ binds: [Bind]) throws -> Int {
        throw SGBusinessStorageError.sqliteUnavailable
    }
    #endif
}

/// Bí mật theo tài khoản/nhà cung cấp trong Keychain.
/// Không lưu cookie, token, mật khẩu proxy hay API key trong SQLite/UserDefaults/log.
public struct SGBusinessKeychain: Sendable {
    public var service: String

    public init(service: String = "app.swiftgram.mod.business") {
        self.service = service
    }

    public func set(_ value: Data, account: String) throws {
        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        // Cập nhật tại chỗ trước để không mất bí mật cũ nếu thêm mới lỗi.
        let updateStatus = SecItemUpdate(
            query as CFDictionary,
            [kSecValueData as String: value,
             kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as CFDictionary)
        if updateStatus == errSecSuccess { return }
        if updateStatus != errSecItemNotFound {
            throw SGBusinessStorageError.keychainFailed(updateStatus)
        }
        var attributes = query
        attributes[kSecValueData as String] = value
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status != errSecSuccess {
            throw SGBusinessStorageError.keychainFailed(status)
        }
        #else
        throw SGBusinessStorageError.sqliteUnavailable
        #endif
    }

    public func get(account: String) throws -> Data? {
        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        if status != errSecSuccess {
            throw SGBusinessStorageError.keychainFailed(status)
        }
        return item as? Data
        #else
        throw SGBusinessStorageError.sqliteUnavailable
        #endif
    }

    public func delete(account: String) {
        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        #endif
    }

    /// Xoá mọi bí mật Business trong Keychain (cookie/khoá phiên Zalo,
    /// token Fanpage, khoá relay, mật khẩu proxy, API key AI) theo đúng
    /// service của Business Suite — không chạm Keychain của Telegram.
    /// Dùng cho xoá toàn bộ dữ liệu Business; xoá theo từng ref dễ sót
    /// bí mật của nick đã xoá hồ sơ trước đó.
    public func deleteAll() {
        #if canImport(Security)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        SecItemDelete(query as CFDictionary)
        #endif
    }
}
