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
        guard let header = records.first else { return result }
        let columns = header.map { $0.lowercased().trimmingCharacters(in: .whitespaces) }
        let nameIndex = columns.firstIndex(where: { ["name", "ten", "tên", "displayname", "display_name"].contains($0) }) ?? 0
        let phoneIndex = columns.firstIndex(where: { ["phone", "sdt", "sđt", "số điện thoại", "phone_number", "mobile"].contains($0) })
        let tagIndex = columns.firstIndex(where: { ["tag", "tags", "nhãn", "nhan"].contains($0) })
        var seenPhones = Set<String>()
        for (offset, fields) in records.dropFirst().enumerated() {
            guard fields.indices.contains(nameIndex) else {
                result.errors.append("Dòng \(offset + 2): thiếu cột tên")
                continue
            }
            let name = unescapeFormula(fields[nameIndex].trimmingCharacters(in: .whitespaces))
            if name.isEmpty {
                result.errors.append("Dòng \(offset + 2): tên trống")
                continue
            }
            var phone: String?
            if let phoneIndex, fields.indices.contains(phoneIndex) {
                let raw = fields[phoneIndex].trimmingCharacters(in: .whitespaces)
                if !raw.isEmpty {
                    let normalized = normalizePhone(raw)
                    if seenPhones.contains(normalized) {
                        result.errors.append("Dòng \(offset + 2): trùng số điện thoại")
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
            if char == "\r" || char == "\n" {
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

/// Sao lưu Business Suite dạng JSON có phiên bản. Không chứa bí mật.
public struct SGBusinessBackup: Codable, Sendable {
    public var version: Int
    public var exportedAt: Date
    public var accounts: [SGBusinessAccount]
    public var customers: [SGCustomer]
    public var flags: SGFeatureFlags

    public init(version: Int = 1, exportedAt: Date, accounts: [SGBusinessAccount], customers: [SGCustomer], flags: SGFeatureFlags) {
        self.version = version
        self.exportedAt = exportedAt
        self.accounts = accounts
        self.customers = customers
        self.flags = flags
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
        guard backup.version == 1 else {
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
    public func mergedSafely(
        currentAccounts: [SGBusinessAccount],
        currentCustomers: [SGCustomer],
        currentFlags: SGFeatureFlags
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
        return SGBusinessBackup(
            version: version, exportedAt: exportedAt,
            accounts: mergedAccounts, customers: mergedCustomers,
            flags: mergedFlags)
    }
}
