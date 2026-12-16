import Foundation

/// Nhập khách từ XLSX (Excel) thuần Swift, không thư viện ngoài:
/// đọc ZIP (stored/deflate), giải nén inflate RFC 1951, parse XML tối
/// thiểu cho sharedStrings + sheet đầu tiên. Chỉ lấy giá trị đã lưu
/// trong ô (cached value), KHÔNG chạy công thức/macro — file lạ không
/// thực thi được gì. Giới hạn kích thước/số dòng chống zip-bomb.
public extension SGImportExport {
    static let maxXLSXUncompressedBytes = 32 * 1024 * 1024
    static let maxXLSXRows = 20_000
    static let maxXLSXColumns = 64

    static func parseXLSX(_ data: Data) -> ImportResult {
        var result = ImportResult(customers: [], errors: [])
        guard data.count <= maxImportBytes else {
            result.errors.append("File vượt quá 10 MB")
            return result
        }
        let entries: [String: Data]
        do {
            entries = try SGZipReader.read(data, maxTotalUncompressed: maxXLSXUncompressedBytes)
        } catch {
            result.errors.append("File không phải XLSX hợp lệ hoặc bị hỏng. Hãy mở bằng Excel rồi lưu lại dạng .xlsx, hoặc xuất CSV.")
            return result
        }
        guard let sheetPath = firstSheetPath(entries: entries),
              let sheetData = entries[sheetPath] else {
            result.errors.append("File XLSX không có trang tính nào đọc được.")
            return result
        }
        let sharedStrings = entries["xl/sharedStrings.xml"]
            .map { SGXLSXSheetParser.sharedStrings(from: $0) } ?? []
        let rows = SGXLSXSheetParser.rows(from: sheetData, sharedStrings: sharedStrings)
        guard !rows.isEmpty else {
            result.errors.append("Trang tính đầu tiên trống, chưa có khách nào để nhập.")
            return result
        }
        if rows.count > maxXLSXRows {
            result.errors.append("Trang tính có hơn \(maxXLSXRows) dòng, vượt giới hạn nhập an toàn.")
            return result
        }
        return parseRows(rows.map { Array($0.prefix(maxXLSXColumns)) },
                         phoneFixup: xlsxPhoneFixup)
    }

    /// Excel lưu số điện thoại dạng số nên mất số 0 đầu (0901234567 ->
    /// 901234567) hoặc thành 84901234567. Chỉ sửa đúng hai dạng này.
    static func xlsxPhoneFixup(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespaces)
        // Ô số lớn có thể bị Excel ghi dạng khoa học 8.4901234567E+10.
        if let number = Double(value), value.contains("E") || value.contains("e"),
           number == number.rounded(), abs(number) < 1e15 {
            value = String(Int64(number))
        }
        let digits = value.filter { $0.isNumber }
        if digits.count == 9, let first = digits.first, "35789".contains(first),
           value.allSatisfy({ $0.isNumber }) {
            return "0" + digits
        }
        return value
    }

    private static func firstSheetPath(entries: [String: Data]) -> String? {
        // workbook.xml + quan hệ (rels) cho đúng sheet đầu tiên người
        // dùng thấy; thiếu/hỏng thì lùi về sheet1.xml theo quy ước.
        if let workbook = entries["xl/workbook.xml"],
           let rels = entries["xl/_rels/workbook.xml.rels"] {
            let sheetIDs = SGXLSXSheetParser.workbookSheetRelationIDs(from: workbook)
            let targets = SGXLSXSheetParser.relationshipTargets(from: rels)
            for id in sheetIDs {
                guard let target = targets[id] else { continue }
                let path = target.hasPrefix("/")
                    ? String(target.dropFirst())
                    : "xl/" + target
                let normalized = path.replacingOccurrences(of: "xl/xl/", with: "xl/")
                if entries[normalized] != nil { return normalized }
            }
        }
        if entries["xl/worksheets/sheet1.xml"] != nil {
            return "xl/worksheets/sheet1.xml"
        }
        return entries.keys
            .filter { $0.hasPrefix("xl/worksheets/") && $0.hasSuffix(".xml") }
            .sorted().first
    }
}

// MARK: - ZIP tối thiểu (chỉ đọc, chống zip-bomb)

enum SGZipReader {
    enum ZipError: Error { case invalid, tooLarge, unsupported }

