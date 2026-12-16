import XCTest
@testable import SGBusinessCore

final class RevenueXLSXExportTests: XCTestCase {
    // MARK: - XLSX export

    func testExportCustomersXLSXRoundTripsThroughImport() {
        let customers = [
            SGCustomer(displayName: "Chị Lan & Anh", phone: "0901234567",
                       stage: .vip, score: 90, tags: ["VIP", "khách nóng"]),
            SGCustomer(displayName: "=SUM(A1:A2)", phone: "0912345678"),
            SGCustomer(displayName: "Không Số"),
        ]
        let data = SGImportExport.exportCustomersXLSX(customers: customers)
        XCTAssertEqual(Array(data.prefix(2)), [0x50, 0x4B]) // "PK"
        let result = SGImportExport.parseXLSX(data)
        XCTAssertTrue(result.errors.isEmpty, "\(result.errors)")
        XCTAssertEqual(result.customers.map(\.displayName),
                       customers.map(\.displayName))
        XCTAssertEqual(result.customers[0].phone, "0901234567")
        XCTAssertEqual(result.customers[0].tags, ["VIP", "khách nóng"])
        XCTAssertEqual(result.customers[1].phone, "0912345678")
        XCTAssertNil(result.customers[2].phone)
    }

    func testExportXLSXEscapesXMLAndSanitizesSheetName() {
        let data = SGImportExport.exportXLSX(
            sheetName: "Báo cáo [2026]: doanh/thu*?",
            rows: [[.text("a<b>&\"c\""), .number(1_500_000)]])
        // Đọc lại bằng chính bộ đọc XLSX: chữ thoát XML phải nguyên vẹn
        // ở cột tên khi thêm tiêu đề quen thuộc.
        let withHeader = SGImportExport.exportXLSX(
            sheetName: "Khách",
            rows: [[.text("name"), .text("phone")],
                   [.text("Lan <VIP> & \"bạn\""), .text("0901234567")]])
        let result = SGImportExport.parseXLSX(withHeader)
        XCTAssertEqual(result.customers.first?.displayName, "Lan <VIP> & \"bạn\"")
        XCTAssertFalse(data.isEmpty)
        XCTAssertEqual(SGImportExport.sanitizedSheetName("a/b:c"), "abc")
        XCTAssertEqual(SGImportExport.sanitizedSheetName(""), "Sheet1")
        XCTAssertEqual(SGImportExport.columnName(0), "A")
        XCTAssertEqual(SGImportExport.columnName(26), "AA")
    }

    func testExportExcelCSVHasBOMAndCRLF() {
        let csv = SGImportExport.exportExcelCSV(
            customers: [SGCustomer(displayName: "Lan", phone: "0901234567")])
        XCTAssertTrue(csv.hasPrefix("\u{FEFF}name,phone"))
        XCTAssertTrue(csv.contains("\r\n"))
        // Nhập lại CSV Excel vẫn đúng khách.
        let result = SGImportExport.parseCSV(csv)
        XCTAssertEqual(result.customers.first?.phone, "0901234567")
    }

