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
        let lines = text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let header = lines.first else { return result }
        let columns = splitCSVLine(header).map { $0.lowercased().trimmingCharacters(in: .whitespaces) }
        let nameIndex = columns.firstIndex(where: { ["name", "ten", "tên", "displayname"].contains($0) }) ?? 0
        let phoneIndex = columns.firstIndex(where: { ["phone", "sdt", "sđt", "số điện thoại"].contains($0) })
        let tagIndex = columns.firstIndex(where: { ["tag", "tags", "nhãn", "nhan"].contains($0) })
        var seenPhones = Set<String>()
        for (offset, line) in lines.dropFirst().enumerated() {
            let fields = splitCSVLine(line)
            guard fields.indices.contains(nameIndex) else {
                result.errors.append("Dòng \(offset + 2): thiếu cột tên")
                continue
            }
            let name = fields[nameIndex].trimmingCharacters(in: .whitespaces)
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
                tags = fields[tagIndex].split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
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
        var name: String?
        var phone: String?
        func flush() {
            if let name, !name.isEmpty {
                result.customers.append(SGCustomer(displayName: name, phone: phone.map(normalizePhone)))
            }
            name = nil
            phone = nil
        }
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("FN:") {
                name = String(line.dropFirst(3))
            } else if line.hasPrefix("TEL") {
                if let colon = line.firstIndex(of: ":") {
                    phone = String(line[line.index(after: colon)...])
                }
            } else if line == "END:VCARD" {
                flush()
            }
        }
        flush()
        return result
    }

    public static func normalizePhone(_ raw: String) -> String {
        var digits = raw.filter { $0.isNumber || $0 == "+" }
        if digits.hasPrefix("+84") {
            digits = "0" + digits.dropFirst(3)
        } else if digits.hasPrefix("84"), digits.count >= 11 {
            digits = "0" + digits.dropFirst(2)
        }
        return digits
    }

    static func splitCSVLine(_ line: String) -> [String] {
        var fields: [String] = []
        var current = ""
        var inQuotes = false
        var iterator = line.makeIterator()
        while let char = iterator.next() {
            if char == "\"" {
                inQuotes.toggle()
            } else if char == "," && !inQuotes {
                fields.append(current)
                current = ""
            } else {
                current.append(char)
            }
        }
        fields.append(current)
        return fields
    }

    static func escapeCSV(_ value: String) -> String {
        var safe = value
        if let first = safe.first, "=+-@".contains(first) {
            safe = "'" + safe
        }
        if safe.contains(",") || safe.contains("\"") || safe.contains("\n") {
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
        var mergedCustomers = customers
        let currentByID = Dictionary(currentCustomers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in mergedCustomers.indices {
            if let current = currentByID[mergedCustomers[index].id], current.optedOut {
                mergedCustomers[index].optedOut = true
            }
        }
        var mergedAccounts = accounts
        let currentAccountByKey = Dictionary(currentAccounts.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        for index in mergedAccounts.indices {
            if let current = currentAccountByKey[mergedAccounts[index].key],
               current.state != .active, mergedAccounts[index].state == .active {
                mergedAccounts[index].state = current.state
            }
        }
        var mergedFlags = flags
        mergedFlags.killSwitch = currentFlags.killSwitch || flags.killSwitch
        mergedFlags.automation = currentFlags.automation && flags.automation
        mergedFlags.aiAutoReply = currentFlags.aiAutoReply && flags.aiAutoReply
        mergedFlags.campaigns = currentFlags.campaigns && flags.campaigns
        return SGBusinessBackup(
            version: version, exportedAt: exportedAt,
            accounts: mergedAccounts, customers: mergedCustomers,
            flags: mergedFlags)
    }
}
