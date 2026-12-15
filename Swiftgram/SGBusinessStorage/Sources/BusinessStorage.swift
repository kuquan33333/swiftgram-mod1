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
public final class SGBusinessSQLiteStore: SGBusinessStore, SGSafetyStateStore {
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
            let version = try userVersionLocked()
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
            // DB tạo bởi bản dev đã ghi user_version=2 nhưng thiếu bảng,
            // hoặc DB v1 nâng cấp dở: đảm bảo bảng an toàn luôn tồn tại.
            try executeLocked("""
                CREATE TABLE IF NOT EXISTS safety_state (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL,
                    updated_at REAL NOT NULL
                )
                """)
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

    private func applyFileProtection() {
        #if canImport(Darwin)
        // completeUntilFirstUserAuthentication: đọc được sau lần mở khoá đầu
        // tiên (automation nền), vẫn mã hoá khi máy chưa mở khoá sau khởi động.
        for suffix in ["", "-wal", "-shm"] {
            let file = path + suffix
            if FileManager.default.fileExists(atPath: file) {
                try? FileManager.default.setAttributes(
                    [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                    ofItemAtPath: file)
            }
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

    public func deleteAccount(_ key: SGAccountKey) {
        perform(()) {
            try runLocked(
                "DELETE FROM accounts WHERE platform=? AND local_account_id=?",
                [.text(key.platform.rawValue), .text(key.localAccountID)])
        }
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

    public func deleteCustomer(id: UUID) {
        perform(()) {
            try transactionLocked {
                try runLocked("DELETE FROM customer_identities WHERE customer_id=?",
                              [.text(id.uuidString)])
                try runLocked("DELETE FROM customers WHERE id=?", [.text(id.uuidString)])
            }
        }
    }

    // MARK: - Jobs bền vững (hàng đợi gửi)

    /// Lưu/cập nhật job. Trùng `id` hoặc `idempotency_key` thì bản mới thắng
    /// (INSERT OR REPLACE), nên xếp hàng lại cùng khoá không tạo job trùng.
    public func upsertJob(_ job: SGJob) {
        perform(()) {
            try runLocked(
                """
                INSERT OR REPLACE INTO jobs (id, idempotency_key, platform, local_account_id,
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

    public func deleteJob(id: UUID) {
        perform(()) {
            try runLocked("DELETE FROM jobs WHERE id=?", [.text(id.uuidString)])
        }
    }

    // MARK: - Trạng thái an toàn bền vững (SGSafetyStateStore, bảng v2)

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
            try payloadsLocked("SELECT value FROM safety_state WHERE key=?", [.text(key)])
                .first.flatMap { $0 }
                .flatMap { Data(base64Encoded: $0) }
        }
    }

    public func setSafetyData(_ data: Data?, forKey key: String) {
        perform(()) {
            if let data {
                try runLocked(
                    """
                    INSERT INTO safety_state (key, value, updated_at) VALUES (?, ?, ?)
                    ON CONFLICT(key) DO UPDATE SET
                        value=excluded.value, updated_at=excluded.updated_at
                    """,
                    [.text(key), .text(data.base64EncodedString()),
                     .double(Date().timeIntervalSince1970)])
            } else {
                try runLocked("DELETE FROM safety_state WHERE key=?", [.text(key)])
            }
        }
    }

    /// Xoá mọi trạng thái an toàn theo tiền tố (vd khi xoá một nick/Page:
    /// `zalo.<nick>.`, `facebookPage.<page>.`).
    public func removeSafetyValues(withPrefix prefix: String) {
        perform(()) {
            // Escape ký tự đặc biệt của LIKE để tiền tố chứa %/_ không xoá lan.
            let escaped = prefix
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            try runLocked(
                "DELETE FROM safety_state WHERE key LIKE ? ESCAPE '\\'",
                [.text(escaped + "%")])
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

    private func userVersionLocked() throws -> Int {
        let statement = try prepareLocked("PRAGMA user_version", [])
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int(statement, 0))
    }

    /// Schema v1 chưa có cột payload; thêm cột nếu thiếu, không phá dữ liệu cũ.
    private func ensurePayloadColumnsLocked() throws {
        for table in ["accounts", "conversations", "customers", "jobs"] {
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
    private func transactionLocked(_ body: () throws -> Void) throws {
        throw SGBusinessStorageError.sqliteUnavailable
    }
    #endif
}

/// Bí mật theo tài khoản/nhà cung cấp trong Keychain.
/// Không lưu cookie, token, mật khẩu proxy hay API key trong SQLite/UserDefaults/log.
public struct SGBusinessKeychain {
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
}
