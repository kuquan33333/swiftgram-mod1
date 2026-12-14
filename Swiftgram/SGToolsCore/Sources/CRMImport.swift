import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Offline import formats beyond CSV. Every parser returns a preview with
/// per-row errors; nothing is written and no consent is granted until the
/// caller confirms through `CRMStore.insertImported`.
public enum CRMImport {
    public struct Preview {
        public let customers: [CRMCustomer]
        public let duplicateRows: [Int]
        public let invalidRows: [Int]
    }
    private static func finish(_ candidates: [(Int, CRMCustomer?)], existing: [CRMCustomer]) -> Preview {
        var result: [CRMCustomer] = [], duplicates: [Int] = [], invalid: [Int] = []
        for (number, candidate) in candidates {
            guard let candidate else { invalid.append(number); continue }
            if (existing + result).contains(where: { candidate.suggestsDuplicate(of: $0) }) {
                duplicates.append(number); continue
            }
            result.append(candidate)
        }
        return Preview(customers: result, duplicateRows: duplicates, invalidRows: invalid)
    }
    private static func valid(_ c: CRMCustomer) -> CRMCustomer? {
        guard !c.name.isEmpty, c.name.utf8.count <= 512, c.username.utf8.count <= 128,
              c.phone.utf8.count <= 64, c.notes.utf8.count <= 8192 else { return nil }
        return c
    }

    /// TXT: one customer per line. `Name`, `Name - phone`, `Name, phone`,
    /// `Name<TAB>@username`, `Name; phone; notes`.
    public static func previewTXT(_ data: Data, accountID: Int64, existing: [CRMCustomer]) throws -> Preview {
        guard data.count <= CRMCSV.maximumBytes else { throw CRMError.tooLarge }
        guard existing.allSatisfy({ $0.accountID == accountID }) else { throw CRMError.wrongAccount }
        guard var text = String(data: data, encoding: .utf8) else { throw CRMError.invalid }
        if text.hasPrefix("\u{feff}") { text.removeFirst() }
        var candidates: [(Int, CRMCustomer?)] = []
        var number = 0
        for raw in text.split(whereSeparator: \.isNewline) {
            number += 1
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            guard number <= CRMStore.maximumCustomers else { throw CRMError.tooLarge }
            var parts: [String]
            if line.contains("\t") { parts = line.split(separator: "\t").map { $0.trimmingCharacters(in: .whitespaces) } }
            else if line.contains(";") { parts = line.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) } }
            else if line.contains(" - ") { parts = line.components(separatedBy: " - ").map { $0.trimmingCharacters(in: .whitespaces) } }
            else if line.contains(",") { parts = line.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) } }
            else { parts = [line] }
            var c = CRMCustomer(accountID: accountID, name: parts.first ?? "")
            c.source = "txt"
            if parts.count > 1 {
                let second = parts[1]
                if second.hasPrefix("@") { c.username = second } else { c.phone = second }
            }
            if parts.count > 2 { c.notes = parts[2...].joined(separator: "; ") }
            candidates.append((number, valid(c)))
        }
        return finish(candidates, existing: existing)
    }

    /// vCard 3/4: FN, TEL, NOTE, CATEGORIES (labels), X-TELEGRAM or t.me URL.
    public static func previewVCard(_ data: Data, accountID: Int64, existing: [CRMCustomer]) throws -> Preview {
        guard data.count <= CRMCSV.maximumBytes else { throw CRMError.tooLarge }
        guard existing.allSatisfy({ $0.accountID == accountID }) else { throw CRMError.wrongAccount }
        guard let text = String(data: data, encoding: .utf8) else { throw CRMError.invalid }
        // Unfold continuation lines (leading space/tab).
        var lines: [String] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            if (raw.hasPrefix(" ") || raw.hasPrefix("\t")), !lines.isEmpty {
                lines[lines.count - 1] += raw.dropFirst()
            } else {
                lines.append(String(raw))
            }
        }
        func unescape(_ value: String) -> String {
            value.replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\,", with: ",")
                .replacingOccurrences(of: "\\;", with: ";")
                .replacingOccurrences(of: "\\\\", with: "\\")
        }
        var candidates: [(Int, CRMCustomer?)] = []
        var current: CRMCustomer?
        var cardNumber = 0
        for line in lines {
            let upper = line.uppercased()
            if upper.hasPrefix("BEGIN:VCARD") {
                cardNumber += 1
                guard cardNumber <= CRMStore.maximumCustomers else { throw CRMError.tooLarge }
                current = CRMCustomer(accountID: accountID, name: "")
                current?.source = "vcard"
                continue
            }
            if upper.hasPrefix("END:VCARD") {
                if let current { candidates.append((cardNumber, valid(current))) }
                current = nil
                continue
            }
            guard current != nil, let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].uppercased().split(separator: ";").first.map(String.init) ?? ""
            let value = unescape(String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces))
            switch key {
            case "FN": current?.name = value
            case "TEL": if current?.phone.isEmpty == true { current?.phone = value }
            case "NOTE": current?.notes = value
            case "CATEGORIES": current?.labels = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            case "X-TELEGRAM": current?.username = value.hasPrefix("@") ? value : "@" + value
            case "URL":
                if let range = value.range(of: "t.me/") {
                    let name = value[range.upperBound...].split(separator: "/").first.map(String.init) ?? ""
                    if !name.isEmpty { current?.username = "@" + name }
                }
            default: break
            }
        }
        if current != nil { candidates.append((cardNumber, nil)) }
        return finish(candidates, existing: existing)
    }
}

