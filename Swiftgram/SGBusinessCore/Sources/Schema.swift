import Foundation

/// Schema SQLite cho Business Suite. Tách hoàn toàn khỏi Postbox của Telegram.
/// Migration chạy theo thứ tự, mỗi bước trong một giao dịch, có sao lưu trước khi nâng cấp.
public enum SGBusinessSchema {
    public static let currentVersion = 3

    public static let migrations: [(version: Int, statements: [String])] = [
        (1, [
            """
            CREATE TABLE IF NOT EXISTS accounts (
                platform TEXT NOT NULL,
                local_account_id TEXT NOT NULL,
                display_name TEXT NOT NULL,
                state TEXT NOT NULL,
                proxy_id TEXT,
                daily_send_limit INTEGER NOT NULL DEFAULT 100,
                PRIMARY KEY (platform, local_account_id)
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS proxies (
                id TEXT PRIMARY KEY,
                kind TEXT NOT NULL,
                host TEXT NOT NULL,
                port INTEGER NOT NULL,
                username TEXT,
                last_checked_at REAL,
                last_latency_ms INTEGER,
                last_exit_ip TEXT,
                is_healthy INTEGER NOT NULL DEFAULT 0
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS conversations (
                platform TEXT NOT NULL,
                local_account_id TEXT NOT NULL,
                remote_conversation_id TEXT NOT NULL,
                kind TEXT NOT NULL,
                title TEXT NOT NULL,
                avatar_cache_key TEXT,
                last_preview TEXT NOT NULL DEFAULT '',
                last_message_at REAL NOT NULL,
                unread_count INTEGER NOT NULL DEFAULT 0,
                is_pinned INTEGER NOT NULL DEFAULT 0,
                is_muted INTEGER NOT NULL DEFAULT 0,
                customer_id TEXT,
                needs_reply INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (platform, local_account_id, remote_conversation_id)
            )
            """,
            "CREATE INDEX IF NOT EXISTS idx_conversations_inbox ON conversations (is_pinned DESC, last_message_at DESC)",
            "CREATE INDEX IF NOT EXISTS idx_conversations_unread ON conversations (unread_count, needs_reply)",
            """
            CREATE TABLE IF NOT EXISTS customers (
                id TEXT PRIMARY KEY,
                display_name TEXT NOT NULL,
                phone TEXT,
                stage TEXT NOT NULL,
                score INTEGER NOT NULL DEFAULT 0,
                opted_out INTEGER NOT NULL DEFAULT 0,
                next_follow_up_at REAL
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS customer_identities (
                customer_id TEXT NOT NULL,
                platform TEXT NOT NULL,
                remote_user_id TEXT NOT NULL,
                local_account_id TEXT NOT NULL,
                PRIMARY KEY (platform, remote_user_id, local_account_id)
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS tags (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL UNIQUE,
                color TEXT
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS customer_tags (
                customer_id TEXT NOT NULL,
                tag_id TEXT NOT NULL,
                PRIMARY KEY (customer_id, tag_id)
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS notes (
                id TEXT PRIMARY KEY,
                customer_id TEXT NOT NULL,
                body TEXT NOT NULL,
                created_at REAL NOT NULL
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS appointments (
                id TEXT PRIMARY KEY,
                customer_id TEXT NOT NULL,
                title TEXT NOT NULL,
                due_at REAL NOT NULL,
                done INTEGER NOT NULL DEFAULT 0
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS products (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                price_vnd INTEGER NOT NULL,
                stock INTEGER,
                active INTEGER NOT NULL DEFAULT 1
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS orders (
                id TEXT PRIMARY KEY,
                customer_id TEXT NOT NULL,
                total_vnd INTEGER NOT NULL,
                state TEXT NOT NULL,
                created_at REAL NOT NULL
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS jobs (
                id TEXT PRIMARY KEY,
                idempotency_key TEXT NOT NULL UNIQUE,
                platform TEXT NOT NULL,
                local_account_id TEXT NOT NULL,
                remote_conversation_id TEXT,
                priority INTEGER NOT NULL,
                state TEXT NOT NULL,
                attempts INTEGER NOT NULL DEFAULT 0,
                created_at REAL NOT NULL,
                not_before REAL NOT NULL,
                last_error TEXT
            )
            """,
            "CREATE INDEX IF NOT EXISTS idx_jobs_ready ON jobs (platform, local_account_id, state, not_before)",
            """
            CREATE TABLE IF NOT EXISTS consent (
                customer_id TEXT NOT NULL,
                purpose TEXT NOT NULL,
                granted INTEGER NOT NULL,
                updated_at REAL NOT NULL,
                PRIMARY KEY (customer_id, purpose)
            )
            """,
            """
            CREATE TABLE IF NOT EXISTS audit_log (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                created_at REAL NOT NULL,
                category TEXT NOT NULL,
                account_key TEXT,
                detail TEXT NOT NULL
            )
            """,
            "CREATE INDEX IF NOT EXISTS idx_audit_created ON audit_log (created_at DESC)",
        ]),
        // v2: trạng thái an toàn bền vững (rate-limit/dedupe/takeover/cửa sổ
        // Facebook/private-replied/circuit). Key-value theo khoá có tiền tố
        // namespace theo module+nick; value là JSON mã hoá base64, không
        // chứa bí mật. created_at đếm cửa sổ rate-limit, expires_at là TTL
        // (dedupe/takeover/cửa sổ 24h/sự kiện gửi) để tự dọn, không phình DB.
        (2, [
            """
            CREATE TABLE IF NOT EXISTS safety_state (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL,
                created_at REAL NOT NULL DEFAULT 0,
                updated_at REAL NOT NULL,
                expires_at REAL
            )
            """,
            "CREATE INDEX IF NOT EXISTS idx_safety_state_expires ON safety_state (expires_at)",
        ]),
        // v3: đối soát thanh toán + vận chuyển/mã vận đơn. Mỗi bản ghi
        // có cột truy vấn riêng + payload JSON đầy đủ như orders.
        // payments.order_id NULL = tiền đã vào chưa gán đơn (chờ đối
        // soát). Không đặt UNIQUE lên reference_key/tracking_code:
        // trùng mã là việc báo cáo đối soát chỉ ra cho người dùng xử
        // lý, chặn cứng ở DB sẽ làm khôi phục sao lưu thất bại.
        (3, [
            """
            CREATE TABLE IF NOT EXISTS payments (
                id TEXT PRIMARY KEY,
                order_id TEXT,
                amount_vnd INTEGER NOT NULL,
                method TEXT NOT NULL,
                direction TEXT NOT NULL,
                reference_key TEXT NOT NULL DEFAULT '',
                received_at REAL NOT NULL,
                payload TEXT
            )
            """,
            "CREATE INDEX IF NOT EXISTS idx_payments_order ON payments (order_id, received_at)",
            "CREATE INDEX IF NOT EXISTS idx_payments_reference ON payments (reference_key)",
            """
            CREATE TABLE IF NOT EXISTS shipments (
                id TEXT PRIMARY KEY,
                order_id TEXT NOT NULL,
                carrier TEXT NOT NULL,
                tracking_code TEXT NOT NULL DEFAULT '',
                status TEXT NOT NULL,
                cod_amount_vnd INTEGER NOT NULL DEFAULT 0,
                created_at REAL NOT NULL,
                payload TEXT
            )
            """,
            "CREATE INDEX IF NOT EXISTS idx_shipments_order ON shipments (order_id, created_at)",
            "CREATE INDEX IF NOT EXISTS idx_shipments_tracking ON shipments (tracking_code)",
            "CREATE INDEX IF NOT EXISTS idx_shipments_status ON shipments (status)",
        ]),
    ]