    // MARK: - Báo cáo doanh thu

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        calendar.firstWeekday = 2
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 10) -> Date {
        calendar.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour))!
    }

    private func order(
        customer: UUID, amount: Int, state: SGOrderState, at: Date,
        product: String = "Áo", quantity: Int = 1
    ) -> SGOrder {
        SGOrder(
            customerID: customer,
            items: [SGOrderItem(
                productID: product, name: product,
                unitPriceVND: amount / max(1, quantity), quantity: quantity)],
            state: state, createdAt: at, updatedAt: at)
    }

    func testRevenueReportByDayCountsOnlyPaidAndKeepsEmptyDays() {
        let lan = SGCustomer(displayName: "Lan")
        let duc = SGCustomer(displayName: "Đức")
        let orders = [
            order(customer: lan.id, amount: 200_000, state: .paid, at: date(2026, 12, 14)),
            order(customer: lan.id, amount: 300_000, state: .delivered, at: date(2026, 12, 16)),
            order(customer: duc.id, amount: 100_000, state: .shipped, at: date(2026, 12, 16, 15)),
            order(customer: duc.id, amount: 500_000, state: .awaitingPayment, at: date(2026, 12, 16)),
            order(customer: duc.id, amount: 700_000, state: .cancelled, at: date(2026, 12, 15)),
            order(customer: duc.id, amount: 900_000, state: .draft, at: date(2026, 12, 15)),
            // Ngoài khoảng: không tính.
            order(customer: lan.id, amount: 999_000, state: .paid, at: date(2026, 11, 30)),
        ]
        let report = SGRevenueReporter.report(
            orders: orders, customers: [lan, duc],
            from: date(2026, 12, 14, 0), to: date(2026, 12, 17, 0),
            granularity: .day, calendar: calendar)
        XCTAssertEqual(report.buckets.count, 3)
        XCTAssertEqual(report.buckets.map(\.revenueVND), [200_000, 0, 400_000])
        XCTAssertEqual(report.buckets.map(\.orderCount), [1, 0, 2])
        XCTAssertEqual(report.totalRevenueVND, 600_000)
        XCTAssertEqual(report.paidOrderCount, 3)
        XCTAssertEqual(report.averageOrderVND, 200_000)
        XCTAssertEqual(report.awaitingPaymentVND, 500_000)
        XCTAssertEqual(report.awaitingPaymentCount, 1)
        XCTAssertEqual(report.cancelledOrderCount, 1)
        XCTAssertEqual(report.topCustomers.first?.title, "Lan")
        XCTAssertEqual(report.topCustomers.first?.revenueVND, 500_000)
        XCTAssertEqual(report.topProducts.first?.title, "Áo")
        XCTAssertEqual(report.topProducts.first?.quantity, 3)
    }

    func testRevenueReportByMonthAndWeekBuckets() {
        let customer = UUID()
        let orders = [
            order(customer: customer, amount: 100_000, state: .paid, at: date(2026, 11, 20)),
            order(customer: customer, amount: 200_000, state: .paid, at: date(2026, 12, 2)),
            order(customer: customer, amount: 400_000, state: .paid, at: date(2026, 12, 20)),
        ]
        let monthly = SGRevenueReporter.report(
            orders: orders, from: date(2026, 11, 1, 0), to: date(2027, 1, 1, 0),
            granularity: .month, calendar: calendar)
        XCTAssertEqual(monthly.buckets.map(\.revenueVND), [100_000, 600_000])
        XCTAssertEqual(monthly.bucketLabel(monthly.buckets[1], calendar: calendar),
                       "Tháng 12/2026")

        let weekly = SGRevenueReporter.report(
            orders: orders, from: date(2026, 12, 14, 0), to: date(2026, 12, 28, 0),
            granularity: .week, calendar: calendar)
        XCTAssertEqual(weekly.buckets.count, 2)
        XCTAssertEqual(weekly.totalRevenueVND, 400_000)
        XCTAssertTrue(weekly.bucketLabel(weekly.buckets[0], calendar: calendar)
            .hasPrefix("Tuần "))
    }

    func testRevenueReportExportCSVAndXLSX() {
        let customer = UUID()
        let report = SGRevenueReporter.report(
            orders: [order(customer: customer, amount: 250_000,
                           state: .paid, at: date(2026, 12, 16))],
            from: date(2026, 12, 15, 0), to: date(2026, 12, 17, 0),
            granularity: .day, calendar: calendar)
        let csv = report.exportCSV(calendar: calendar)
        XCTAssertTrue(csv.hasPrefix("\u{FEFF}ky,doanh_thu_vnd"))
        XCTAssertTrue(csv.contains("16/12/2026,250000,1"))
        XCTAssertTrue(csv.contains("Tổng,250000,1"))
        let xlsx = report.exportXLSX(calendar: calendar)
        XCTAssertEqual(Array(xlsx.prefix(2)), [0x50, 0x4B])
        // File XLSX báo cáo đọc lại được bằng bộ đọc ZIP/XML nội bộ.
        let entries = try? SGZipReader.read(
            xlsx, maxTotalUncompressed: 1_000_000)
        XCTAssertNotNil(entries?["xl/worksheets/sheet1.xml"])
    }

    func testRevenueDefaultRangeAndEmptyOrders() {
        let range = SGRevenueReporter.defaultRange(
            granularity: .day, now: date(2026, 12, 16, 12), calendar: calendar)
        let report = SGRevenueReporter.report(
            orders: [], from: range.from, to: range.to,
            granularity: .day, calendar: calendar)
        XCTAssertEqual(report.buckets.count, 30)
        XCTAssertEqual(report.totalRevenueVND, 0)
        XCTAssertEqual(report.averageOrderVND, 0)
    }
}