// MARK: - Minimal ZIP reader/writer (XLSX container), bounded and traversal-safe

enum CRMZip {
    static let maximumEntries = 200
    static let maximumUnpacked = 16 * 1024 * 1024
    static func read(_ data: Data) throws -> [String: Data] {
        guard data.count >= 22, data.count <= CRMCSV.maximumBytes else { throw CRMError.tooLarge }
        func u16(_ offset: Int) -> Int? {
            guard offset >= 0, offset + 2 <= data.count else { return nil }
            return Int(data[data.startIndex + offset]) | (Int(data[data.startIndex + offset + 1]) << 8)
        }
        func u32(_ offset: Int) -> Int? {
            guard offset >= 0, offset + 4 <= data.count else { return nil }
            let s = data.startIndex + offset
            return Int(data[s]) | (Int(data[s + 1]) << 8) | (Int(data[s + 2]) << 16) | (Int(data[s + 3]) << 24)
        }
        var end: Int?
        var offset = data.count - 22
        while offset >= max(0, data.count - 22 - 0xffff) {
            if u32(offset) == 0x06054b50 { end = offset; break }
            offset -= 1
        }
        guard let end, let count = u16(end + 10), let dirSize = u32(end + 12), let dirOffset = u32(end + 16),
              count > 0, count <= maximumEntries, dirOffset + dirSize <= end else { throw CRMError.invalid }
        var entries: [String: Data] = [:]
        var total = 0
        var position = dirOffset
        for _ in 0..<count {
            guard u32(position) == 0x02014b50, let flags = u16(position + 8), let method = u16(position + 10),
                  let compressed = u32(position + 20), let uncompressed = u32(position + 24),
                  let nameLen = u16(position + 28), let extraLen = u16(position + 30),
                  let commentLen = u16(position + 32), let localOffset = u32(position + 42) else { throw CRMError.invalid }
            let nameStart = position + 46
            guard nameStart + nameLen <= end,
                  let name = String(data: data.subdata(in: (data.startIndex + nameStart)..<(data.startIndex + nameStart + nameLen)), encoding: .utf8) else { throw CRMError.invalid }
            // Reject traversal, absolute paths, encryption and zip64 sentinels.
            guard !name.contains(".."), !name.hasPrefix("/"), !name.contains("\\"),
                  flags & 1 == 0, compressed != 0xffffffff, uncompressed != 0xffffffff, localOffset != 0xffffffff else { throw CRMError.invalid }
            total += uncompressed
            guard total <= maximumUnpacked else { throw CRMError.tooLarge }
            guard u32(localOffset) == 0x04034b50, let localName = u16(localOffset + 26), let localExtra = u16(localOffset + 28) else { throw CRMError.invalid }
            let dataStart = localOffset + 30 + localName + localExtra
            guard dataStart + compressed <= data.count else { throw CRMError.invalid }
            let payload = data.subdata(in: (data.startIndex + dataStart)..<(data.startIndex + dataStart + compressed))
            let content: Data
            switch method {
            case 0: content = payload
            case 8: content = try CRMInflate.decompress(payload, expectedSize: uncompressed)
            default: throw CRMError.invalid
            }
            guard content.count == uncompressed else { throw CRMError.invalid }
            entries[name] = content
            position = nameStart + nameLen + extraLen + commentLen
        }
        return entries
    }

