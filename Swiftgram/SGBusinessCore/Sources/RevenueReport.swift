import Foundation

// MARK: - Báo cáo doanh thu theo kỳ

/// Mốc gộp doanh thu: theo ngày, tuần hay tháng.
public enum SGRevenueGranularity: String, CaseIterable, Sendable {
    case day, week, month

    public var title: String {
        switch self {
        case .day: return "Theo ngày"
        case .week: return "Theo tuần"
        case .month: return "Theo tháng"
        }
    }

    var calendarComponent: Calendar.Component {
        switch self {
        case .day: return .day
        case .week: return .weekOfYear
        case .month: return .month
        }
    }
}

/// Doanh thu một mốc thời gian (kể cả mốc không có đơn, để biểu đồ/
/// bảng không nhảy cóc ngày trống).
public struct SGRevenueBucket: Equatable, Sendable, Identifiable {
    public var start: Date
    public var end: Date
    public var revenueVND: Int
    public var orderCount: Int

    public var id: Date { start }

    public init(start: Date, end: Date, revenueVND: Int = 0, orderCount: Int = 0) {
        self.start = start
        self.end = end
        self.revenueVND = revenueVND
        self.orderCount = orderCount
    }
}

/// Một dòng xếp hạng (khách hoặc sản phẩm) trong kỳ báo cáo.
public struct SGRevenueBreakdownItem: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var revenueVND: Int
    public var orderCount: Int
    /// Tổng số lượng bán (chỉ có nghĩa với sản phẩm).
    public var quantity: Int

    public init(id: String, title: String, revenueVND: Int,
                orderCount: Int, quantity: Int = 0) {
        self.id = id
        self.title = title
        self.revenueVND = revenueVND
        self.orderCount = orderCount
        self.quantity = quantity
    }
}

/// Báo cáo doanh thu một khoảng thời gian. Chỉ đơn đã thu tiền
/// (đã thanh toán/đang giao/đã giao) tính doanh thu; đơn chờ thanh
/// toán là tiền sắp thu, đơn huỷ không tính.
public struct SGRevenueReport: Equatable, Sendable {
    public var granularity: SGRevenueGranularity
    public var from: Date
    public var to: Date
    public var buckets: [SGRevenueBucket]
    public var totalRevenueVND: Int
    public var paidOrderCount: Int
    public var averageOrderVND: Int
    /// Tổng tiền đơn đang chờ thanh toán trong kỳ (chưa thu).
    public var awaitingPaymentVND: Int
    public var awaitingPaymentCount: Int
    public var cancelledOrderCount: Int
    public var topCustomers: [SGRevenueBreakdownItem]
    public var topProducts: [SGRevenueBreakdownItem]
}

public enum SGRevenueReporter {
    /// Trần số mốc để khoảng thời gian cực dài không dựng bảng vô hạn.
    static let maxBuckets = 1_000
    static let breakdownLimit = 10

    /// Lập báo cáo cho khoảng [from, to). Đơn được xếp vào mốc theo
    /// `updatedAt` (lần đổi trạng thái gần nhất, xấp xỉ lúc thu tiền
    /// vì đơn chưa lưu mốc thanh toán riêng) — cùng cách tính doanh
    /// thu hôm nay hiện có. Mốc căn theo lịch/múi giờ của `calendar`.
    public static func report(
        orders: [SGOrder],
        customers: [SGCustomer] = [],
        from: Date,
        to: Date,
        granularity: SGRevenueGranularity,
        calendar: Calendar = .current
    ) -> SGRevenueReport {
        let component = granularity.calendarComponent
        var buckets: [SGRevenueBucket] = []
        if from < to,
           var interval = calendar.dateInterval(of: component, for: from) {
            while interval.start < to, buckets.count < maxBuckets {
                buckets.append(SGRevenueBucket(start: interval.start, end: interval.end))
                guard let next = calendar.date(
                    byAdding: component, value: 1, to: interval.start),
                      let nextInterval = calendar.dateInterval(of: component, for: next)
                else { break }
                interval = nextInterval
            }
        }

        var totalRevenue = 0
        var paidCount = 0
        var awaitingTotal = 0
        var awaitingCount = 0
        var cancelledCount = 0
        var byCustomer: [UUID: (revenue: Int, orders: Int)] = [:]
        var byProduct: [String: (title: String, revenue: Int, orders: Int, quantity: Int)] = [:]

        for order in orders where order.updatedAt >= from && order.updatedAt < to {
            switch order.state {
            case .paid, .shipped, .delivered:
                totalRevenue = addingCapped(totalRevenue, order.totalVND)
                paidCount += 1
                if let index = buckets.firstIndex(where: {
                    order.updatedAt >= $0.start && order.updatedAt < $0.end
                }) {
                    buckets[index].revenueVND =
                        addingCapped(buckets[index].revenueVND, order.totalVND)
                    buckets[index].orderCount += 1
                }
                var customer = byCustomer[order.customerID] ?? (0, 0)
                customer.revenue = addingCapped(customer.revenue, order.totalVND)
                customer.orders += 1
                byCustomer[order.customerID] = customer
                // Doanh thu sản phẩm là tiền món (chưa gồm phí giao/
                // giảm giá của cả đơn) để xếp hạng món bán chạy.
                var seenInOrder = Set<String>()
                for item in order.items {
                    let key = item.productID.isEmpty ? item.name : item.productID
                    var product = byProduct[key] ?? (item.name, 0, 0, 0)
                    product.title = item.name
                    product.revenue = addingCapped(product.revenue, item.totalVND)
                    product.quantity += max(0, item.quantity)
                    if seenInOrder.insert(key).inserted { product.orders += 1 }
                    byProduct[key] = product
                }
            case .awaitingPayment:
                awaitingTotal = addingCapped(awaitingTotal, order.totalVND)
                awaitingCount += 1
            case .cancelled:
                cancelledCount += 1
            case .draft:
                break
            }
        }

        let customerNames = Dictionary(
            customers.map { ($0.id, $0.displayName) },
            uniquingKeysWith: { first, _ in first })
        let topCustomers = byCustomer
            .map { entry in
                SGRevenueBreakdownItem(
                    id: entry.key.uuidString,
                    title: customerNames[entry.key] ?? "Khách đã xoá",
                    revenueVND: entry.value.revenue,
                    orderCount: entry.value.orders)
            }
            .sorted { ($0.revenueVND, $0.orderCount) > ($1.revenueVND, $1.orderCount) }
            .prefix(breakdownLimit)
        let topProducts = byProduct
            .map { entry in
                SGRevenueBreakdownItem(
                    id: entry.key, title: entry.value.title,
                    revenueVND: entry.value.revenue,
                    orderCount: entry.value.orders,
                    quantity: entry.value.quantity)
            }
            .sorted { ($0.revenueVND, $0.quantity) > ($1.revenueVND, $1.quantity) }
            .prefix(breakdownLimit)

        return SGRevenueReport(
            granularity: granularity, from: from, to: to, buckets: buckets,
            totalRevenueVND: totalRevenue, paidOrderCount: paidCount,
            averageOrderVND: paidCount > 0 ? totalRevenue / paidCount : 0,
            awaitingPaymentVND: awaitingTotal,
            awaitingPaymentCount: awaitingCount,
            cancelledOrderCount: cancelledCount,
            topCustomers: Array(topCustomers),
            topProducts: Array(topProducts))
    }

