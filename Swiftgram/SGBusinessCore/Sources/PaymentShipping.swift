import Foundation

// MARK: - Đối soát thanh toán & vận chuyển / mã vận đơn
//
// Phạm vi khả thi trên máy, không giả lập kết nối ngân hàng/hãng vận
// chuyển: người bán ghi lại khoản tiền thật đã thấy vào tài khoản/tiền
// mặt/COD (kèm mã giao dịch + nội dung chuyển khoản), hệ thống gợi ý
// đơn khớp theo mã đơn ngắn (DH…) và số tiền còn thiếu, chỉ gán khi
// người dùng xác nhận — mơ hồ thì không tự gán. Vận đơn ghi hãng, mã
// vận đơn, trạng thái giao và tiền COD để theo dõi/đối soát; trạng
// thái hãng vận chuyển không tự cập nhật vì chưa có API hãng nào nối.

public enum SGPaymentMethod: String, Codable, Sendable, CaseIterable {
    case bankTransfer, vietQR, cash, cod, eWallet, other

    public var title: String {
        switch self {
        case .bankTransfer: return "Chuyển khoản"
        case .vietQR: return "VietQR"
        case .cash: return "Tiền mặt"
        case .cod: return "COD (thu khi giao)"
        case .eWallet: return "Ví điện tử"
        case .other: return "Khác"
        }
    }
}

public enum SGPaymentDirection: String, Codable, Sendable, CaseIterable {
    /// Tiền khách trả vào shop.
    case received
    /// Shop hoàn tiền lại cho khách.
    case refund

    public var title: String {
        switch self {
        case .received: return "Đã nhận tiền"
        case .refund: return "Hoàn tiền cho khách"
        }
    }
}

/// Một khoản tiền thật đã ghi nhận. `orderID` nil nghĩa là khoản tiền
/// đã vào nhưng chưa đối soát được với đơn nào (hộp chờ đối soát).
public struct SGPaymentRecord: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var orderID: UUID?
    public var amountVND: Int
    public var method: SGPaymentMethod
    public var direction: SGPaymentDirection
    /// Mã giao dịch ngân hàng / nội dung chuyển khoản khách ghi.
    /// Đây là khoá chống ghi trùng và để tìm mã đơn DH… trong đó.
    public var reference: String
    public var note: String
    public var receivedAt: Date
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(), orderID: UUID? = nil, amountVND: Int,
        method: SGPaymentMethod = .bankTransfer,
        direction: SGPaymentDirection = .received,
        reference: String = "", note: String = "",
        receivedAt: Date = Date(), createdAt: Date = Date(),
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.orderID = orderID
        self.amountVND = max(0, amountVND)
        self.method = method
        self.direction = direction
        self.reference = Self.cleaned(reference, limit: 128)
        self.note = Self.cleaned(note, limit: 500)
        self.receivedAt = receivedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, orderID, amountVND, method, direction, reference, note
        case receivedAt, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        orderID = try c.decodeIfPresent(UUID.self, forKey: .orderID)
        amountVND = max(0, try c.decodeIfPresent(Int.self, forKey: .amountVND) ?? 0)
        // Giá trị lạ từ bản mới hơn không làm hỏng cả bản ghi tiền.
        method = SGPaymentMethod(
            rawValue: try c.decodeIfPresent(String.self, forKey: .method) ?? ""
        ) ?? .other
        direction = SGPaymentDirection(
            rawValue: try c.decodeIfPresent(String.self, forKey: .direction) ?? ""
        ) ?? .received
        reference = Self.cleaned(
            try c.decodeIfPresent(String.self, forKey: .reference) ?? "", limit: 128)
        note = Self.cleaned(
            try c.decodeIfPresent(String.self, forKey: .note) ?? "", limit: 500)
        receivedAt = try c.decodeIfPresent(Date.self, forKey: .receivedAt) ?? Date()
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? receivedAt
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }

    private static func cleaned(_ raw: String, limit: Int) -> String {
        String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
    }

    /// Khoá so trùng mã giao dịch: chỉ chữ/số viết hoa, bỏ dấu cách,
    /// gạch, chấm — "FT 123-456" và "ft123456" là cùng một giao dịch.
    public var referenceKey: String {
        reference.uppercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Chỉ coi là trùng khi mã đủ dài; mã ngắn kiểu "1" trùng nhau là
    /// chuyện thường, chặn sẽ làm người dùng không ghi được tiền thật.
    public func isDuplicate(of other: SGPaymentRecord) -> Bool {
        id != other.id
            && referenceKey.count >= 4
            && referenceKey == other.referenceKey
            && amountVND == other.amountVND
            && direction == other.direction
    }

    public var validationError: String? {
        if amountVND <= 0 {
            return "Số tiền phải lớn hơn 0. Hoàn tiền thì chọn loại “Hoàn tiền cho khách”, không nhập số âm."
        }
        return nil
    }

    /// Số tiền có dấu theo chiều tiền: nhận +, hoàn −.
    public var signedAmountVND: Int {
        direction == .received ? amountVND : -amountVND
    }
}