    static func read(_ data: Data, maxTotalUncompressed: Int) throws -> [String: Data] {
        let bytes = [UInt8](data)
        guard bytes.count >= 22 else { throw ZipError.invalid }
        // End of central directory: tìm chữ ký từ cuối (comment <= 64KB).
        var eocd: Int?
        let searchStart = max(0, bytes.count - 22 - 65_535)
        var index = bytes.count - 22
        while index >= searchStart {
            if read32(bytes, index) == 0x0605_4b50 { eocd = index; break }
            index -= 1
        }
        guard let eocd else { throw ZipError.invalid }
        let entryCount = Int(read16(bytes, eocd + 10))
        let centralOffset = Int(read32(bytes, eocd + 16))
        guard entryCount <= 512, centralOffset < bytes.count else {
            throw ZipError.tooLarge
        }
        var entries: [String: Data] = [:]
        var totalUncompressed = 0
        var cursor = centralOffset
        for _ in 0..<entryCount {
            guard cursor + 46 <= bytes.count, read32(bytes, cursor) == 0x0201_4b50 else {
                throw ZipError.invalid
            }
            let method = read16(bytes, cursor + 10)
            let compressedSize = Int(read32(bytes, cursor + 20))
            let uncompressedSize = Int(read32(bytes, cursor + 24))
            let nameLength = Int(read16(bytes, cursor + 28))
            let extraLength = Int(read16(bytes, cursor + 30))
            let commentLength = Int(read16(bytes, cursor + 32))
            let localOffset = Int(read32(bytes, cursor + 42))
            guard cursor + 46 + nameLength <= bytes.count else { throw ZipError.invalid }
            let name = String(
                decoding: bytes[(cursor + 46)..<(cursor + 46 + nameLength)], as: UTF8.self)
            cursor += 46 + nameLength + extraLength + commentLength
            // Chỉ giải nén phần XLSX cần; bỏ qua media/nhúng để tiết kiệm.
            guard name.hasPrefix("xl/"), name.hasSuffix(".xml") || name.hasSuffix(".rels")
            else { continue }
            // Zip64 (kích thước 0xFFFFFFFF) không cần cho file khách <=10MB.
            guard compressedSize != 0xFFFF_FFFF, uncompressedSize != 0xFFFF_FFFF else {
                throw ZipError.unsupported
            }
            totalUncompressed += uncompressedSize
            guard totalUncompressed <= maxTotalUncompressed else { throw ZipError.tooLarge }
            guard localOffset + 30 <= bytes.count,
                  read32(bytes, localOffset) == 0x0403_4b50 else { throw ZipError.invalid }
            let localNameLength = Int(read16(bytes, localOffset + 26))
            let localExtraLength = Int(read16(bytes, localOffset + 28))
            let dataStart = localOffset + 30 + localNameLength + localExtraLength
            guard dataStart + compressedSize <= bytes.count else { throw ZipError.invalid }
            let compressed = Array(bytes[dataStart..<(dataStart + compressedSize)])
            let content: [UInt8]
            switch method {
            case 0:
                content = compressed
            case 8:
                content = try SGInflate.decompress(
                    compressed, expectedSize: uncompressedSize,
                    maxSize: maxTotalUncompressed)
            default:
                throw ZipError.unsupported
            }
            guard content.count == uncompressedSize else { throw ZipError.invalid }
            entries[name] = Data(content)
        }
        guard !entries.isEmpty else { throw ZipError.invalid }
        return entries
    }

    private static func read16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func read32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16) | (UInt32(bytes[offset + 3]) << 24)
    }
}

// MARK: - Inflate RFC 1951

enum SGInflate {
    enum InflateError: Error { case invalid, tooLarge }

    private struct BitReader {
        let bytes: [UInt8]
        var position = 0
        var bitBuffer: UInt32 = 0
        var bitCount = 0

        mutating func bits(_ count: Int) throws -> Int {
            while bitCount < count {
                guard position < bytes.count else { throw InflateError.invalid }
                bitBuffer |= UInt32(bytes[position]) << UInt32(bitCount)
                position += 1
                bitCount += 8
            }
            let value = Int(bitBuffer & ((1 << UInt32(count)) - 1))
            bitBuffer >>= UInt32(count)
            bitCount -= count
            return value
        }

        mutating func alignToByte() {
            let drop = bitCount % 8
            bitBuffer >>= UInt32(drop)
            bitCount -= drop
        }
    }

    private struct Huffman {
        /// counts[len] = số mã có độ dài len; symbols xếp theo mã.
        var counts: [Int]
        var symbols: [Int]