    public static func statements(fromVersion: Int) -> [String] {
        migrations.filter { $0.version > fromVersion }.flatMap { $0.statements }
    }
}

/// Giao diện lưu trữ tối thiểu. Bản SQLite nằm ở SGBusinessStorage,
/// bản bộ nhớ dùng cho test và xem trước giao diện.
public protocol SGBusinessStore: AnyObject, Sendable {
    func upsertAccount(_ account: SGBusinessAccount)
    func account(for key: SGAccountKey) -> SGBusinessAccount?
    func allAccounts() -> [SGBusinessAccount]
    func upsertConversation(_ summary: SGConversationSummary)
    func conversations(platform: SGPlatform?) -> [SGConversationSummary]
    func upsertCustomer(_ customer: SGCustomer)
    func customer(id: UUID) -> SGCustomer?
    func allCustomers() -> [SGCustomer]
    /// Xoá nick kèm jobs/hội thoại/identities/trạng thái an toàn liên quan
    /// trong một giao dịch; không để job queued của nick đã xoá gửi tiếp.
    func deleteAccount(_ key: SGAccountKey)
    func deleteConversation(_ key: SGConversationKey)
    /// Xoá khách kèm identities/hội thoại/job/consent/ghi chú liên quan.
    func deleteCustomer(id: UUID)
}

