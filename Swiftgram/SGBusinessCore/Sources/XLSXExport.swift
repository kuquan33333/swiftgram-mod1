import Foundation

/// Ô bảng tính khi xuất XLSX. Số giữ dạng số để Excel cộng/lọc được;
/// chữ giữ nguyên (số điện thoại không mất số 0 đầu, tên bắt đầu bằng
/// "=" không thành công thức vì ô là inlineStr, không phải formula).
public enum SGXLSXCell: Equatable, Sendable {
    case text(String)
    case number(Int)
}

/// Xuất XLSX thuần Swift, không thư viện ngoài: ZIP không nén (stored)
/// + XML theo chuẩn Office Open XML tối thiểu một trang tính. File mở
/// được bằng Excel/Google Sheets/LibreOffice và nhập lại được bằng
/// `parseXLSX`. Không nén nên file lớn hơn bản Excel nén, nhưng danh
/// sách khách/báo cáo vài nghìn dòng vẫn chỉ vài trăm KB.
public extension SGImportExport {
    /// Xuất khách hàng dạng .xlsx: cùng cột với `exportCSV`, điểm là ô
    /// số, còn lại là chữ để giữ số điện thoại nguyên dạng.
    static func exportCustomersXLSX(customers: [SGCustomer]) -> Data {
        var rows: [[SGXLSXCell]] = [[
            .text("name"), .text("phone"), .text("stage"),
            .text("score"), .text("tags"), .text("opted_out"),
        ]]
        for customer in customers {
            rows.append([
                .text(customer.displayName),
                .text(customer.phone ?? ""),
                .text(customer.stage.rawValue),
                .number(customer.score),
                .text(customer.tags.joined(separator: ";")),
                .number(customer.optedOut ? 1 : 0),
            ])
        }
        return exportXLSX(sheetName: "Khách hàng", rows: rows)
    }

    /// CSV tương thích Excel bản Việt Nam: BOM UTF-8 để Excel đọc đúng
    /// dấu tiếng Việt, xuống dòng CRLF. Nội dung như `exportCSV`.
    static func exportExcelCSV(customers: [SGCustomer]) -> String {
        "\u{FEFF}" + exportCSV(customers: customers)
            .replacingOccurrences(of: "\n", with: "\r\n")
    }

    /// Dựng file .xlsx một trang tính từ các dòng ô. Dòng đầu được đóng
    /// băng và bật bộ lọc như bảng Excel thông thường.
    static func exportXLSX(sheetName: String, rows: [[SGXLSXCell]]) -> Data {
        let name = sanitizedSheetName(sheetName)
        let sheetXML = worksheetXML(rows: rows)
        let entries: [(path: String, content: String)] = [
            ("[Content_Types].xml", """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/></Types>
            """),
            ("_rels/.rels", """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
            """),
            ("xl/workbook.xml", """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="\(escapeXML(name))" sheetId="1" r:id="rId1"/></sheets></workbook>
            """),
            ("xl/_rels/workbook.xml.rels", """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/></Relationships>
            """),
            ("xl/worksheets/sheet1.xml", sheetXML),
        ]
        return SGZipWriter.archive(entries: entries.map {
            (path: $0.path, data: Data($0.content.utf8))
        })
    }

