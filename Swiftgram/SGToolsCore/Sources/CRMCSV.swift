import Foundation

/// Offline CSV preview. Import never grants consent or modifies Telegram contacts.
public enum CRMCSV {
    public static let maximumBytes = 2 * 1024 * 1024
    public struct Preview {
        public var customers: [CRMCustomer]
        public let duplicateRows: [Int]
        public let invalidRows: [Int]
    }
    private static func parse(_ data: Data) throws -> [[String]] {
        guard data.count <= maximumBytes else { throw CRMError.tooLarge }
        guard var text = String(data: data, encoding: .utf8) else { throw CRMError.invalid }
        if text.first == "\u{FEFF}" { text.removeFirst() }
        var rows: [[String]] = [], row: [String] = [], cell = ""
        var quoted = false, closed = false
        func field() { row.append(cell); cell = ""; closed = false }
        func record() { field(); rows.append(row); row = [] }
        for ch in text {
            if quoted {
                if ch == "\"" { quoted = false; closed = true } else { cell.append(ch) }
            } else if closed && ch == "\"" { cell.append(ch); quoted = true; closed = false }
            else if ch == "," { field() }
            else if ch == "\n" || ch == "\r" || ch == "\r\n" { record() }
            else if ch == "\"" && cell.isEmpty && !closed { quoted = true }
            else { guard !closed && ch != "\"" else { throw CRMError.invalid }; cell.append(ch) }
            guard row.count <= 32, rows.count <= CRMStore.maximumCustomers + 1, cell.utf8.count <= 65536 else { throw CRMError.tooLarge }
        }
        guard !quoted else { throw CRMError.invalid }
        if !row.isEmpty || !cell.isEmpty || closed { record() }
        return rows
    }
    /// `mapping` renames source columns to canonical fields
    /// (name/username/phone/notes/stage/labels/source/follow_up), e.g. ["ho_ten": "name"].
    public static func preview(_ data: Data, accountID: Int64, existing: [CRMCustomer], mapping: [String: String] = [:]) throws -> Preview {
        guard existing.allSatisfy({ $0.accountID == accountID }) else { throw CRMError.wrongAccount }
        let rows = try parse(data)
        guard let header = rows.first else { throw CRMError.invalid }
        let keys = header.map { raw -> String in
            let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return mapping[key] ?? key
        }
        guard keys.contains("name"), Set(keys).count == keys.count,
              Set(keys).isSubset(of: ["name", "username", "phone", "notes", "stage", "labels", "source", "follow_up"]) else { throw CRMError.invalid }
        var result: [CRMCustomer] = [], duplicates: [Int] = [], invalid: [Int] = []
        for (offset, row) in rows.dropFirst().enumerated() {
            let number = offset + 2
            if row.allSatisfy({ $0.isEmpty }) { continue }
            guard row.count == keys.count else { invalid.append(number); continue }
            let fields = Dictionary(uniqueKeysWithValues: zip(keys, row))
            var c = CRMCustomer(accountID: accountID, name: (fields["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
            c.username = (fields["username"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines); c.phone = (fields["phone"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            c.notes = fields["notes"] ?? ""; c.source = "csv"
            if let stageText = fields["stage"], !stageText.isEmpty {
                guard let stage = CRMStage(rawValue: stageText.trimmingCharacters(in: .whitespaces).lowercased()) else { invalid.append(number); continue }
                c.stage = stage
            }
            if let labelsText = fields["labels"], !labelsText.isEmpty {
                c.labels = Array(Set(labelsText.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })).sorted()
            }
            if let followText = fields["follow_up"], !followText.isEmpty {
                guard let date = ISO8601DateFormatter().date(from: followText.trimmingCharacters(in: .whitespaces)) else { invalid.append(number); continue }
                c.followUp = date
            }
            guard !c.name.isEmpty, c.name.utf8.count <= 512, c.username.utf8.count <= 128, c.phone.utf8.count <= 64,
                  c.notes.utf8.count <= 8192, c.labels.count <= 32,
                  c.labels.allSatisfy({ $0.utf8.count <= 128 }) else { invalid.append(number); continue }
            if (existing + result).contains(where: { c.suggestsDuplicate(of: $0) }) { duplicates.append(number); continue }
            result.append(c)
        }
        return Preview(customers: result, duplicateRows: duplicates, invalidRows: invalid)
    }
    public static func export(_ customers: [CRMCustomer], accountID: Int64) throws -> Data {
        guard customers.allSatisfy({ $0.accountID == accountID }) else { throw CRMError.wrongAccount }
        func escape(_ value: String) -> String {
            let first = value.trimmingCharacters(in: .whitespacesAndNewlines).first
            let safe = (first.map { "=+-@".contains($0) } ?? false) || value.hasPrefix("\t") || value.hasPrefix("\r") || value.hasPrefix("\n") ? "'" + value : value
            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        var lines = ["name,username,phone,stage,labels,source,follow_up,notes"]
        let formatter = ISO8601DateFormatter()
        for c in customers {
            let follow = c.followUp.map { formatter.string(from: $0) } ?? ""
            lines.append([c.name, c.username, c.phone, c.stage.rawValue, c.labels.joined(separator: ";"), c.source, follow, c.notes].map(escape).joined(separator: ","))
        }
        let data = Data(lines.joined(separator: "\r\n").utf8)
        guard data.count <= maximumBytes else { throw CRMError.tooLarge }; return data
    }
}