        init(lengths: [Int]) throws {
            counts = [Int](repeating: 0, count: 16)
            for length in lengths {
                guard (0...15).contains(length) else { throw InflateError.invalid }
                counts[length] += 1
            }
            counts[0] = 0
            // Kiểm tra mã không vượt quá (over-subscribed).
            var left = 1
            for length in 1...15 {
                left <<= 1
                left -= counts[length]
                guard left >= 0 else { throw InflateError.invalid }
            }
            var offsets = [Int](repeating: 0, count: 16)
            for length in 1..<15 {
                offsets[length + 1] = offsets[length] + counts[length]
            }
            symbols = [Int](repeating: 0, count: lengths.filter { $0 > 0 }.count)
            for (symbol, length) in lengths.enumerated() where length > 0 {
                symbols[offsets[length]] = symbol
                offsets[length] += 1
            }
        }

        func decode(_ reader: inout BitReader) throws -> Int {
            var code = 0
            var first = 0
            var index = 0
            for length in 1...15 {
                code |= try reader.bits(1)
                let count = counts[length]
                if code - first < count {
                    return symbols[index + (code - first)]
                }
                index += count
                first = (first + count) << 1
                code <<= 1
            }
            throw InflateError.invalid
        }
    }

    private static let lengthBase = [
        3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
        35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
    ]
    private static let lengthExtra = [
        0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
        3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
    ]
    private static let distanceBase = [
        1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
        257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
        8193, 12289, 16385, 24577,
    ]
    private static let distanceExtra = [
        0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
        7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
    ]

    static func decompress(_ bytes: [UInt8], expectedSize: Int, maxSize: Int) throws -> [UInt8] {
        var reader = BitReader(bytes: bytes)
        var output: [UInt8] = []
        output.reserveCapacity(min(expectedSize, maxSize))
        while true {
            let isFinal = try reader.bits(1) == 1
            let blockType = try reader.bits(2)
            switch blockType {
            case 0:
                reader.alignToByte()
                let length = try reader.bits(16)
                let complement = try reader.bits(16)
                guard length == (complement ^ 0xFFFF) else { throw InflateError.invalid }
                for _ in 0..<length {
                    output.append(UInt8(try reader.bits(8)))
                    guard output.count <= maxSize else { throw InflateError.tooLarge }
                }
            case 1, 2:
                let literal: Huffman
                let distance: Huffman
                if blockType == 1 {
                    var literalLengths = [Int](repeating: 8, count: 288)
                    for i in 144...255 { literalLengths[i] = 9 }
                    for i in 256...279 { literalLengths[i] = 7 }
                    literal = try Huffman(lengths: literalLengths)
                    distance = try Huffman(lengths: [Int](repeating: 5, count: 30))
                } else {
                    let literalCount = try reader.bits(5) + 257
                    let distanceCount = try reader.bits(5) + 1
                    let codeLengthCount = try reader.bits(4) + 4
                    let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
                    var codeLengths = [Int](repeating: 0, count: 19)
                    for i in 0..<codeLengthCount {
                        codeLengths[order[i]] = try reader.bits(3)
                    }
                    let codeHuffman = try Huffman(lengths: codeLengths)
                    var lengths: [Int] = []
                    while lengths.count < literalCount + distanceCount {
                        let symbol = try codeHuffman.decode(&reader)
                        switch symbol {
                        case 0...15:
                            lengths.append(symbol)
                        case 16:
                            guard let previous = lengths.last else {
                                throw InflateError.invalid
                            }
                            let repeatCount = try reader.bits(2) + 3
                            lengths += Array(repeating: previous, count: repeatCount)
                        case 17:
                            lengths += Array(repeating: 0, count: try reader.bits(3) + 3)
                        case 18:
                            lengths += Array(repeating: 0, count: try reader.bits(7) + 11)
                        default:
                            throw InflateError.invalid
                        }
                    }
                    guard lengths.count == literalCount + distanceCount else {
                        throw InflateError.invalid
                    }
                    literal = try Huffman(lengths: Array(lengths[..<literalCount]))
                    distance = try Huffman(lengths: Array(lengths[literalCount...]))
                }
                while true {
                    let symbol = try literal.decode(&reader)
                    if symbol < 256 {
                        output.append(UInt8(symbol))
                        guard output.count <= maxSize else { throw InflateError.tooLarge }
                    } else if symbol == 256 {
                        break
                    } else {
                        let lengthIndex = symbol - 257
                        guard lengthIndex < lengthBase.count else {
                            throw InflateError.invalid
                        }
                        var length = lengthBase[lengthIndex]
                        if lengthExtra[lengthIndex] > 0 {
                            length += try reader.bits(lengthExtra[lengthIndex])
                        }
                        let distanceSymbol = try distance.decode(&reader)
                        guard distanceSymbol < distanceBase.count else {
                            throw InflateError.invalid
                        }
                        var distanceValue = distanceBase[distanceSymbol]
                        if distanceExtra[distanceSymbol] > 0 {
                            distanceValue += try reader.bits(distanceExtra[distanceSymbol])
                        }
                        guard distanceValue <= output.count else {
                            throw InflateError.invalid
                        }
                        let start = output.count - distanceValue
                        for offset in 0..<length {
                            output.append(output[start + offset])
                            guard output.count <= maxSize else {
                                throw InflateError.tooLarge
                            }
                        }
                    }
                }
            default:
                throw InflateError.invalid
            }
            if isFinal { break }
        }
        return output
    }
}