    private static func worksheetXML(rows: [[SGXLSXCell]]) -> String {
        let columnCount = rows.map(\.count).max() ?? 0
        let lastCell = columnCount > 0 && !rows.isEmpty
            ? "\(columnName(columnCount - 1))\(rows.count)" : "A1"
        var xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><dimension ref="A1:\(lastCell)"/><sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/><selection pane="bottomLeft" activeCell="A2" sqref="A2"/></sheetView></sheetViews><sheetData>
        """
        for (rowIndex, row) in rows.enumerated() {
            xml += "<row r=\"\(rowIndex + 1)\">"
            for (columnIndex, cell) in row.enumerated() {
                let ref = "\(columnName(columnIndex))\(rowIndex + 1)"
                switch cell {
                case .number(let value):
                    xml += "<c r=\"\(ref)\"><v>\(value)</v></c>"
                case .text(let value):
                    if value.isEmpty { continue }
                    let preserve = value.first?.isWhitespace == true
                        || value.last?.isWhitespace == true
                    let space = preserve ? " xml:space=\"preserve\"" : ""
                    xml += "<c r=\"\(ref)\" t=\"inlineStr\"><is><t\(space)>\(escapeXML(value))</t></is></c>"
                }
            }
            xml += "</row>"
        }
        xml += "</sheetData>"
        if columnCount > 0, rows.count > 1 {
            xml += "<autoFilter ref=\"A1:\(lastCell)\"/>"
        }
        xml += "</worksheet>"
        return xml
    }

    /// Tên trang tính Excel: tối đa 31 ký tự, không chứa []:*?/\
    static func sanitizedSheetName(_ raw: String) -> String {
        let cleaned = raw
            .filter { !"[]:*?/\\".contains($0) }
            .trimmingCharacters(in: .whitespaces)
        let name = cleaned.isEmpty ? "Sheet1" : cleaned
        return String(name.prefix(31))
    }

    static func columnName(_ index: Int) -> String {
        var value = index + 1
        var name = ""
        while value > 0 {
            let remainder = (value - 1) % 26
            name = String(UnicodeScalar(UInt8(65 + remainder))) + name
            value = (value - 1) / 26
        }
        return name
    }

    /// Thoát XML và bỏ ký tự điều khiển Excel không nhận (giữ tab,
    /// xuống dòng) để tên khách lạ không làm hỏng file.
    static func escapeXML(_ value: String) -> String {
        var result = ""
        result.reserveCapacity(value.count)
        for scalar in value.unicodeScalars {
            switch scalar {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&apos;"
            default:
                if scalar.value >= 0x20 || scalar == "\t" || scalar == "\n" || scalar == "\r" {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result
    }
}

// MARK: - ZIP tối thiểu (chỉ ghi, không nén)

enum SGZipWriter {
    static func archive(entries: [(path: String, data: Data)]) -> Data {
        var archive = Data()
        var central = Data()
        // Mốc DOS cố định 1980-01-01: file xuất xác định, không lộ giờ máy.
        let dosTime: UInt16 = 0
        let dosDate: UInt16 = 0x0021
        for entry in entries {
            let name = Data(entry.path.utf8)
            let crc = crc32(entry.data)
            let localOffset = archive.count
            append32(&archive, 0x0403_4b50)
            append16(&archive, 20) // version needed
            append16(&archive, 0x0800) // cờ UTF-8 cho tên file
            append16(&archive, 0) // stored
            append16(&archive, dosTime)
            append16(&archive, dosDate)
            append32(&archive, crc)
            append32(&archive, UInt32(entry.data.count))
            append32(&archive, UInt32(entry.data.count))
            append16(&archive, UInt16(name.count))
            append16(&archive, 0) // extra
            archive.append(name)
            archive.append(entry.data)

            append32(&central, 0x0201_4b50)
            append16(&central, 20) // version made by
            append16(&central, 20) // version needed
            append16(&central, 0x0800)
            append16(&central, 0)
            append16(&central, dosTime)
            append16(&central, dosDate)
            append32(&central, crc)
            append32(&central, UInt32(entry.data.count))
            append32(&central, UInt32(entry.data.count))
            append16(&central, UInt16(name.count))
            append16(&central, 0) // extra
            append16(&central, 0) // comment
            append16(&central, 0) // disk
            append16(&central, 0) // internal attrs
            append32(&central, 0) // external attrs
            append32(&central, UInt32(localOffset))
            central.append(name)
        }
        let centralOffset = archive.count
        archive.append(central)
        append32(&archive, 0x0605_4b50)
        append16(&archive, 0)
        append16(&archive, 0)
        append16(&archive, UInt16(entries.count))
        append16(&archive, UInt16(entries.count))
        append32(&archive, UInt32(central.count))
        append32(&archive, UInt32(centralOffset))
        append16(&archive, 0)
        return archive
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static func append16(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(value & 0xff))
        data.append(UInt8((value >> 8) & 0xff))
    }

    private static func append32(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(value & 0xff))
        data.append(UInt8((value >> 8) & 0xff))
        data.append(UInt8((value >> 16) & 0xff))
        data.append(UInt8((value >> 24) & 0xff))
    }
}