// MARK: - Vận chuyển

public enum SGCarrier: String, Codable, Sendable, CaseIterable {
    case ghn, ghtk, viettelPost, vnPost, jtExpress, spx, ninjaVan
    case bestExpress, grabExpress, ahamove, selfDelivery, other

    public var title: String {
        switch self {
        case .ghn: return "GHN (Giao Hàng Nhanh)"
        case .ghtk: return "GHTK (Giao Hàng Tiết Kiệm)"
        case .viettelPost: return "Viettel Post"
        case .vnPost: return "VNPost (Bưu điện)"
        case .jtExpress: return "J&T Express"
        case .spx: return "SPX Express"
        case .ninjaVan: return "Ninja Van"
        case .bestExpress: return "BEST Express"
        case .grabExpress: return "GrabExpress"
        case .ahamove: return "Ahamove"
        case .selfDelivery: return "Shop tự giao"
        case .other: return "Hãng khác"
        }
    }
}

public enum SGShipmentStatus: String, Codable, Sendable, CaseIterable {
    case preparing, handedOver, inTransit, outForDelivery
    case delivered, deliveryFailed, returned, cancelled

    public var title: String {
        switch self {
        case .preparing: return "Đang đóng gói"
        case .handedOver: return "Đã bàn giao hãng"
        case .inTransit: return "Đang vận chuyển"
        case .outForDelivery: return "Đang giao cho khách"
        case .delivered: return "Đã giao thành công"
        case .deliveryFailed: return "Giao không thành công"
        case .returned: return "Đã hoàn về shop"
        case .cancelled: return "Đã huỷ vận đơn"
        }
    }

    /// Kiện còn đang đi, cần theo dõi.
    public var isActive: Bool {
        switch self {
        case .handedOver, .inTransit, .outForDelivery, .deliveryFailed:
            return true
        case .preparing, .delivered, .returned, .cancelled:
            return false
        }
    }

    public var isTerminal: Bool {
        self == .returned || self == .cancelled
    }

    /// Chuyển trạng thái vận đơn hợp lệ. Đã giao vẫn chuyển sang hoàn
    /// về được (khách trả hàng); đã hoàn/đã huỷ là cuối, tạo vận đơn
    /// mới nếu gửi lại để không mất lịch sử kiện cũ.
    public func canTransition(to next: SGShipmentStatus) -> Bool {
        if self == next { return true }
        switch (self, next) {
        case (.preparing, .handedOver), (.preparing, .cancelled),
             (.handedOver, .inTransit), (.handedOver, .outForDelivery),
             (.handedOver, .delivered), (.handedOver, .deliveryFailed),
             (.handedOver, .returned),
             (.inTransit, .outForDelivery), (.inTransit, .delivered),
             (.inTransit, .deliveryFailed), (.inTransit, .returned),
             (.outForDelivery, .delivered), (.outForDelivery, .deliveryFailed),
             (.outForDelivery, .returned),
             (.deliveryFailed, .outForDelivery), (.deliveryFailed, .inTransit),
             (.deliveryFailed, .returned),
             (.delivered, .returned):
            return true
        default:
            return false
        }
    }
}