// MARK: - XML tối thiểu cho XLSX

/// Tokenizer XML chỉ đủ cho XLSX: thẻ mở/đóng/tự đóng, thuộc tính,
/// text, CDATA, thực thể cơ bản. Không DTD/thực thể ngoài (chống XXE).
enum SGXLSXSheetParser {
    struct Element {
        var name: String
        var attributes: [String: String]
        var text: String
        var isClosing: Bool
        var isSelfClosing: Bool
    }

    static func elements(from data: Data) -> [Element] {
        let xml = String(decoding: data, as: UTF8.self)
        var result: [Element] = []
        var index = xml.startIndex
        while index < xml.endIndex {
            guard let open = xml[index...].firstIndex(of: "<") else { break }
            if open > index {
                let text = decodeEntities(String(xml[index..<open]))
                if !text.isEmpty {
                    result.append(Element(
                        name: "#text", attributes: [:], text: text,
                        isClosing: false, isSelfClosing: false))
                }
            }
            // Comment / processing instruction / DOCTYPE: bỏ qua.
            let rest = xml[open...]
            if rest.hasPrefix("<!--") {
                guard let end = rest.range(of: "-->") else { break }
                index = end.upperBound
                continue
            }
            if rest.hasPrefix("<![CDATA[") {
                guard let end = rest.range(of: "]]>") else { break }
                let inner = rest[rest.index(rest.startIndex, offsetBy: 9)..<end.lowerBound]
                result.append(Element(
                    name: "#text", attributes: [:], text: String(inner),
                    isClosing: false, isSelfClosing: false))
                index = end.upperBound
                continue
            }
            guard let close = rest.firstIndex(of: ">") else { break }
            let inside = String(rest[rest.index(after: rest.startIndex)..<close])
            index = xml.index(after: close)
            if inside.hasPrefix("?") || inside.hasPrefix("!") { continue }
            let isClosing = inside.hasPrefix("/")
            let isSelfClosing = inside.hasSuffix("/")
            let body = inside
                .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            let parts = body.split(separator: " ", maxSplits: 1).map(String.init)
            guard let rawName = parts.first, !rawName.isEmpty else { continue }
            let name = rawName.split(separator: ":").last.map(String.init) ?? rawName
            var attributes: [String: String] = [:]
            if parts.count > 1 {
                attributes = parseAttributes(parts[1])
            }
            result.append(Element(
                name: name, attributes: attributes, text: "",
                isClosing: isClosing, isSelfClosing: isSelfClosing))
            if isSelfClosing {
                result.append(Element(
                    name: name, attributes: [:], text: "",
                    isClosing: true, isSelfClosing: false))
            }
        }
        return result
    }