    static func writeStored(_ files: [(String, Data)]) -> Data {
        var out = Data()
        var central = Data()
        func append16(_ value: Int, to data: inout Data) {
            data.append(UInt8(value & 0xff)); data.append(UInt8((value >> 8) & 0xff))
        }
        func append32(_ value: Int, to data: inout Data) {
            for shift in [0, 8, 16, 24] { data.append(UInt8((value >> shift) & 0xff)) }
        }
        for (name, content) in files {
            let nameData = Data(name.utf8)
            let crc = crc32(content)
            let localOffset = out.count
            append32(0x04034b50, to: &out); append16(20, to: &out); append16(0x800, to: &out)
            append16(0, to: &out); append16(0, to: &out); append16(0, to: &out)
            append32(crc, to: &out); append32(content.count, to: &out); append32(content.count, to: &out)
            append16(nameData.count, to: &out); append16(0, to: &out)
            out.append(nameData); out.append(content)
            append32(0x02014b50, to: &central); append16(20, to: &central); append16(20, to: &central)
            append16(0x800, to: &central); append16(0, to: &central); append16(0, to: &central); append16(0, to: &central)
            append32(crc, to: &central); append32(content.count, to: &central); append32(content.count, to: &central)
            append16(nameData.count, to: &central); append16(0, to: &central); append16(0, to: &central)
            append16(0, to: &central); append16(0, to: &central); append32(0, to: &central)
            append32(localOffset, to: &central)
            central.append(nameData)
        }
        let dirOffset = out.count
        out.append(central)
        append32(0x06054b50, to: &out); append16(0, to: &out); append16(0, to: &out)
        append16(files.count, to: &out); append16(files.count, to: &out)
        append32(central.count, to: &out); append32(dirOffset, to: &out); append16(0, to: &out)
        return out
    }
    static func crc32(_ data: Data) -> Int {
        var crc: UInt32 = 0xffffffff
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xedb88320 & (0 &- (crc & 1))) }
        }
        return Int(crc ^ 0xffffffff)
    }
}

