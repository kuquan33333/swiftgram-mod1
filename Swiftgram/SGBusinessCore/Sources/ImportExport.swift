import Foundation

/// Nhập/xuất khách hàng CSV và vCard, sao lưu JSON.
/// Xử lý theo dòng, giới hạn kích thước, chống formula injection khi xuất CSV.
public enum SGImportExport {
    public static let maxImportBytes = 10 * 1024 * 1024

    public struct ImportResult: Equatable, Sendable {
        public var customers: [SGCustomer]
        public var errors: [String]
    }

    public static func parseCSV(_ text: String) -> ImportResult {
        var result = ImportResult(customers: [], errors: [])
        guard text.utf8.count <= maxImportBytes else {
            result.errors.append("File vượt quá 10 MB")
            return result
        }
        // Bỏ BOM (Excel xuất CSV thường có) để nhận diện cột đầu tiên.
        let cleaned = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        // Excel bản Việt Nam hay xuất CSV phân cách bằng dấu chấm phẩy.
        let firstLine = cleaned.components(separatedBy: .newlines).first ?? ""
        let delimiter: Character = (!firstLine.contains(",") && firstLine.contains(";")) ? ";" : ","
        let records = splitCSVRecords(cleaned, delimiter: delimiter)
            .filter { !$0.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }
        return parseRows(records)
    }

    /// Nhập khách từ bảng dòng/cột (CSV đã tách, XLSX). Dòng đầu là
    /// tiêu đề khi có ô khớp tên cột quen thuộc; không có tiêu đề thì
    /// hiểu cột 1 = tên, cột 2 = số điện thoại, cột 3 = nhãn.
    static func parseRows(
        _ records: [[String]],
        phoneFixup: (String) -> String = { $0 }
    ) -> ImportResult {
        var result = ImportResult(customers: [], errors: [])
        guard let first = records.first else { return result }
        let nameHeaders = ["name", "ten", "tên", "họ tên", "ho ten", "khách hàng",
                           "khach hang", "displayname", "display_name"]
        let phoneHeaders = ["phone", "sdt", "sđt", "số điện thoại", "so dien thoai",
                            "điện thoại", "dien thoai", "phone_number", "mobile", "di động"]
        let tagHeaders = ["tag", "tags", "nhãn", "nhan"]
        let columns = first.map { $0.lowercased().trimmingCharacters(in: .whitespaces) }
        let hasHeader = columns.contains {
            nameHeaders.contains($0) || phoneHeaders.contains($0) || tagHeaders.contains($0)
        }
        let nameIndex = hasHeader
            ? (columns.firstIndex(where: { nameHeaders.contains($0) }) ?? 0) : 0
        let phoneIndex = hasHeader
            ? columns.firstIndex(where: { phoneHeaders.contains($0) }) : 1
        let tagIndex = hasHeader
            ? columns.firstIndex(where: { tagHeaders.contains($0) }) : 2
        let dataRows = hasHeader ? Array(records.dropFirst()) : records
        let firstDataLine = hasHeader ? 2 : 1
        var seenPhones = Set<String>()
        for (offset, fields) in dataRows.enumerated() {
            let line = offset + firstDataLine
            guard fields.indices.contains(nameIndex) else {
                result.errors.append("Dòng \(line): thiếu cột tên")
                continue
            }
            let name = unescapeFormula(fields[nameIndex].trimmingCharacters(in: .whitespaces))
            if name.isEmpty {
                result.errors.append("Dòng \(line): tên trống")
                continue
            }
            var phone: String?
            if let phoneIndex, fields.indices.contains(phoneIndex) {
                let raw = phoneFixup(fields[phoneIndex].trimmingCharacters(in: .whitespaces))
                if !raw.isEmpty {
                    let normalized = normalizePhone(raw)
                    if seenPhones.contains(normalized) {
                        result.errors.append("Dòng \(line): trùng số điện thoại")
                        continue
                    }
                    seenPhones.insert(normalized)
                    phone = normalized
                }
            }
            var tags: [String] = []
            if let tagIndex, fields.indices.contains(tagIndex) {
                tags = fields[tagIndex].split(separator: ";")
                    .map { unescapeFormula($0.trimmingCharacters(in: .whitespaces)) }
                    .filter { !$0.isEmpty }
            }
            result.customers.append(SGCustomer(displayName: name, phone: phone, tags: tags))
        }
        return result
    }