    private static func parseAttributes(_ text: String) -> [String: String] {
        var attributes: [String: String] = [:]
        var rest = Substring(text)
        while let equals = rest.firstIndex(of: "=") {
            let key = rest[..<equals]
                .split(separator: " ").last.map(String.init) ?? ""
            let afterEquals = rest[rest.index(after: equals)...]
                .drop(while: { $0 == " " })
            guard let quote = afterEquals.first, quote == "\"" || quote == "'",
                  let endQuote = afterEquals.dropFirst().firstIndex(of: quote)
            else { break }
            let value = String(afterEquals[afterEquals.index(after: afterEquals.startIndex)..<endQuote])
            let cleanKey = key.split(separator: ":").last.map(String.init) ?? key
            // r:id bị rút thành id; giữ cả khoá gốc để tra quan hệ sheet.
            attributes[key] = decodeEntities(value)
            attributes[cleanKey] = decodeEntities(value)
            rest = afterEquals[afterEquals.index(after: endQuote)...]
        }
        return attributes
    }

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            result += rest[..<amp]
            let tail = rest[amp...]
            guard let semi = tail.firstIndex(of: ";"),
                  tail.distance(from: tail.startIndex, to: semi) <= 10 else {
                result += "&"
                rest = tail.dropFirst()
                continue
            }
            let entity = String(tail[tail.index(after: tail.startIndex)..<semi])
            switch entity {
            case "amp": result += "&"
            case "lt": result += "<"
            case "gt": result += ">"
            case "quot": result += "\""
            case "apos": result += "'"
            default:
                if entity.hasPrefix("#x") || entity.hasPrefix("#X"),
                   let value = UInt32(entity.dropFirst(2), radix: 16),
                   let scalar = Unicode.Scalar(value) {
                    result += String(scalar)
                } else if entity.hasPrefix("#"),
                          let value = UInt32(entity.dropFirst()),
                          let scalar = Unicode.Scalar(value) {
                    result += String(scalar)
                } else {
                    result += "&" + entity + ";"
                }
            }
            rest = tail[tail.index(after: semi)...]
        }
        result += rest
        return result
    }

    static func sharedStrings(from data: Data) -> [String] {
        var strings: [String] = []
        var current: String?
        var inPhonetic = false
        var inText = false
        for element in elements(from: data) {
            switch (element.name, element.isClosing) {
            case ("si", false): current = ""
            case ("si", true):
                strings.append(current ?? "")
                current = nil
            case ("rPh", false): inPhonetic = true
            case ("rPh", true): inPhonetic = false
            case ("t", false): inText = !inPhonetic
            case ("t", true): inText = false
            case ("#text", _) where inText && current != nil:
                current? += element.text
            default: break
            }
        }
        return strings
    }

    static func rows(from data: Data, sharedStrings: [String]) -> [[String]] {
        var rows: [[String]] = []
        var currentRow: [Int: String]?
        var cellColumn = 0
        var cellType = ""
        var cellValue = ""
        var inValue = false
        var inInlineText = false
        var inCell = false

        func finishCell() {
            guard inCell, currentRow != nil else { return }
            var value = cellValue
            if cellType == "s", let sharedIndex = Int(value),
               sharedStrings.indices.contains(sharedIndex) {
                value = sharedStrings[sharedIndex]
            } else if cellType == "b" {
                value = value == "1" ? "TRUE" : "FALSE"
            } else if cellType == "e" {
                value = ""
            } else if cellType.isEmpty || cellType == "n" {
                // Ô số: bỏ phần thập phân .0 để SĐT không thành 901234567.0
                if let number = Double(value), number == number.rounded(),
                   abs(number) < 1e15 {
                    value = String(Int64(number))
                }
            }
            currentRow?[cellColumn] = value
            inCell = false
        }

        for element in elements(from: data) {
            switch (element.name, element.isClosing) {
            case ("row", false):
                currentRow = [:]
                cellColumn = -1
            case ("row", true):
                finishCell()
                if let currentRow {
                    let width = (currentRow.keys.max() ?? -1) + 1
                    rows.append((0..<width).map { currentRow[$0] ?? "" })
                }
                currentRow = nil
            case ("c", false):
                finishCell()
                inCell = true
                cellType = element.attributes["t"] ?? ""
                cellValue = ""
                if let ref = element.attributes["r"] {
                    cellColumn = columnIndex(fromCellReference: ref) ?? (cellColumn + 1)
                } else {
                    cellColumn += 1
                }
            case ("c", true):
                finishCell()
            case ("v", false): inValue = true
            case ("v", true): inValue = false
            case ("t", false): inInlineText = true
            case ("t", true): inInlineText = false
            case ("#text", _) where inCell && (inValue || inInlineText):
                cellValue += element.text
            default: break
            }
        }
        return rows.filter { !$0.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }
    }

    static func columnIndex(fromCellReference ref: String) -> Int? {
        var value = 0
        var seenLetter = false
        for character in ref {
            guard let ascii = character.asciiValue else { break }
            if (65...90).contains(ascii) {
                value = value * 26 + Int(ascii - 64)
                seenLetter = true
            } else if (97...122).contains(ascii) {
                value = value * 26 + Int(ascii - 96)
                seenLetter = true
            } else {
                break
            }
        }
        return seenLetter ? value - 1 : nil
    }

    static func workbookSheetRelationIDs(from data: Data) -> [String] {
        elements(from: data).compactMap { element in
            guard element.name == "sheet", !element.isClosing else { return nil }
            return element.attributes["r:id"] ?? element.attributes["id"]
        }
    }

    static func relationshipTargets(from data: Data) -> [String: String] {
        var targets: [String: String] = [:]
        for element in elements(from: data) where element.name == "Relationship" {
            if let id = element.attributes["Id"], let target = element.attributes["Target"] {
                targets[id] = target
            }
        }
        return targets
    }
}
