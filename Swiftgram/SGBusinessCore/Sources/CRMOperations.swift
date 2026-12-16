import Foundation

/// Kết quả một thao tác CRM: phân biệt lỗi chặn lưu với cảnh báo
/// (đã lưu nhưng một phần phụ chưa chạy, vd chưa cấp quyền thông báo).
public struct SGCRMActionResult: Sendable, Equatable {
    public var message: String?
    public var isError: Bool

    public init(message: String? = nil, isError: Bool = false) {
        self.message = message
        self.isError = isError
    }

    public static let ok = SGCRMActionResult()
    public static func warning(_ message: String) -> SGCRMActionResult {
        SGCRMActionResult(message: message, isError: false)
    }
    public static func failure(_ message: String) -> SGCRMActionResult {
        SGCRMActionResult(message: message, isError: true)
    }
}

/// Tổng kết nhập khách: thêm mới, bỏ qua trùng, lỗi từng dòng.
public struct SGCRMImportSummary: Sendable, Equatable {
    public var added: Int
    public var skippedDuplicates: Int
    public var errors: [String]

    public init(added: Int = 0, skippedDuplicates: Int = 0, errors: [String] = []) {
        self.added = added
        self.skippedDuplicates = skippedDuplicates
        self.errors = errors
    }
}

extension SGCustomer: Identifiable {}

// MARK: - Lịch hẹn / nhắc việc