    public static func exportCSV(customers: [SGCustomer]) -> String {
        var lines = ["name,phone,stage,score,tags,opted_out"]
        for customer in customers {
            let row = [
                escapeCSV(customer.displayName),
                escapeCSV(customer.phone ?? ""),
                customer.stage.rawValue,
                String(customer.score),
                escapeCSV(customer.tags.joined(separator: ";")),
                customer.optedOut ? "1" : "0",
            ]
            lines.append(row.joined(separator: ","))
        }
        return lines.joined(separator: "\n")
    }

    public static func parseVCard(_ text: String) -> ImportResult {
        var result = ImportResult(customers: [], errors: [])
        guard text.utf8.count <= maxImportBytes else {
            result.errors.append("File vượt quá 10 MB")
            return result
        }
        var name: String?
        var phone: String?
        var seenPhones = Set<String>()
        func flush() {
            let pendingName = name
            let pendingPhone = phone
            name = nil
            phone = nil
            guard let pendingName, !pendingName.isEmpty else { return }
            let normalized = pendingPhone.map(normalizePhone)
            if let normalized, !normalized.isEmpty {
                if seenPhones.contains(normalized) {
                    result.errors.append("Trùng số điện thoại: \(pendingName)")
                    return
                }
                seenPhones.insert(normalized)
            }
            result.customers.append(SGCustomer(displayName: pendingName, phone: normalized))
        }
        // Nối dòng gập (folding): dòng bắt đầu bằng khoảng trắng là phần
        // tiếp theo của dòng trước theo chuẩn vCard.
        var lines: [String] = []
        for rawLine in text.components(separatedBy: .newlines) {
            if (rawLine.hasPrefix(" ") || rawLine.hasPrefix("\t")), !lines.isEmpty {
                lines[lines.count - 1] += String(rawLine.dropFirst())
            } else {
                lines.append(rawLine)
            }
        }
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            let upper = line.uppercased()
            if upper.hasPrefix("FN:") || upper.hasPrefix("FN;") {
                if let colon = line.firstIndex(of: ":") {
                    name = unescapeVCard(String(line[line.index(after: colon)...]))
                        .trimmingCharacters(in: .whitespaces)
                }
            } else if upper.hasPrefix("TEL:") || upper.hasPrefix("TEL;") {
                if let colon = line.firstIndex(of: ":") {
                    var value = String(line[line.index(after: colon)...])
                    if value.lowercased().hasPrefix("tel:") {
                        value = String(value.dropFirst(4))
                    }
                    phone = value.trimmingCharacters(in: .whitespaces)
                }
            } else if upper == "END:VCARD" {
                flush()
            }
        }
        flush()
        return result
    }

    static func unescapeVCard(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\,", with: ",")
            .replacingOccurrences(of: "\\;", with: ";")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }

    /// Gỡ dấu nháy chống formula injection khi xuất CSV để nhập lại
    /// đúng tên gốc ("'=Lan" -> "=Lan").
    static func unescapeFormula(_ value: String) -> String {
        guard value.count >= 2, value.hasPrefix("'"),
              let second = value.dropFirst().first, "=+-@".contains(second)
        else { return value }
        return String(value.dropFirst())
    }

    public static func normalizePhone(_ raw: String) -> String {
        var digits = raw.filter { $0.isNumber || $0 == "+" }
        if digits.hasPrefix("0084") {
            digits = "0" + digits.dropFirst(4)
        } else if digits.hasPrefix("+84") {
            digits = "0" + digits.dropFirst(3)
        } else if digits.hasPrefix("84"), digits.count >= 11 {
            digits = "0" + digits.dropFirst(2)
        }
        return digits
    }

    static func splitCSVLine(_ line: String) -> [String] {
        splitCSVRecords(line, delimiter: ",").first ?? [""]
    }

    /// Tách bản ghi CSV đúng chuẩn: trường trong ngoặc kép chứa được dấu
    /// phân cách, xuống dòng và ngoặc kép thoát bằng cách nhân đôi ("").
    /// Bản cũ tách theo dòng trước nên tên/nhãn có ngoặc kép hoặc xuống
    /// dòng (chính exportCSV tạo ra) nhập lại bị hỏng.
    static func splitCSVRecords(_ text: String, delimiter: Character) -> [[String]] {
        var records: [[String]] = []
        var record: [String] = []
        var field = ""
        var inQuotes = false
        var fieldStarted = false
        let chars = Array(text)
        var index = 0
        while index < chars.count {
            let char = chars[index]
            if inQuotes {
                if char == "\"" {
                    if index + 1 < chars.count, chars[index + 1] == "\"" {
                        field.append("\"")
                        index += 2
                        continue
                    }
                    inQuotes = false
                    index += 1
                    continue
                }
                field.append(char)
                index += 1
                continue
            }
            if char == "\"", !fieldStarted {
                inQuotes = true
                fieldStarted = true
                index += 1
                continue
            }
            if char == delimiter {
                record.append(field)
                field = ""
                fieldStarted = false
                index += 1
                continue
            }
            // Swift gộp CRLF thành một Character "\r\n" duy nhất nên
            // phải xét cả dạng đó, nếu không CSV Excel Windows (CRLF)
            // bị hiểu là một dòng duy nhất.
            if char == "\r" || char == "\n" || char == "\r\n" {
                record.append(field)
                records.append(record)
                record = []
                field = ""
                fieldStarted = false
                // CRLF tính là một lần xuống dòng.
                if char == "\r", index + 1 < chars.count, chars[index + 1] == "\n" {
                    index += 1
                }
                index += 1
                continue
            }
            field.append(char)
            fieldStarted = true
            index += 1
        }
        if fieldStarted || !field.isEmpty || !record.isEmpty {
            record.append(field)
            records.append(record)
        }
        return records
    }

    static func escapeCSV(_ value: String) -> String {
        var safe = value
        let trimmed = safe.trimmingCharacters(in: .whitespaces)
        if let first = trimmed.first, "=+-@".contains(first) {
            safe = "'" + safe
        }
        if safe.contains(",") || safe.contains("\"") || safe.contains("\n") || safe.contains("\r") {
            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return safe
    }
}

