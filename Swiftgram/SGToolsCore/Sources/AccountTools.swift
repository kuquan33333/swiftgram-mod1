import Foundation

public enum ToolsProxyImportError: Error, Equatable { case tooLarge, invalidEncoding, invalidRecord, multipleRecords }

/// One user-selected, credential-free SOCKS5 endpoint. No activation or network access.
public struct ToolsProxyEndpoint: Equatable {
    public let host: String
    public let port: Int32
    public static let maximumBytes = 4096

    public static func parse(_ data: Data) throws -> ToolsProxyEndpoint {
        guard data.count <= maximumBytes else { throw ToolsProxyImportError.tooLarge }
        guard var text = String(data: data, encoding: .utf8) else { throw ToolsProxyImportError.invalidEncoding }
        if text.hasPrefix("\u{feff}") { text.removeFirst() }
        var rows = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if rows.first?.lowercased() == "host,port" { rows.removeFirst() }
        guard !rows.isEmpty else { throw ToolsProxyImportError.invalidRecord }
        guard rows.count == 1 else { throw ToolsProxyImportError.multipleRecords }
        var row = rows[0]
        if row.lowercased().hasPrefix("socks5://") { row = String(row.dropFirst(9)) }
        let separator: Character = row.contains(",") ? "," : ":"
        let fields = row.split(separator: separator, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard fields.count == 2 else { throw ToolsProxyImportError.invalidRecord }
        let host = fields[0].lowercased(), portText = fields[1]
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        let asciiLetter: (UInt8) -> Bool = { (97...122).contains($0) }
        let digit: (UInt8) -> Bool = { (48...57).contains($0) }
        guard !host.isEmpty, host.utf8.count <= 253, !parts.isEmpty,
              parts.allSatisfy({ part in
                  !part.isEmpty && part.utf8.count <= 63 && part.first != "-" && part.last != "-" && part.utf8.allSatisfy { asciiLetter($0) || digit($0) || $0 == 45 }
              }), !portText.isEmpty, portText.utf8.allSatisfy(digit),
              let port = Int32(portText), (1...65535).contains(port) else { throw ToolsProxyImportError.invalidRecord }
        if host.utf8.allSatisfy({ digit($0) || $0 == 46 }) {
            guard parts.count == 4, parts.allSatisfy({ part in
                (part.count == 1 || part.first != "0") && UInt8(part) != nil
            }) else { throw ToolsProxyImportError.invalidRecord }
        }
        return ToolsProxyEndpoint(host: host, port: port)
    }
}

/// Preserve native order, remove duplicate records, put the current account first.
public enum ToolsAccountRoster {
    public static func orderedIDs(_ ids: [Int64], current: Int64?) -> [Int64] {
        var seen = Set<Int64>()
        var result = ids.filter { seen.insert($0).inserted }
        if let current, let index = result.firstIndex(of: current) {
            result.remove(at: index)
            result.insert(current, at: 0)
        }
        return result
    }
    public static func canSwitch(to id: Int64, current: Int64?, available: [Int64], enabled: Bool) -> Bool {
        enabled && current != nil && current != id && available.contains(id)
    }
}