public final class SGInMemoryBusinessStore: SGBusinessStore, @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var accounts: [SGAccountKey: SGBusinessAccount] = [:]
    private var conversationMap: [SGConversationKey: SGConversationSummary] = [:]
    private var customers: [UUID: SGCustomer] = [:]

    public init() {}

    public func upsertAccount(_ account: SGBusinessAccount) { lock.lock(); defer { lock.unlock() }; accounts[account.key] = account }
    public func account(for key: SGAccountKey) -> SGBusinessAccount? { lock.lock(); defer { lock.unlock() }; return accounts[key] }
    public func allAccounts() -> [SGBusinessAccount] {
        lock.lock(); defer { lock.unlock() }
        return accounts.values.sorted { $0.displayName < $1.displayName }
    }
    public func deleteAccount(_ key: SGAccountKey) {
        lock.lock(); defer { lock.unlock() }
        accounts.removeValue(forKey: key)
        conversationMap = conversationMap.filter { $0.key.account != key }
        for id in Array(customers.keys) {
            customers[id]?.identities.removeAll { $0.account == key }
        }
    }
    public func deleteConversation(_ key: SGConversationKey) {
        lock.lock(); defer { lock.unlock() }
        conversationMap.removeValue(forKey: key)
    }
    public func deleteCustomer(id: UUID) {
        lock.lock(); defer { lock.unlock() }
        customers.removeValue(forKey: id)
        conversationMap = conversationMap.filter { $0.value.customerID != id }
    }

    public func upsertConversation(_ summary: SGConversationSummary) { lock.lock(); defer { lock.unlock() }; conversationMap[summary.key] = summary }
    public func conversations(platform: SGPlatform?) -> [SGConversationSummary] {
        lock.lock(); defer { lock.unlock() }
        return conversationMap.values
            .filter { platform == nil || $0.key.account.platform == platform }
            .sorted {
                if $0.isPinned != $1.isPinned { return $0.isPinned }
                return $0.lastMessageAt > $1.lastMessageAt
            }
    }

    public func upsertCustomer(_ customer: SGCustomer) {
        lock.lock(); defer { lock.unlock() }
        // Một identity chỉ thuộc một khách: gán sang khách mới thì gỡ khỏi
        // hồ sơ cũ, tránh hai hồ sơ cùng nhận campaign/consent của nhau.
        let claimed = Set(customer.identities)
        if !claimed.isEmpty {
            for id in Array(customers.keys) where id != customer.id {
                customers[id]?.identities.removeAll { claimed.contains($0) }
            }
        }
        customers[customer.id] = customer
    }
    public func customer(id: UUID) -> SGCustomer? { lock.lock(); defer { lock.unlock() }; return customers[id] }
    public func allCustomers() -> [SGCustomer] {
        lock.lock(); defer { lock.unlock() }
        return customers.values.sorted { $0.score > $1.score }
    }

    public var totalUnread: Int {
        lock.lock(); defer { lock.unlock() }
        return conversationMap.values.reduce(0) { $0 + ($1.isMuted ? 0 : $1.unreadCount) }
    }
}