/// Catalog trong sao lưu. Định nghĩa ở Core (không phụ thuộc module AI)
/// với đúng các trường của SGShopCatalog; tầng app chuyển đổi hai chiều.
public struct SGBackupProduct: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var priceVND: Int
    public var stock: Int?
    public var variants: [String]
    public var keywords: [String]

    public init(id: String, name: String, priceVND: Int, stock: Int? = nil,
                variants: [String] = [], keywords: [String] = []) {
        self.id = id
        self.name = name
        self.priceVND = max(0, priceVND)
        self.stock = stock.map { max(0, $0) }
        self.variants = variants
        self.keywords = keywords
    }
}

public struct SGBackupKnowledgeItem: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var content: String
    public var keywords: [String]

    public init(id: String, title: String, content: String, keywords: [String] = []) {
        self.id = id
        self.title = title
        self.content = content
        self.keywords = keywords
    }
}

public struct SGBackupCatalog: Codable, Sendable, Equatable {
    public var products: [SGBackupProduct]
    public var knowledge: [SGBackupKnowledgeItem]
    public var knownFeesVND: [Int]
    public var knownDiscountPercents: [Double]

    public init(products: [SGBackupProduct] = [],
                knowledge: [SGBackupKnowledgeItem] = [],
                knownFeesVND: [Int] = [],
                knownDiscountPercents: [Double] = []) {
        self.products = products
        self.knowledge = knowledge
        self.knownFeesVND = knownFeesVND
        self.knownDiscountPercents = knownDiscountPercents
    }

