import SwiftUI
import SGBusinessCore

// MARK: - Báo cáo doanh thu theo kỳ

/// Doanh thu đã thu theo ngày/tuần/tháng từ đơn thật, kèm khách và
/// sản phẩm bán chạy nhất kỳ. Xuất Excel (.xlsx) hoặc CSV để lưu/
/// chia sẻ. Đơn chờ thanh toán hiện riêng là tiền sắp thu, không
/// cộng vào doanh thu.
public struct SGRevenueReportView: View {
    let orders: [SGOrder]
    let customers: [SGCustomer]

    @State private var granularity: SGRevenueGranularity = .day
    @State private var exportURL: URL?
    @State private var showingShareSheet = false
    @State private var errorMessage: String?

    public init(orders: [SGOrder], customers: [SGCustomer]) {
        self.orders = orders
        self.customers = customers
    }

    private var report: SGRevenueReport {
        let range = SGRevenueReporter.defaultRange(granularity: granularity)
        return SGRevenueReporter.report(
            orders: orders, customers: customers,
            from: range.from, to: range.to, granularity: granularity)
    }

    public var body: some View {
        let report = self.report
        List {
            if let errorMessage {
                Section { SGErrorBanner(message: errorMessage) }
            }
            Section {
                Picker("Mốc báo cáo", selection: $granularity) {
                    ForEach(SGRevenueGranularity.allCases, id: \.self) { value in
                        Text(value.title).tag(value)
                    }
                }
                .pickerStyle(.segmented)
                SGValueRow(
                    title: "Doanh thu đã thu",
                    value: SGMoneyFormat.vnd(report.totalRevenueVND))
                SGValueRow(
                    title: "Đơn đã thu tiền", value: "\(report.paidOrderCount)")
                SGValueRow(
                    title: "Trung bình mỗi đơn",
                    value: SGMoneyFormat.vnd(report.averageOrderVND))
                SGValueRow(
                    title: "Chờ thanh toán (\(report.awaitingPaymentCount) đơn)",
                    value: SGMoneyFormat.vnd(report.awaitingPaymentVND))
                SGValueRow(
                    title: "Đơn đã huỷ trong kỳ",
                    value: "\(report.cancelledOrderCount)")
                Text(rangeText(report))
                    .font(.caption).foregroundColor(.secondary)
            }
            Section("Doanh thu từng kỳ") {
                if report.paidOrderCount == 0 {
                    Text("Chưa có đơn đã thu tiền trong khoảng này. Khi đơn được ghi đã thanh toán, doanh thu sẽ hiện ở đây.")
                        .font(.subheadline).foregroundColor(.secondary)
                }
                ForEach(Array(report.buckets.reversed())) { bucket in
                    HStack {
                        Text(report.bucketLabel(bucket))
                        Spacer()
                        if bucket.orderCount > 0 {
                            Text("\(bucket.orderCount) đơn")
                                .font(.caption).foregroundColor(.secondary)
                        }
                        Text(SGMoneyFormat.vnd(bucket.revenueVND))
                            .foregroundColor(
                                bucket.revenueVND > 0 ? .primary : .secondary)
                    }
                    .font(.subheadline)
                }
            }
            if !report.topCustomers.isEmpty {
                Section("Khách mua nhiều nhất kỳ") {
                    ForEach(report.topCustomers) { item in
                        SGValueRow(
                            title: item.title,
                            value: "\(SGMoneyFormat.vnd(item.revenueVND)) · \(item.orderCount) đơn")
                    }
                }
            }
            if !report.topProducts.isEmpty {
                Section("Sản phẩm bán chạy nhất kỳ") {
                    ForEach(report.topProducts) { item in
                        SGValueRow(
                            title: item.title,
                            value: "\(SGMoneyFormat.vnd(item.revenueVND)) · \(item.quantity) món")
                    }
                }
            }
            Section("Xuất báo cáo") {
                Button {
                    export(report: report, xlsx: true)
                } label: {
                    Label("Xuất Excel (.xlsx)", systemImage: "tablecells")
                }
                Button {
                    export(report: report, xlsx: false)
                } label: {
                    Label("Xuất CSV cho Excel", systemImage: "doc.text")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Báo cáo doanh thu")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingShareSheet) {
            if let exportURL {
                SGShareSheet(items: [exportURL])
            }
        }
    }

    private func rangeText(_ report: SGRevenueReport) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "vi_VN")
        formatter.dateFormat = "dd/MM/yyyy"
        let end = report.to.addingTimeInterval(-1)
        return "Từ \(formatter.string(from: report.from)) đến \(formatter.string(from: end)). Chỉ tính đơn đã thu tiền."
    }

    private func export(report: SGRevenueReport, xlsx: Bool) {
        let name = xlsx ? "bao-cao-doanh-thu.xlsx" : "bao-cao-doanh-thu.csv"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(name)
        do {
            let data = xlsx
                ? report.exportXLSX()
                : Data(report.exportCSV().utf8)
            try data.write(to: url, options: [.atomic])
            exportURL = url
            showingShareSheet = true
            errorMessage = nil
        } catch {
            errorMessage = "Không tạo được file báo cáo: \(error.localizedDescription)"
        }
    }
}