/// RFC 1951 DEFLATE decompression, bounded output.
enum CRMInflate {
    private struct BitReader {
        let data: Data
        var position = 0
        var bitBuffer: UInt32 = 0
        var bitCount = 0
        mutating func bits(_ count: Int) throws -> Int {
            while bitCount < count {
                guard position < data.count else { throw CRMError.invalid }
                bitBuffer |= UInt32(data[data.startIndex + position]) << bitCount
                position += 1; bitCount += 8
            }
            let value = Int(bitBuffer & ((1 << count) - 1))
            bitBuffer >>= count; bitCount -= count
            return value
        }
        mutating func alignByte() {
            let drop = bitCount % 8
            bitBuffer >>= drop; bitCount -= drop
        }
    }
    private struct Huffman {
        let counts: [Int]
        let symbols: [Int]
        init(lengths: [Int]) throws {
            var counts = [Int](repeating: 0, count: 16)
            for length in lengths { counts[length] += 1 }
            counts[0] = 0
            var offsets = [Int](repeating: 0, count: 16)
            for i in 1..<16 { offsets[i] = offsets[i - 1] + counts[i - 1] }
            var symbols = [Int](repeating: 0, count: lengths.count)
            for (symbol, length) in lengths.enumerated() where length != 0 {
                symbols[offsets[length]] = symbol
                offsets[length] += 1
            }
            self.counts = counts
            self.symbols = symbols
        }
        func decode(_ reader: inout BitReader) throws -> Int {
            var code = 0, first = 0, index = 0
            for length in 1...15 {
                code |= try reader.bits(1)
                let count = counts[length]
                if code - first < count { return symbols[index + (code - first)] }
                index += count
                first = (first + count) << 1
                code <<= 1
            }
            throw CRMError.invalid
        }
    }
    static func decompress(_ data: Data, expectedSize: Int) throws -> Data {
        guard expectedSize <= CRMZip.maximumUnpacked else { throw CRMError.tooLarge }
        var reader = BitReader(data: data)
        var out = Data()
        out.reserveCapacity(expectedSize)
        let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
        let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
        let distBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
        let distExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
        while true {
            let final = try reader.bits(1)
            let type = try reader.bits(2)
            switch type {
            case 0:
                reader.alignByte()
                let length = try reader.bits(16)
                _ = try reader.bits(16)
                for _ in 0..<length { out.append(UInt8(try reader.bits(8))) }
            case 1, 2:
                let literal: Huffman, distance: Huffman
                if type == 1 {
                    var litLengths = [Int](repeating: 8, count: 288)
                    for i in 144...255 { litLengths[i] = 9 }
                    for i in 256...279 { litLengths[i] = 7 }
                    literal = try Huffman(lengths: litLengths)
                    distance = try Huffman(lengths: [Int](repeating: 5, count: 30))
                } else {
                    let hlit = try reader.bits(5) + 257
                    let hdist = try reader.bits(5) + 1
                    let hclen = try reader.bits(4) + 4
                    let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
                    var codeLengths = [Int](repeating: 0, count: 19)
                    for i in 0..<hclen { codeLengths[order[i]] = try reader.bits(3) }
                    let codeHuffman = try Huffman(lengths: codeLengths)
                    var lengths: [Int] = []
                    while lengths.count < hlit + hdist {
                        let symbol = try codeHuffman.decode(&reader)
                        switch symbol {
                        case 0...15: lengths.append(symbol)
                        case 16:
                            guard let last = lengths.last else { throw CRMError.invalid }
                            lengths.append(contentsOf: repeatElement(last, count: try reader.bits(2) + 3))
                        case 17: lengths.append(contentsOf: repeatElement(0, count: try reader.bits(3) + 3))
                        case 18: lengths.append(contentsOf: repeatElement(0, count: try reader.bits(7) + 11))
                        default: throw CRMError.invalid
                        }
                    }
                    guard lengths.count == hlit + hdist else { throw CRMError.invalid }
                    literal = try Huffman(lengths: Array(lengths[..<hlit]))
                    distance = try Huffman(lengths: Array(lengths[hlit...]))
                }
                while true {
                    let symbol = try literal.decode(&reader)
                    if symbol < 256 {
                        out.append(UInt8(symbol))
                    } else if symbol == 256 {
                        break
                    } else {
                        let index = symbol - 257
                        guard index < lengthBase.count else { throw CRMError.invalid }
                        let length = lengthBase[index] + (try reader.bits(lengthExtra[index]))
                        let distSymbol = try distance.decode(&reader)
                        guard distSymbol < distBase.count else { throw CRMError.invalid }
                        let dist = distBase[distSymbol] + (try reader.bits(distExtra[distSymbol]))
                        guard dist <= out.count else { throw CRMError.invalid }
                        for _ in 0..<length {
                            out.append(out[out.index(out.endIndex, offsetBy: -dist)])
                        }
                    }
                    guard out.count <= expectedSize else { throw CRMError.tooLarge }
                }
            default:
                throw CRMError.invalid
            }
            if final == 1 { break }
        }
        guard out.count == expectedSize else { throw CRMError.invalid }
        return out
    }
}

// MARK: - XLSX

private final class XLSXSheetParser: NSObject, XMLParserDelegate {
    var sharedStrings: [String] = []
    var rows: [[String]] = []
    private var currentRow: [String] = []
    private var currentCellType = ""
    private var currentText = ""
    private var inSharedItem = false
    private var sharedText = ""
    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        switch element {
        case "si": inSharedItem = true; sharedText = ""
        case "row": currentRow = []
        case "c": currentCellType = attributes["t"] ?? ""; currentText = ""
        default: break
        }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inSharedItem { sharedText += string } else { currentText += string }
    }
    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        switch element {
        case "si": sharedStrings.append(sharedText); inSharedItem = false
        case "c":
            var value = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if currentCellType == "s", let index = Int(value), sharedStrings.indices.contains(index) {
                value = sharedStrings[index]
            }
            currentRow.append(value)
        case "row": if !currentRow.isEmpty { rows.append(currentRow) }
        default: break
        }
    }
}