/// Lịch hẹn chăm sóc gắn với một khách. `remindMinutesBefore` là số phút
/// nhắc trước giờ hẹn; tầng app đặt thông báo local theo mốc này.
public struct SGAppointment: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var customerID: UUID
    public var title: String
    public var note: String
    public var dueAt: Date
    public var remindMinutesBefore: Int
    public var isDone: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(), customerID: UUID, title: String, note: String = "",
        dueAt: Date, remindMinutesBefore: Int = 15, isDone: Bool = false,
        createdAt: Date = Date(), updatedAt: Date? = nil
    ) {
        self.id = id
        self.customerID = customerID
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        self.dueAt = dueAt
        self.remindMinutesBefore = min(7 * 24 * 60, max(0, remindMinutesBefore))
        self.isDone = isDone
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, customerID, title, note, dueAt, remindMinutesBefore
        case isDone, done, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        customerID = try c.decode(UUID.self, forKey: .customerID)
        title = (try c.decodeIfPresent(String.self, forKey: .title) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        note = (try c.decodeIfPresent(String.self, forKey: .note) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        dueAt = try c.decode(Date.self, forKey: .dueAt)
        remindMinutesBefore = min(7 * 24 * 60, max(0,
            try c.decodeIfPresent(Int.self, forKey: .remindMinutesBefore) ?? 15))
        isDone = try c.decodeIfPresent(Bool.self, forKey: .isDone)
            ?? c.decodeIfPresent(Bool.self, forKey: .done) ?? false
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? dueAt
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(customerID, forKey: .customerID)
        try c.encode(title, forKey: .title)
        try c.encode(note, forKey: .note)
        try c.encode(dueAt, forKey: .dueAt)
        try c.encode(remindMinutesBefore, forKey: .remindMinutesBefore)
        try c.encode(isDone, forKey: .isDone)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
    }

    public var remindAt: Date {
        dueAt.addingTimeInterval(-TimeInterval(remindMinutesBefore * 60))
    }

    public func isOverdue(now: Date = Date()) -> Bool {
        !isDone && dueAt < now
    }

    public var validationError: String? {
        title.isEmpty ? "Nhập nội dung lịch hẹn trước khi lưu." : nil
    }
}

// MARK: - Đơn hàng: trạng thái và kiểm tra

public extension SGOrderState {
    /// Trạng thái còn cần xử lý (chưa giao xong, chưa huỷ).
    var isOpen: Bool {
        switch self {
        case .draft, .awaitingPayment, .paid, .shipped: return true
        case .delivered, .cancelled: return false
        }
    }

    /// Đã thu tiền: tính doanh thu và trừ tồn kho.
    var countsAsRevenue: Bool {
        switch self {
        case .paid, .shipped, .delivered: return true
        case .draft, .awaitingPayment, .cancelled: return false
        }
    }

    var title: String {
        switch self {
        case .draft: return "Đang soạn"
        case .awaitingPayment: return "Chờ thanh toán"
        case .paid: return "Đã thanh toán"
        case .shipped: return "Đang giao"
        case .delivered: return "Đã giao"
        case .cancelled: return "Đã huỷ"
        }
    }

    /// Chuyển trạng thái hợp lệ. Đơn đã giao/đã huỷ là trạng thái cuối,
    /// không mở lại để tránh tính doanh thu/tồn kho hai lần.
    func canTransition(to next: SGOrderState) -> Bool {
        if self == next { return true }
        switch (self, next) {
        case (.draft, .awaitingPayment), (.draft, .paid), (.draft, .cancelled),
             (.awaitingPayment, .draft), (.awaitingPayment, .paid),
             (.awaitingPayment, .cancelled),
             (.paid, .shipped), (.paid, .cancelled),
             (.shipped, .delivered):
            return true
        default:
            return false
        }
    }

    /// Chỉ sửa món/tiền khi chưa thu tiền; sau khi đã thanh toán, sửa
    /// tiền sẽ làm lệch doanh thu và mã VietQR đã gửi cho khách.
    var allowsItemEditing: Bool {
        self == .draft || self == .awaitingPayment
    }
}

public extension SGOrder {
    var shortCode: String {
        "DH" + String(id.uuidString.prefix(8)).uppercased()
    }

    /// Lỗi nghiệp vụ chắc chắn phải chặn trước khi lưu.
    var validationError: String? {
        if items.isEmpty { return "Đơn chưa có sản phẩm nào." }
        if items.contains(where: {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            return "Có sản phẩm chưa có tên trong đơn."
        }
        if items.contains(where: { $0.quantity <= 0 }) {
            return "Số lượng mỗi sản phẩm phải từ 1 trở lên."
        }
        if state != .draft, totalVND <= 0 {
            return "Tổng tiền đơn phải lớn hơn 0 trước khi chờ thanh toán."
        }
        return nil
    }
}

// MARK: - Tài khoản nhận VietQR

/// Tài khoản ngân hàng nhận tiền của shop. Chỉ gồm thông tin in trên mã
/// QR thanh toán (không phải mật khẩu/OTP), lưu trên máy.
public struct SGBankAccountConfig: Codable, Sendable, Equatable {
    /// Mã BIN ngân hàng 6 chữ số theo chuẩn VietQR/Napas.
    public var bankBIN: String
    public var accountNumber: String
    public var accountName: String

    public init(bankBIN: String = "", accountNumber: String = "", accountName: String = "") {
        self.bankBIN = Self.normalizedBIN(bankBIN)
        self.accountNumber = Self.normalizedAccountNumber(accountNumber)
        self.accountName = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private enum CodingKeys: String, CodingKey { case bankBIN, accountNumber, accountName }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bankBIN = Self.normalizedBIN(try c.decodeIfPresent(String.self, forKey: .bankBIN) ?? "")
        accountNumber = Self.normalizedAccountNumber(
            try c.decodeIfPresent(String.self, forKey: .accountNumber) ?? "")
        accountName = (try c.decodeIfPresent(String.self, forKey: .accountName) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func normalizedBIN(_ raw: String) -> String {
        raw.filter { $0.isNumber }
    }

    public static func normalizedAccountNumber(_ raw: String) -> String {
        raw.filter { $0.isLetter || $0.isNumber }.uppercased()
    }

    public var isConfigured: Bool { validationError == nil }

    public var validationError: String? {
        if bankBIN.count != 6 || !bankBIN.allSatisfy({ $0.isNumber }) {
            return "Mã ngân hàng (BIN) phải gồm đúng 6 chữ số. Kiểm tra mã BIN của ngân hàng nhận tiền."
        }
        if accountNumber.count < 6 || accountNumber.count > 19 {
            return "Số tài khoản phải từ 6 đến 19 ký tự chữ/số, không có khoảng trắng."
        }
        return nil
    }

    /// Chuỗi VietQR cho một đơn: đúng tổng tiền, nội dung là mã đơn ngắn
    /// để đối soát. Trả nil khi chưa cấu hình đúng thay vì tạo QR hỏng.
    public func vietQRPayload(for order: SGOrder) -> String? {
        guard isConfigured, order.totalVND > 0 else { return nil }
        return SGVietQR.payload(
            bankBIN: bankBIN, accountNumber: accountNumber,
            amountVND: order.totalVND, note: order.shortCode)
    }
}

/// Bản ghi sản phẩm tối thiểu để đồng bộ bảng `products` trong SQLite.
/// Catalog đầy đủ cho AI (lựa chọn, từ khoá, kiến thức) vẫn là
/// `SGShopCatalog` ở SGAIEngine; bản ghi này chỉ giữ phần truy vấn/báo cáo
/// để Storage không phải phụ thuộc ngược vào module AI.
public struct SGCRMProductRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var priceVND: Int
    public var stock: Int?
    public var isActive: Bool

    public init(id: String, name: String, priceVND: Int, stock: Int? = nil, isActive: Bool = true) {
        self.id = id
        self.name = name
        self.priceVND = max(0, priceVND)
        self.stock = stock.map { max(0, $0) }
        self.isActive = isActive
    }
}

// MARK: - Gộp khách

/// Xem trước + kết quả gộp hai hồ sơ khách thành một người.
/// Hồ sơ chính giữ nguyên mã; hồ sơ phụ bị xoá sau khi chuyển hết
/// đơn hàng/lịch hẹn/hội thoại/đồng ý sang hồ sơ chính (tầng lưu trữ).
public struct SGCustomerMergePreview: Sendable, Equatable {
    public var merged: SGCustomer
    public var warnings: [String]
}

public enum SGCustomerMerger {
    private static func stageRank(_ stage: SGCrmStage) -> Int {
        switch stage {
        case .new: return 0
        case .dormant: return 1
        case .potential: return 2
        case .consulting: return 3
        case .closing: return 4
        case .purchased: return 5
        case .vip: return 6
        }
    }

    public static func preview(primary: SGCustomer, secondary: SGCustomer) -> SGCustomerMergePreview {
        var warnings: [String] = []
        var merged = primary

        let primaryName = primary.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let secondaryName = secondary.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        merged.displayName = primaryName.isEmpty ? secondaryName : primaryName
        if !primaryName.isEmpty, !secondaryName.isEmpty,
           primaryName.lowercased() != secondaryName.lowercased() {
            warnings.append("Hai hồ sơ khác tên: giữ tên hồ sơ chính “\(primaryName)”.")
        }

        let primaryPhone = primary.phone.map(SGImportExport.normalizePhone) ?? ""
        let secondaryPhone = secondary.phone.map(SGImportExport.normalizePhone) ?? ""
        merged.phone = primaryPhone.isEmpty
            ? (secondaryPhone.isEmpty ? nil : secondaryPhone) : primaryPhone
        if !primaryPhone.isEmpty, !secondaryPhone.isEmpty, primaryPhone != secondaryPhone {
            warnings.append("Hai hồ sơ khác số điện thoại: giữ số hồ sơ chính \(primaryPhone), số \(secondaryPhone) sẽ không còn trong hồ sơ gộp.")
        }

        if stageRank(secondary.stage) > stageRank(primary.stage) {
            merged.stage = secondary.stage
        }
        merged.score = max(primary.score, secondary.score)

        var seenTags = Set<String>()
        merged.tags = (primary.tags + secondary.tags).filter { tag in
            let key = tag.trimmingCharacters(in: .whitespaces).lowercased()
            return !key.isEmpty && seenTags.insert(key).inserted
        }

        // Cùng một nick mà hai mã người dùng khác nhau: vẫn giữ cả hai
        // danh tính nhưng cảnh báo để người dùng kiểm tra có gộp nhầm người.
        let primaryByAccount = Dictionary(
            primary.identities.map { ($0.account, $0.remoteUserID) },
            uniquingKeysWith: { first, _ in first })
        for identity in secondary.identities {
            if let existing = primaryByAccount[identity.account],
               existing != identity.remoteUserID {
                warnings.append("Cùng một nick gửi nhưng hai tài khoản khách khác nhau. Kiểm tra kỹ đây có phải cùng một người không.")
                break
            }
        }
        merged.identities = SGCustomer.deduped(primary.identities + secondary.identities)

        // Từ chối nhận tin thắng mọi đồng ý: một trong hai hồ sơ đã
        // opt-out thì hồ sơ gộp cũng opt-out.
        merged.optedOut = primary.optedOut || secondary.optedOut
        if merged.optedOut, !(primary.optedOut && secondary.optedOut) {
            warnings.append("Một hồ sơ đã từ chối nhận tin nên hồ sơ gộp cũng bị chặn gửi chiến dịch.")
        }

        let followUps = [primary.nextFollowUpAt, secondary.nextFollowUpAt].compactMap { $0 }
        merged.nextFollowUpAt = followUps.min()
        return SGCustomerMergePreview(merged: merged, warnings: warnings)
    }
}

// MARK: - Nhập khách từ TXT

public extension SGImportExport {
    /// Nhập danh sách khách từ file TXT. Mỗi dòng một khách, nhận các dạng:
    /// - `Tên | 0901234567 | nhãn1; nhãn2`
    /// - `Tên - 0901234567`, `Tên, 0901234567`, `Tên<TAB>0901234567`
    /// - `Tên 0901234567` (số điện thoại ở cuối dòng)
    /// - Chỉ số điện thoại (tên hiển thị tạm là chính số đó)
    /// Dòng bắt đầu bằng `#` là ghi chú; dòng tiêu đề name/phone bị bỏ qua.
    /// Trùng số điện thoại (sau chuẩn hoá +84/0084) bị báo lỗi từng dòng.
    static func parseTXT(_ text: String) -> ImportResult {
        var result = ImportResult(customers: [], errors: [])
        guard text.utf8.count <= maxImportBytes else {
            result.errors.append("File vượt quá 10 MB")
            return result
        }
        let cleaned = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        var seenPhones = Set<String>()
        for (offset, rawLine) in cleaned.components(separatedBy: .newlines).enumerated() {
            let lineNumber = offset + 1
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let lower = line.lowercased()
            if ["name", "ten", "tên"].contains(lower)
                || (lower.contains("name") && lower.contains("phone"))
                || (lower.contains("tên") && lower.contains("số điện thoại")) {
                continue
            }

            var name = ""
            var phoneRaw: String?
            var tags: [String] = []

            let separators: [Character] = ["|", "\t", ";"]
            if let separator = separators.first(where: { line.contains($0) }) {
                let parts = line.split(separator: separator, omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                name = parts.first ?? ""
                for part in parts.dropFirst() {
                    if phoneRaw == nil, looksLikePhone(part) {
                        phoneRaw = part
                    } else if phoneRaw == nil, Self.isShortPhoneAttempt(part) {
                        // Cột toàn số nhưng quá ngắn (vd "123"): người
                        // dùng định nhập SĐT, báo lỗi thay vì lặng lẽ
                        // biến thành nhãn và thêm khách không số.
                        phoneRaw = part
                    } else if !part.isEmpty {
                        tags += part.split(separator: ",")
                            .map { $0.trimmingCharacters(in: .whitespaces) }
                            .filter { !$0.isEmpty }
                    }
                }
                // Dạng "0901234567 | Tên": cột đầu là số, cột sau là tên.
                if looksLikePhone(name), let other = parts.dropFirst().first(where: {
                    !$0.isEmpty && !looksLikePhone($0)
                }) {
                    phoneRaw = name
                    name = other
                    tags.removeAll { $0 == other }
                }
            } else if let dashRange = line.range(of: " - ") {
                name = String(line[..<dashRange.lowerBound])
                    .trimmingCharacters(in: .whitespaces)
                let rest = String(line[dashRange.upperBound...])
                    .trimmingCharacters(in: .whitespaces)
                if looksLikePhone(rest) { phoneRaw = rest } else { name = line }
            } else if let comma = line.firstIndex(of: ",") {
                let head = String(line[..<comma]).trimmingCharacters(in: .whitespaces)
                let tail = String(line[line.index(after: comma)...])
                    .trimmingCharacters(in: .whitespaces)
                if looksLikePhone(tail) {
                    name = head
                    phoneRaw = tail
                } else if looksLikePhone(head) {
                    name = tail
                    phoneRaw = head
                } else {
                    name = line
                }
            } else if looksLikePhone(line) {
                phoneRaw = line
                name = normalizePhone(line)
            } else if let trailing = trailingPhone(in: line) {
                name = trailing.name
                phoneRaw = trailing.phone
            } else {
                name = line
            }

            name = unescapeFormula(name.trimmingCharacters(in: .whitespaces))
            if name.isEmpty {
                result.errors.append("Dòng \(lineNumber): thiếu tên khách")
                continue
            }
            var phone: String?
            if let phoneRaw {
                let normalized = normalizePhone(phoneRaw)
                if normalized.count < 9 {
                    result.errors.append("Dòng \(lineNumber): số điện thoại chưa đúng (\(phoneRaw))")
                    continue
                }
                if seenPhones.contains(normalized) {
                    result.errors.append("Dòng \(lineNumber): trùng số điện thoại \(normalized)")
                    continue
                }
                seenPhones.insert(normalized)
                phone = normalized
            }
            result.customers.append(SGCustomer(displayName: name, phone: phone, tags: tags))
        }
        return result
    }

    /// Chuỗi trông như số điện thoại Việt Nam: chỉ gồm số, +, khoảng trắng,
    /// dấu chấm/gạch, và có từ 9 chữ số trở lên.
    static func looksLikePhone(_ raw: String) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return false }
        let digits = value.filter { $0.isNumber }
        guard digits.count >= 9, digits.count <= 15 else { return false }
        return value.allSatisfy { $0.isNumber || "+ .-()".contains($0) }
    }

    /// Chuỗi chỉ gồm ký tự số điện thoại nhưng chưa đủ 9 chữ số.
    static func isShortPhoneAttempt(_ raw: String) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespaces)
        let digits = value.filter { $0.isNumber }
        guard digits.count >= 3, digits.count < 9 else { return false }
        return value.allSatisfy { $0.isNumber || "+ .-()".contains($0) }
    }

    /// Tách số điện thoại ở cuối dòng dạng "Tên khách 0901 234 567".
    static func trailingPhone(in line: String) -> (name: String, phone: String)? {
        let words = line.split(separator: " ").map(String.init)
        guard words.count >= 2 else { return nil }
        // Thử ghép tối đa 4 từ cuối (số viết cách nhau từng nhóm).
        for count in stride(from: min(4, words.count - 1), through: 1, by: -1) {
            let candidate = words.suffix(count).joined(separator: " ")
            if looksLikePhone(candidate) {
                let name = words.dropLast(count).joined(separator: " ")
                    .trimmingCharacters(in: CharacterSet(charactersIn: " -–,"))
                if !name.isEmpty {
                    return (name, candidate)
                }
            }
        }
        return nil
    }
}