    public var isEmpty: Bool {
        products.isEmpty && knowledge.isEmpty
            && knownFeesVND.isEmpty && knownDiscountPercents.isEmpty
    }
}

/// Sao lưu Business Suite dạng JSON có phiên bản. Không chứa bí mật
/// (token/cookie/API key/mật khẩu proxy không bao giờ vào đây).
/// v1: tài khoản/khách/cờ. v2 thêm đơn hàng, lịch hẹn, catalog AI và
/// tài khoản nhận VietQR; file v1 cũ vẫn khôi phục được. Bản ghi đối
/// soát thanh toán + vận đơn là trường tuỳ chọn trong v2: file cũ
/// không có hai trường này vẫn đọc được (mặc định rỗng), bản cũ đọc
/// file mới bỏ qua trường lạ.
public struct SGBusinessBackup: Codable, Sendable {
    public var version: Int
    public var exportedAt: Date
    public var accounts: [SGBusinessAccount]
    public var customers: [SGCustomer]
    public var flags: SGFeatureFlags
    public var orders: [SGOrder]
    public var appointments: [SGAppointment]
    public var catalog: SGBackupCatalog
    /// Chỉ thông tin in trên mã QR (BIN/số TK/tên), không phải bí mật.
    public var bankAccount: SGBankAccountConfig?
    /// Bản ghi tiền đối soát (kể cả khoản chưa gán đơn).
    public var payments: [SGPaymentRecord]
    /// Vận đơn/mã vận đơn/COD theo đơn.
    public var shipments: [SGShipment]

    public init(version: Int = 2, exportedAt: Date, accounts: [SGBusinessAccount],
                customers: [SGCustomer], flags: SGFeatureFlags,
                orders: [SGOrder] = [], appointments: [SGAppointment] = [],
                catalog: SGBackupCatalog = SGBackupCatalog(),
                bankAccount: SGBankAccountConfig? = nil,
                payments: [SGPaymentRecord] = [],
                shipments: [SGShipment] = []) {
        self.version = version
        self.exportedAt = exportedAt
        self.accounts = accounts
        self.customers = customers
        self.flags = flags
        self.orders = orders
        self.appointments = appointments
        self.catalog = catalog
        self.bankAccount = bankAccount
        self.payments = payments
        self.shipments = shipments
    }