/// Một kiện hàng/vận đơn của một đơn. Một đơn có thể có nhiều kiện
/// (gửi lại, tách kiện); mỗi kiện một mã vận đơn riêng.
public struct SGShipment: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var orderID: UUID
    public var carrier: SGCarrier
    /// Tên hãng nhập tay, chỉ dùng khi `carrier == .other`.
    public var carrierName: String
    public var trackingCode: String
    public var status: SGShipmentStatus
    /// Tiền thu hộ COD của kiện này (0 nếu khách đã trả trước).
    public var codAmountVND: Int
    /// Phí thật trả hãng vận chuyển (khác phí giao đã thu của khách
    /// trong đơn) để biết lãi/lỗ phí ship.
    public var carrierFeeVND: Int
    public var shippedAt: Date?
    public var deliveredAt: Date?
    public var note: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(), orderID: UUID, carrier: SGCarrier = .ghn,
        carrierName: String = "", trackingCode: String = "",
        status: SGShipmentStatus = .preparing, codAmountVND: Int = 0,
        carrierFeeVND: Int = 0, shippedAt: Date? = nil,
        deliveredAt: Date? = nil, note: String = "",
        createdAt: Date = Date(), updatedAt: Date? = nil
    ) {
        self.id = id
        self.orderID = orderID
        self.carrier = carrier
        self.carrierName = String(
            carrierName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        self.trackingCode = Self.normalizedTrackingCode(trackingCode)
        self.status = status
        self.codAmountVND = max(0, codAmountVND)
        self.carrierFeeVND = max(0, carrierFeeVND)
        self.shippedAt = shippedAt
        self.deliveredAt = deliveredAt
        self.note = String(
            note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, orderID, carrier, carrierName, trackingCode, status
        case codAmountVND, carrierFeeVND, shippedAt, deliveredAt, note
        case createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        orderID = try c.decode(UUID.self, forKey: .orderID)
        carrier = SGCarrier(
            rawValue: try c.decodeIfPresent(String.self, forKey: .carrier) ?? ""
        ) ?? .other
        carrierName = String(
            (try c.decodeIfPresent(String.self, forKey: .carrierName) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        trackingCode = Self.normalizedTrackingCode(
            try c.decodeIfPresent(String.self, forKey: .trackingCode) ?? "")
        status = SGShipmentStatus(
            rawValue: try c.decodeIfPresent(String.self, forKey: .status) ?? ""
        ) ?? .preparing
        codAmountVND = max(0, try c.decodeIfPresent(Int.self, forKey: .codAmountVND) ?? 0)
        carrierFeeVND = max(0, try c.decodeIfPresent(Int.self, forKey: .carrierFeeVND) ?? 0)
        shippedAt = try c.decodeIfPresent(Date.self, forKey: .shippedAt)
        deliveredAt = try c.decodeIfPresent(Date.self, forKey: .deliveredAt)
        note = String(
            (try c.decodeIfPresent(String.self, forKey: .note) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }

    /// Mã vận đơn chuẩn hoá: bỏ khoảng trắng, viết hoa. Giữ dấu gạch
    /// vì một số hãng in mã có gạch và khách tra cứu nguyên văn.
    public static func normalizedTrackingCode(_ raw: String) -> String {
        String(raw.uppercased().filter { !$0.isWhitespace }.prefix(64))
    }

    public var carrierTitle: String {
        if carrier == .other, !carrierName.isEmpty { return carrierName }
        return carrier.title
    }

    public var validationError: String? {
        if carrier == .other, carrierName.isEmpty {
            return "Nhập tên hãng vận chuyển, hoặc chọn hãng trong danh sách."
        }
        if status != .preparing, status != .cancelled, trackingCode.isEmpty {
            return "Kiện đã bàn giao/giao hàng cần có mã vận đơn để tra cứu và đối soát COD."
        }
        if !trackingCode.isEmpty,
           trackingCode.count < 4
            || !trackingCode.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) {
            return "Mã vận đơn chỉ gồm chữ, số và dấu gạch, dài từ 4 ký tự. Kiểm tra lại mã hãng cấp."
        }
        return nil
    }
}

// MARK: - Đối soát một đơn

public enum SGOrderPaymentStatus: String, Sendable {
    case unpaid, partial, paid, overpaid, paidWithoutRecord
    case refundDue, overRefunded, cancelled

    public var title: String {
        switch self {
        case .unpaid: return "Chưa nhận tiền"
        case .partial: return "Đã nhận một phần"
        case .paid: return "Đã đối soát đủ"
        case .overpaid: return "Khách trả thừa"
        case .paidWithoutRecord: return "Đã ghi thanh toán, chưa có bản ghi tiền"
        case .refundDue: return "Đơn huỷ, cần hoàn tiền"
        case .overRefunded: return "Hoàn tiền nhiều hơn đã nhận"
        case .cancelled: return "Đơn đã huỷ"
        }
    }

    /// Có lệch cần người bán xử lý, không tự sửa.
    public var needsAttention: Bool {
        switch self {
        case .overpaid, .paidWithoutRecord, .refundDue, .overRefunded:
            return true
        case .unpaid, .partial, .paid, .cancelled:
            return false
        }
    }
}

public struct SGOrderPaymentSummary: Sendable, Equatable {
    public var orderID: UUID
    public var totalVND: Int
    public var receivedVND: Int
    public var refundedVND: Int
    /// Nhận trừ hoàn: số tiền shop đang giữ của đơn này.
    public var netVND: Int
    public var remainingVND: Int
    public var overpaidVND: Int
    public var status: SGOrderPaymentStatus
    public var paymentCount: Int
}

public struct SGReconciliationReport: Sendable, Equatable {
    /// Tổng còn phải thu của đơn chưa huỷ (chưa thu + thu một phần).
    public var outstandingVND: Int = 0
    public var outstandingOrderCount: Int = 0
    public var partialOrderCount: Int = 0
    public var overpaidVND: Int = 0
    public var refundDueVND: Int = 0
    /// Đơn đã ghi đã thanh toán nhưng không có bản ghi tiền nào
    /// (đơn cũ trước tính năng này, hoặc bấm tay): cần bổ sung bản ghi.
    public var paidWithoutRecordCount: Int = 0
    /// Tiền đã vào nhưng chưa gán đơn.
    public var unassignedCount: Int = 0
    public var unassignedVND: Int = 0
    /// Nhóm bản ghi trùng mã giao dịch + số tiền (nghi ghi hai lần).
    public var duplicateGroupCount: Int = 0
    /// COD kiện đã giao mà chưa ghi nhận thu COD đủ.
    public var codOutstandingVND: Int = 0
    /// COD kiện đang trên đường giao.
    public var codInTransitVND: Int = 0
    public var activeShipmentCount: Int = 0
    public var deliveryFailedCount: Int = 0
    /// Tổng phí thật đã trả hãng vận chuyển (kiện chưa huỷ).
    public var carrierFeeTotalVND: Int = 0

    public var issueCount: Int {
        unassignedCount + duplicateGroupCount + paidWithoutRecordCount
            + deliveryFailedCount
            + (overpaidVND > 0 ? 1 : 0) + (refundDueVND > 0 ? 1 : 0)
    }
}

public enum SGReconciler {
    static func cappedAdd(_ lhs: Int, _ rhs: Int) -> Int {
        let result = lhs.addingReportingOverflow(rhs)
        if result.overflow { return rhs >= 0 ? Int.max : Int.min }
        return result.partialValue
    }

    public static func summary(
        order: SGOrder, payments: [SGPaymentRecord]
    ) -> SGOrderPaymentSummary {
        let own = payments.filter { $0.orderID == order.id }
        var received = 0
        var refunded = 0
        for payment in own {
            if payment.direction == .received {
                received = cappedAdd(received, payment.amountVND)
            } else {
                refunded = cappedAdd(refunded, payment.amountVND)
            }
        }
        let net = received - refunded
        let total = order.totalVND
        let status: SGOrderPaymentStatus
        if order.state == .cancelled {
            status = net > 0 ? .refundDue : (net < 0 ? .overRefunded : .cancelled)
        } else if net < 0 {
            status = .overRefunded
        } else if own.isEmpty, order.state.countsAsRevenue {
            status = .paidWithoutRecord
        } else if net == 0 {
            status = .unpaid
        } else if net < total {
            status = .partial
        } else if net == total {
            status = .paid
        } else {
            status = .overpaid
        }
        return SGOrderPaymentSummary(
            orderID: order.id, totalVND: total, receivedVND: received,
            refundedVND: refunded, netVND: net,
            remainingVND: order.state == .cancelled || net >= total
                ? 0 : cappedAdd(total, -net),
            overpaidVND: order.state == .cancelled ? 0 : max(0, net - total),
            status: status, paymentCount: own.count)
    }

    public static func report(
        orders: [SGOrder], payments: [SGPaymentRecord],
        shipments: [SGShipment]
    ) -> SGReconciliationReport {
        var report = SGReconciliationReport()
        let orderIDs = Set(orders.map(\.id))
        for order in orders {
            let summary = summary(order: order, payments: payments)
            switch summary.status {
            case .unpaid, .partial:
                if order.state != .draft {
                    report.outstandingVND = cappedAdd(
                        report.outstandingVND, summary.remainingVND)
                    report.outstandingOrderCount += 1
                    if summary.status == .partial {
                        report.partialOrderCount += 1
                    }
                }
            case .overpaid:
                report.overpaidVND = cappedAdd(report.overpaidVND, summary.overpaidVND)
            case .refundDue:
                report.refundDueVND = cappedAdd(report.refundDueVND, summary.netVND)
            case .paidWithoutRecord:
                report.paidWithoutRecordCount += 1
            case .paid, .overRefunded, .cancelled:
                break
            }
        }
        for payment in payments where payment.orderID == nil
            || !orderIDs.contains(payment.orderID!) {
            // Bản ghi trỏ tới đơn không còn tồn tại cũng là chưa đối soát.
            report.unassignedCount += 1
            report.unassignedVND = cappedAdd(
                report.unassignedVND, payment.signedAmountVND)
        }
        report.duplicateGroupCount = duplicateGroups(payments: payments).count

        // COD đối soát theo từng đơn: tổng COD kiện đã giao trừ tiền
        // COD đã ghi nhận cho đơn đó. Kiện hoàn/huỷ không còn nợ COD.
        var codDueByOrder: [UUID: Int] = [:]
        for shipment in shipments {
            if shipment.status.isActive {
                report.activeShipmentCount += 1
                report.codInTransitVND = cappedAdd(
                    report.codInTransitVND, shipment.codAmountVND)
            }
            if shipment.status == .deliveryFailed {
                report.deliveryFailedCount += 1
            }
            if shipment.status == .delivered {
                codDueByOrder[shipment.orderID] = cappedAdd(
                    codDueByOrder[shipment.orderID] ?? 0, shipment.codAmountVND)
            }
            if shipment.status != .cancelled {
                report.carrierFeeTotalVND = cappedAdd(
                    report.carrierFeeTotalVND, shipment.carrierFeeVND)
            }
        }
        for (orderID, due) in codDueByOrder where due > 0 {
            let collected = payments
                .filter {
                    $0.orderID == orderID && $0.method == .cod
                        && $0.direction == .received
                }
                .reduce(0) { cappedAdd($0, $1.amountVND) }
            report.codOutstandingVND = cappedAdd(
                report.codOutstandingVND, max(0, due - collected))
        }
        return report
    }

    /// Các nhóm bản ghi nghi trùng: cùng mã giao dịch đủ dài, cùng số
    /// tiền và chiều tiền. Chỉ báo, không tự xoá bản nào.
    public static func duplicateGroups(
        payments: [SGPaymentRecord]
    ) -> [[SGPaymentRecord]] {
        var byKey: [String: [SGPaymentRecord]] = [:]
        for payment in payments where payment.referenceKey.count >= 4 {
            let key = "\(payment.referenceKey)|\(payment.amountVND)"
                + "|\(payment.direction.rawValue)"
            byKey[key, default: []].append(payment)
        }
        return byKey.values
            .filter { $0.count > 1 }
            .map { $0.sorted { $0.receivedAt < $1.receivedAt } }
            .sorted { ($0.first?.receivedAt ?? .distantPast)
                < ($1.first?.receivedAt ?? .distantPast) }
    }

    // MARK: Gợi ý khớp đơn cho một khoản tiền chưa gán

    public enum MatchKind: String, Sendable {
        /// Nội dung có đúng mã đơn DH… của một đơn.
        case exactCode
        /// Không có mã đơn nhưng chỉ một đơn còn thiếu đúng số tiền này.
        case likelyAmount
        /// Nhiều đơn cùng khớp: người dùng phải tự chọn.
        case ambiguous
        case none

        public var title: String {
            switch self {
            case .exactCode: return "Khớp mã đơn trong nội dung chuyển khoản"
            case .likelyAmount: return "Chỉ một đơn còn thiếu đúng số tiền này"
            case .ambiguous: return "Nhiều đơn cùng khớp, cần chọn đúng đơn"
            case .none: return "Chưa tìm thấy đơn khớp"
            }
        }
    }

    public struct MatchCandidate: Sendable, Equatable {
        public var orderID: UUID
        public var score: Int
        public var reasons: [String]
    }

    public struct MatchSuggestion: Sendable, Equatable {
        public var kind: MatchKind
        public var candidates: [MatchCandidate]
    }

    /// Gợi ý đơn cho khoản tiền. Không bao giờ tự gán: tầng trên chỉ
    /// gán khi người dùng bấm xác nhận, kể cả khi khớp mã đơn.
    public static func suggestMatch(
        payment: SGPaymentRecord, orders: [SGOrder],
        payments: [SGPaymentRecord]
    ) -> MatchSuggestion {
        let haystack = (payment.reference + " " + payment.note)
            .uppercased().filter { $0.isLetter || $0.isNumber }
        var candidates: [MatchCandidate] = []
        var codeMatchIDs: [UUID] = []
        var exactAmountIDs: [UUID] = []

        for order in orders {
            let summary = summary(order: order, payments: payments)
            let isRefund = payment.direction == .refund
            // Tiền vào: đơn huỷ không nhận thêm; đơn đã đủ tiền chỉ còn
            // xét khi nội dung ghi rõ mã đơn (trả thừa cần thấy được).
            // Hoàn tiền: chỉ đơn đang giữ tiền của khách.
            if isRefund {
                guard summary.netVND > 0 else { continue }
            } else if order.state == .cancelled {
                continue
            }
            var score = 0
            var reasons: [String] = []
            let code = order.shortCode.uppercased()
            let fullID = order.id.uuidString.uppercased()
                .filter { $0.isLetter || $0.isNumber }
            if !haystack.isEmpty, haystack.contains(code) || haystack.contains(fullID) {
                score += 100
                reasons.append("Nội dung có mã đơn \(order.shortCode)")
                codeMatchIDs.append(order.id)
            }
            if isRefund {
                if payment.amountVND == summary.netVND {
                    score += 40
                    reasons.append("Đúng số tiền đang giữ của đơn")
                    exactAmountIDs.append(order.id)
                } else if payment.amountVND < summary.netVND {
                    score += 5
                    reasons.append("Hoàn một phần số tiền đang giữ")
                }
            } else if summary.remainingVND > 0 {
                if payment.amountVND == summary.remainingVND {
                    score += 40
                    reasons.append("Đúng số tiền còn thiếu của đơn")
                    exactAmountIDs.append(order.id)
                } else if payment.amountVND < summary.remainingVND {
                    score += 5
                    reasons.append("Ít hơn số tiền còn thiếu (trả một phần)")
                } else if payment.amountVND == order.totalVND {
                    score += 30
                    reasons.append("Đúng tổng tiền đơn")
                }
            }
            if score > 0 {
                candidates.append(MatchCandidate(
                    orderID: order.id, score: score, reasons: reasons))
            }
        }
        candidates.sort { $0.score > $1.score }

        let kind: MatchKind
        let shownIDs: [UUID]
        if codeMatchIDs.count == 1 {
            kind = .exactCode
            shownIDs = codeMatchIDs
        } else if codeMatchIDs.count > 1 {
            // Mã ngắn 8 ký tự có thể trùng giữa hai đơn: chỉ chắc chắn
            // khi một trong số đó khớp luôn số tiền còn thiếu.
            let both = codeMatchIDs.filter { exactAmountIDs.contains($0) }
            if both.count == 1 {
                kind = .exactCode
                shownIDs = both
            } else {
                kind = .ambiguous
                shownIDs = codeMatchIDs
            }
        } else if exactAmountIDs.count == 1 {
            kind = .likelyAmount
            shownIDs = exactAmountIDs
        } else if exactAmountIDs.count > 1 {
            kind = .ambiguous
            shownIDs = exactAmountIDs
        } else {
            // Chỉ khớp một phần số tiền thì không gợi ý gán: quá nhiều
            // đơn cùng "có thể" và dễ gán nhầm; người dùng chọn tay.
            kind = .none
            shownIDs = []
        }
        // Chỉ hiện ứng viên thuộc loại khớp đã kết luận, không hiện
        // thêm đơn khác chỉ trùng số tiền bên cạnh đơn khớp mã.
        let shown = candidates.filter { shownIDs.contains($0.orderID) }
        return MatchSuggestion(kind: kind, candidates: Array(shown.prefix(5)))
    }
}

// MARK: - Xuất bảng đối soát

public extension SGReconciler {
    /// Bảng đối soát từng đơn để gửi kế toán/đối chiếu hãng vận
    /// chuyển: tiền phải thu/đã nhận/còn thiếu kèm mã vận đơn và COD.
    /// Khoản tiền chưa gán đơn nằm ở cuối bảng, không bị giấu.
    static func exportRows(
        orders: [SGOrder], payments: [SGPaymentRecord],
        shipments: [SGShipment], customers: [SGCustomer] = []
    ) -> [[String]] {
        let names = Dictionary(
            customers.map { ($0.id, $0.displayName) },
            uniquingKeysWith: { first, _ in first })
        var rows: [[String]] = [[
            "Mã đơn", "Khách hàng", "Trạng thái đơn", "Tổng tiền (VND)",
            "Đã nhận (VND)", "Đã hoàn (VND)", "Còn thiếu (VND)",
            "Đối soát", "Hãng vận chuyển", "Mã vận đơn",
            "Trạng thái giao", "COD (VND)", "Phí trả hãng (VND)",
        ]]
        for order in orders.sorted(by: { $0.createdAt < $1.createdAt }) {
            let summary = summary(order: order, payments: payments)
            let own = shipments.filter { $0.orderID == order.id }
            rows.append([
                order.shortCode,
                names[order.customerID] ?? "",
                order.state.title,
                String(order.totalVND),
                String(summary.receivedVND),
                String(summary.refundedVND),
                String(summary.remainingVND),
                summary.status.title,
                own.map(\.carrierTitle).joined(separator: "; "),
                own.map(\.trackingCode).filter { !$0.isEmpty }
                    .joined(separator: "; "),
                own.map { $0.status.title }.joined(separator: "; "),
                String(own.reduce(0) { cappedAdd($0, $1.codAmountVND) }),
                String(own.reduce(0) { cappedAdd($0, $1.carrierFeeVND) }),
            ])
        }
        let orderIDs = Set(orders.map(\.id))
        for payment in payments where payment.orderID == nil
            || !orderIDs.contains(payment.orderID!) {
            rows.append([
                "", "", "Tiền chưa gán đơn", "",
                payment.direction == .received ? String(payment.amountVND) : "0",
                payment.direction == .refund ? String(payment.amountVND) : "0",
                "", payment.reference, "", "", "", "", "",
            ])
        }
        return rows
    }

    /// CSV mở bằng Excel (BOM + CRLF, chống công thức trong tên khách/
    /// mã giao dịch qua escapeCSV sẵn có).
    static func exportCSV(
        orders: [SGOrder], payments: [SGPaymentRecord],
        shipments: [SGShipment], customers: [SGCustomer] = []
    ) -> String {
        let lines = exportRows(
            orders: orders, payments: payments, shipments: shipments,
            customers: customers)
            .map { $0.map { SGImportExport.escapeCSV($0) }.joined(separator: ",") }
        return "\u{FEFF}" + lines.joined(separator: "\r\n")
    }

    /// XLSX cùng nội dung, cột tiền là ô số để Excel cộng được.
    static func exportXLSX(
        orders: [SGOrder], payments: [SGPaymentRecord],
        shipments: [SGShipment], customers: [SGCustomer] = []
    ) -> Data {
        let numericColumns: Set<Int> = [3, 4, 5, 6, 11, 12]
        let rows: [[SGXLSXCell]] = exportRows(
            orders: orders, payments: payments, shipments: shipments,
            customers: customers)
            .enumerated().map { rowIndex, row in
                row.enumerated().map { column, value in
                    if rowIndex > 0, numericColumns.contains(column),
                       let number = Int(value) {
                        return SGXLSXCell.number(number)
                    }
                    return SGXLSXCell.text(value)
                }
            }
        return SGImportExport.exportXLSX(sheetName: "Đối soát", rows: rows)
    }
}
