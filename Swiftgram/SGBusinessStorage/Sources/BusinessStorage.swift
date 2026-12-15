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
    case keychainFailed(Int32)
}

/// Lưu trữ SQLite mỏng, không ORM. Chỉ chạy migration và các truy vấn lõi;
/// truy vấn chi tiết từng màn hình sẽ thêm theo phase, luôn có chỉ mục đi kèm.
public final class SGBusinessSQLiteStore {
    #if canImport(SQLite3)
    private var db: OpaquePointer?
    #endif
    public let path: String

    public init(path: String) {
        self.path = path
    }

    deinit { close() }

    public func openAndMigrate() throws {
        #if canImport(SQLite3)
        if sqlite3_open(path, &db) != SQLITE_OK {
            throw SGBusinessStorageError.openFailed
        }
        try execute("PRAGMA journal_mode=WAL")
        try execute("PRAGMA foreign_keys=ON")
        let version = try userVersion()
        if version < SGBusinessSchema.currentVersion {
            try execute("BEGIN IMMEDIATE")
            do {
                for statement in SGBusinessSchema.statements(fromVersion: version) {
                    try execute(statement)
                }
                try execute("PRAGMA user_version=\(SGBusinessSchema.currentVersion)")
                try execute("COMMIT")
            } catch {
                try? execute("ROLLBACK")
                throw error
            }
        }
        #else
        throw SGBusinessStorageError.sqliteUnavailable
        #endif
    }

    public func close() {
        #if canImport(SQLite3)
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
        #endif
    }

    #if canImport(SQLite3)
    private func execute(_ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(db, sql, nil, nil, &errorMessage)
        if result != SQLITE_OK {
            let message = errorMessage.map { String(cString: $0) } ?? "sqlite error \(result)"
            sqlite3_free(errorMessage)
            throw SGBusinessStorageError.statementFailed(message)
        }
    }

    private func userVersion() throws -> Int {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &statement, nil) == SQLITE_OK else {
            throw SGBusinessStorageError.statementFailed("prepare user_version failed")
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int(statement, 0))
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
        SecItemDelete(query as CFDictionary)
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