    private enum CodingKeys: String, CodingKey {
        case version, exportedAt, accounts, customers, flags
        case orders, appointments, catalog, bankAccount, payments, shipments
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        exportedAt = try container.decode(Date.self, forKey: .exportedAt)
        accounts = try container.decode([SGBusinessAccount].self, forKey: .accounts)
        customers = try container.decode([SGCustomer].self, forKey: .customers)
        flags = try container.decode(SGFeatureFlags.self, forKey: .flags)
        orders = try container.decodeIfPresent([SGOrder].self, forKey: .orders) ?? []
        appointments = try container.decodeIfPresent(
            [SGAppointment].self, forKey: .appointments) ?? []
        catalog = try container.decodeIfPresent(
            SGBackupCatalog.self, forKey: .catalog) ?? SGBackupCatalog()
        bankAccount = try container.decodeIfPresent(
            SGBankAccountConfig.self, forKey: .bankAccount)
        payments = try container.decodeIfPresent(
            [SGPaymentRecord].self, forKey: .payments) ?? []
        shipments = try container.decodeIfPresent(
            [SGShipment].self, forKey: .shipments) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(exportedAt, forKey: .exportedAt)
        try container.encode(accounts, forKey: .accounts)
        try container.encode(customers, forKey: .customers)
        try container.encode(flags, forKey: .flags)
        try container.encode(orders, forKey: .orders)
        try container.encode(appointments, forKey: .appointments)
        try container.encode(catalog, forKey: .catalog)
        try container.encodeIfPresent(bankAccount, forKey: .bankAccount)
        try container.encode(payments, forKey: .payments)
        try container.encode(shipments, forKey: .shipments)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func decoded(_ data: Data) throws -> SGBusinessBackup {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(SGBusinessBackup.self, from: data)
        guard (1...2).contains(backup.version) else {
            throw NSError(domain: "SGBusinessBackup", code: 1, userInfo: [NSLocalizedDescriptionKey: "Phiên bản sao lưu không hỗ trợ"])
        }
        return backup
    }
}

extension SGBusinessBackup {
    /// Gộp bản khôi phục vào dữ liệu hiện tại theo hướng an toàn:
    /// opt-out hiện tại không bao giờ bị bản cũ làm sống lại, kill switch
    /// đang bật không bị tắt bởi backup, automation/AI/campaign chỉ giữ
    /// khi cả hai phía đều bật. Tài khoản đang bị hạn chế/proxy lỗi/
    /// cần đăng nhập không bị backup nâng lại thành active.
    /// Đơn/lịch/catalog/VietQR gộp theo hướng dữ liệu hiện tại thắng
    /// khi trùng mã: backup chỉ bổ sung phần máy này chưa có, không
    /// hạ trạng thái đơn đã thu tiền, không đổi tài khoản nhận tiền
    /// đang dùng, không trừ tồn kho lại. Đơn/lịch của khách không có
    /// trong backup lẫn dữ liệu hiện tại bị bỏ (không tạo mồ côi).
    public func mergedSafely(
        currentAccounts: [SGBusinessAccount],
        currentCustomers: [SGCustomer],
        currentFlags: SGFeatureFlags,
        currentOrders: [SGOrder] = [],
        currentAppointments: [SGAppointment] = [],
        currentCatalog: SGBackupCatalog = SGBackupCatalog(),
        currentBankAccount: SGBankAccountConfig? = nil,
        currentPayments: [SGPaymentRecord] = [],
        currentShipments: [SGShipment] = []
    ) -> SGBusinessBackup {
        // Khách trùng ID trong backup: gộp theo hướng an toàn nhất
        // (opt-out thắng), nếu không bản ghi sau ghi đè làm sống lại
        // opt-out của bản ghi trước khi khôi phục upsert tuần tự.
        var mergedCustomers: [SGCustomer] = []
        var customerIndexByID: [UUID: Int] = [:]
        for customer in customers {
            if let index = customerIndexByID[customer.id] {
                mergedCustomers[index].optedOut =
                    mergedCustomers[index].optedOut || customer.optedOut
            } else {
                customerIndexByID[customer.id] = mergedCustomers.count
                mergedCustomers.append(customer)
            }
        }
        let currentByID = Dictionary(currentCustomers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in mergedCustomers.indices {
            if let current = currentByID[mergedCustomers[index].id], current.optedOut {
                mergedCustomers[index].optedOut = true
            }
        }
        // Tài khoản trùng khoá trong backup: trạng thái không-active thắng.
        var mergedAccounts: [SGBusinessAccount] = []
        var accountIndexByKey: [SGAccountKey: Int] = [:]
        for account in accounts {
            if let index = accountIndexByKey[account.key] {
                if mergedAccounts[index].state == .active, account.state != .active {
                    mergedAccounts[index].state = account.state
                }
                mergedAccounts[index].dailySendLimit =
                    min(mergedAccounts[index].dailySendLimit, account.dailySendLimit)
            } else {
                accountIndexByKey[account.key] = mergedAccounts.count
                mergedAccounts.append(account)
            }
        }
        let currentAccountByKey = Dictionary(currentAccounts.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        for index in mergedAccounts.indices {
            guard let current = currentAccountByKey[mergedAccounts[index].key] else { continue }
            if current.state != .active, mergedAccounts[index].state == .active {
                mergedAccounts[index].state = current.state
            }
            // Backup cũ không được gỡ proxy/bật chạy IP thật hay nâng trần
            // gửi của nick đang có: giữ cấu hình proxy hiện tại.
            mergedAccounts[index].proxyID = current.proxyID
            mergedAccounts[index].allowsNoProxy = current.allowsNoProxy
            mergedAccounts[index].dailySendLimit =
                min(current.dailySendLimit, mergedAccounts[index].dailySendLimit)
        }
        var mergedFlags = flags
        mergedFlags.killSwitch = currentFlags.killSwitch || flags.killSwitch
        // Mọi cờ bật tính năng/nền tảng chỉ giữ khi cả hai phía đều bật:
        // backup không tự bật lại Zalo/Facebook cá nhân/automation mà
        // người dùng đang tắt.
        mergedFlags.unifiedInbox = currentFlags.unifiedInbox && flags.unifiedInbox
        mergedFlags.crm = currentFlags.crm && flags.crm
        mergedFlags.automation = currentFlags.automation && flags.automation
        mergedFlags.aiAutoReply = currentFlags.aiAutoReply && flags.aiAutoReply
        mergedFlags.campaigns = currentFlags.campaigns && flags.campaigns
        mergedFlags.zalo = currentFlags.zalo && flags.zalo
        mergedFlags.facebookPage = currentFlags.facebookPage && flags.facebookPage
        mergedFlags.facebookPersonalExperiment =
            currentFlags.facebookPersonalExperiment && flags.facebookPersonalExperiment
        mergedFlags.crmBottomTab = currentFlags.crmBottomTab && flags.crmBottomTab

        let knownCustomerIDs = Set(mergedCustomers.map(\.id))
            .union(currentCustomers.map(\.id))
        // Đơn trùng mã trong backup: bản đã thu tiền/mới hơn thắng để
        // không mất doanh thu; trùng với máy này thì bản hiện tại thắng.
        var backupOrdersByID: [UUID: SGOrder] = [:]
        for order in orders where knownCustomerIDs.contains(order.customerID) {
            if let existing = backupOrdersByID[order.id] {
                let existingRank = (existing.state.countsAsRevenue ? 1 : 0)
                let orderRank = (order.state.countsAsRevenue ? 1 : 0)
                if orderRank > existingRank
                    || (orderRank == existingRank && order.updatedAt > existing.updatedAt) {
                    backupOrdersByID[order.id] = order
                }
            } else {
                backupOrdersByID[order.id] = order
            }
        }
        let currentOrderIDs = Set(currentOrders.map(\.id))
        let mergedOrders = currentOrders + backupOrdersByID.values
            .filter { !currentOrderIDs.contains($0.id) }
            .sorted { $0.createdAt < $1.createdAt }

        var backupAppointmentsByID: [UUID: SGAppointment] = [:]
        for appointment in appointments
        where knownCustomerIDs.contains(appointment.customerID) {
            if let existing = backupAppointmentsByID[appointment.id] {
                // Đã xong thắng chưa xong; còn lại bản mới hơn thắng.
                if (appointment.isDone && !existing.isDone)
                    || (appointment.isDone == existing.isDone
                        && appointment.updatedAt > existing.updatedAt) {
                    backupAppointmentsByID[appointment.id] = appointment
                }
            } else {
                backupAppointmentsByID[appointment.id] = appointment
            }
        }
        let currentAppointmentIDs = Set(currentAppointments.map(\.id))
        let mergedAppointments = currentAppointments + backupAppointmentsByID.values
            .filter { !currentAppointmentIDs.contains($0.id) }
            .sorted { $0.dueAt < $1.dueAt }

        var mergedCatalog = currentCatalog
        let currentProductIDs = Set(currentCatalog.products.map(\.id))
        var seenProductIDs = currentProductIDs
        for product in catalog.products
        where !product.id.isEmpty && seenProductIDs.insert(product.id).inserted {
            mergedCatalog.products.append(product)
        }
        var seenKnowledgeIDs = Set(currentCatalog.knowledge.map(\.id))
        for item in catalog.knowledge
        where !item.id.isEmpty && seenKnowledgeIDs.insert(item.id).inserted {
            mergedCatalog.knowledge.append(item)
        }
        mergedCatalog.knownFeesVND = Array(Set(
            currentCatalog.knownFeesVND + catalog.knownFeesVND)).sorted()
        mergedCatalog.knownDiscountPercents = Array(Set(
            (currentCatalog.knownDiscountPercents + catalog.knownDiscountPercents)
                .filter { $0.isFinite && (0...100).contains($0) })).sorted()

        // Tài khoản nhận tiền đang dùng không bị backup đổi lặng lẽ
        // (tiền khách chuyển nhầm tài khoản); máy chưa cấu hình mới lấy
        // từ backup và chỉ khi cấu hình đó hợp lệ.
        let mergedBankAccount: SGBankAccountConfig?
        if let currentBankAccount, currentBankAccount.isConfigured {
            mergedBankAccount = currentBankAccount
        } else if let bankAccount, bankAccount.isConfigured {
            mergedBankAccount = bankAccount
        } else {
            mergedBankAccount = currentBankAccount
        }

        // Tiền/vận đơn: bản hiện tại thắng khi trùng mã; backup chỉ
        // bổ sung phần máy chưa có. Khoản tiền trong backup trùng mã
        // giao dịch + số tiền với khoản đang có (ghi ở hai máy) bị bỏ
        // để khôi phục không nhân đôi tiền đã thu. Tiền chưa gán đơn
        // vẫn giữ (hộp chờ đối soát); tiền trỏ đơn không còn tồn tại
        // ở cả hai phía bị bỏ, không tạo mồ côi. Vận đơn chỉ giữ khi
        // đơn của nó còn tồn tại; trùng mã vận đơn cùng đơn bị bỏ.
        let mergedOrderIDs = Set(mergedOrders.map(\.id))
        var mergedPayments = currentPayments
        let currentPaymentIDs = Set(currentPayments.map(\.id))
        var seenPaymentIDs = currentPaymentIDs
        for payment in payments
        where seenPaymentIDs.insert(payment.id).inserted {
            if let orderID = payment.orderID,
               !mergedOrderIDs.contains(orderID) { continue }
            if mergedPayments.contains(where: { $0.isDuplicate(of: payment) }) {
                continue
            }
            mergedPayments.append(payment)
        }
        var mergedShipments = currentShipments
        var seenShipmentIDs = Set(currentShipments.map(\.id))
        for shipment in shipments
        where seenShipmentIDs.insert(shipment.id).inserted {
            guard mergedOrderIDs.contains(shipment.orderID) else { continue }
            if !shipment.trackingCode.isEmpty,
               mergedShipments.contains(where: {
                   $0.orderID == shipment.orderID
                       && $0.trackingCode == shipment.trackingCode
               }) { continue }
            mergedShipments.append(shipment)
        }

        return SGBusinessBackup(
            version: 2, exportedAt: exportedAt,
            accounts: mergedAccounts, customers: mergedCustomers,
            flags: mergedFlags, orders: mergedOrders,
            appointments: mergedAppointments, catalog: mergedCatalog,
            bankAccount: mergedBankAccount,
            payments: mergedPayments, shipments: mergedShipments)
    }
}