    /// Khoảng mặc định cho từng mốc: 30 ngày / 12 tuần / 12 tháng
    /// gần nhất tính tới hết hôm nay.
    public static func defaultRange(
        granularity: SGRevenueGranularity,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> (from: Date, to: Date) {
        let component = granularity.calendarComponent
        let current = calendar.dateInterval(of: component, for: now)
        let to = current?.end ?? now
        let count: Int
        switch granularity {
        case .day: count = 30
        case .week: count = 12
        case .month: count = 12
        }
        let from = calendar.date(byAdding: component, value: -count, to: to) ?? to
        return (from, to)
    }

    private static func addingCapped(_ lhs: Int, _ rhs: Int) -> Int {
        let result = lhs.addingReportingOverflow(max(0, rhs))
        return result.overflow ? Int.max : result.partialValue
    }
}

public extension SGRevenueReport {
    /// Nhãn mốc theo mốc gộp, vd "16/12/2026", "Tuần 16/12/2026",
    /// "Tháng 12/2026".
    func bucketLabel(_ bucket: SGRevenueBucket, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "vi_VN")
        switch granularity {
        case .day:
            formatter.dateFormat = "dd/MM/yyyy"
            return formatter.string(from: bucket.start)
        case .week:
            formatter.dateFormat = "dd/MM/yyyy"
            return "Tuần " + formatter.string(from: bucket.start)
        case .month:
            formatter.dateFormat = "'Tháng' MM/yyyy"
            return formatter.string(from: bucket.start)
        }
    }

    /// Bảng doanh thu từng mốc dạng CSV mở bằng Excel (BOM + CRLF),
    /// kèm dòng tổng cuối bảng.
    func exportCSV(calendar: Calendar = .current) -> String {
        var lines = ["ky,doanh_thu_vnd,so_don_da_thu"]
        for bucket in buckets {
            lines.append([
                SGImportExport.escapeCSV(bucketLabel(bucket, calendar: calendar)),
                String(bucket.revenueVND),
                String(bucket.orderCount),
            ].joined(separator: ","))
        }
        lines.append([
            SGImportExport.escapeCSV("Tổng"),
            String(totalRevenueVND),
            String(paidOrderCount),
        ].joined(separator: ","))
        return "\u{FEFF}" + lines.joined(separator: "\r\n")
    }

    /// Bảng doanh thu từng mốc dạng .xlsx, tiền/số đơn là ô số để
    /// Excel cộng và vẽ biểu đồ được ngay.
    func exportXLSX(calendar: Calendar = .current) -> Data {
        var rows: [[SGXLSXCell]] = [[
            .text("Kỳ"), .text("Doanh thu (VND)"), .text("Số đơn đã thu"),
        ]]
        for bucket in buckets {
            rows.append([
                .text(bucketLabel(bucket, calendar: calendar)),
                .number(bucket.revenueVND),
                .number(bucket.orderCount),
            ])
        }
        rows.append([
            .text("Tổng"), .number(totalRevenueVND), .number(paidOrderCount),
        ])
        return SGImportExport.exportXLSX(sheetName: "Doanh thu", rows: rows)
    }
}