extension CRMImport {
    /// XLSX first sheet with the same header/mapping contract as CSV.
    public static func previewXLSX(_ data: Data, accountID: Int64, existing: [CRMCustomer], mapping: [String: String] = [:]) throws -> Preview {
        guard existing.allSatisfy({ $0.accountID == accountID }) else { throw CRMError.wrongAccount }
        let entries = try CRMZip.read(data)
        let parser = XLSXSheetParser()
        if let shared = entries["xl/sharedStrings.xml"] {
            let xml = XMLParser(data: shared)
            xml.delegate = parser
            guard xml.parse() else { throw CRMError.invalid }
        }
        guard let sheet = entries["xl/worksheets/sheet1.xml"] ?? entries.first(where: { $0.key.hasPrefix("xl/worksheets/") && $0.key.hasSuffix(".xml") })?.value else {
            throw CRMError.invalid
        }
        let xml = XMLParser(data: sheet)
        xml.delegate = parser
        guard xml.parse(), parser.rows.count <= CRMStore.maximumCustomers + 1 else { throw CRMError.invalid }
        // Reuse the CSV contract by re-serializing with proper quoting.
        func escape(_ value: String) -> String { "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let width = parser.rows.first?.count ?? 0
        let csv = parser.rows.map { row in
            (row + Array(repeating: "", count: max(0, width - row.count))).map(escape).joined(separator: ",")
        }.joined(separator: "\r\n")
        var preview = try CRMCSV.preview(Data(csv.utf8), accountID: accountID, existing: existing, mapping: mapping)
        for index in preview.customers.indices { preview.customers[index].source = "xlsx" }
        return Preview(customers: preview.customers, duplicateRows: preview.duplicateRows, invalidRows: preview.invalidRows)
    }

    /// Export a real .xlsx (stored ZIP entries, inline strings, formula-safe).
    public static func exportXLSX(_ customers: [CRMCustomer], accountID: Int64) throws -> Data {
        guard customers.allSatisfy({ $0.accountID == accountID }) else { throw CRMError.wrongAccount }
        func xmlEscape(_ value: String) -> String {
            let first = value.trimmingCharacters(in: .whitespaces).first
            let safe = (first.map { "=+-@".contains($0) } ?? false) ? "'" + value : value
            return safe.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
        }
        let formatter = ISO8601DateFormatter()
        var rows: [[String]] = [["name", "username", "phone", "stage", "labels", "source", "follow_up", "notes"]]
        for c in customers {
            rows.append([c.name, c.username, c.phone, c.stage.rawValue, c.labels.joined(separator: ";"), c.source,
                         c.followUp.map { formatter.string(from: $0) } ?? "", c.notes])
        }
        var sheet = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>"
        for (rowIndex, row) in rows.enumerated() {
            sheet += "<row r=\"\(rowIndex + 1)\">"
            for (colIndex, value) in row.enumerated() {
                let column = String(UnicodeScalar(UInt8(65 + colIndex)))
                sheet += "<c r=\"\(column)\(rowIndex + 1)\" t=\"inlineStr\"><is><t>\(xmlEscape(value))</t></is></c>"
            }
            sheet += "</row>"
        }
        sheet += "</sheetData></worksheet>"
        let contentTypes = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/><Override PartName=\"/xl/worksheets/sheet1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/></Types>"
        let rels = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>"
        let workbook = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"><sheets><sheet name=\"CRM\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>"
        let workbookRels = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet1.xml\"/></Relationships>"
        let data = CRMZip.writeStored([
            ("[Content_Types].xml", Data(contentTypes.utf8)),
            ("_rels/.rels", Data(rels.utf8)),
            ("xl/workbook.xml", Data(workbook.utf8)),
            ("xl/_rels/workbook.xml.rels", Data(workbookRels.utf8)),
            ("xl/worksheets/sheet1.xml", Data(sheet.utf8))
        ])
        guard data.count <= CRMCSV.maximumBytes else { throw CRMError.tooLarge }
        return data
    }
}
