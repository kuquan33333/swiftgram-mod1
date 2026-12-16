import SwiftUI
import UIKit
import SGBusinessCore

// MARK: - Đối soát thanh toán & vận chuyển / mã vận đơn
//
// Ghi tiền thật đã thấy vào tài khoản/tiền mặt/COD rồi gán vào đơn;
// hệ thống chỉ gợi ý đơn khớp (mã DH… trong nội dung, số tiền còn
// thiếu), người bán bấm xác nhận mới gán. Vận đơn ghi hãng, mã vận
// đơn, trạng thái và COD; chưa nối API hãng vận chuyển/ngân hàng nên
// trạng thái do người bán cập nhật, không tự tra cứu giả.

struct SGPaymentRow: View {
    let payment: SGPaymentRecord
    var orderCode: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(payment.direction == .received
                    ? "+ \(SGMoneyFormat.vnd(payment.amountVND))"
                    : "− \(SGMoneyFormat.vnd(payment.amountVND))")
                    .font(.headline)
                    .foregroundColor(payment.direction == .received ? .green : .orange)
                Spacer()
                Text(payment.method.title)
                    .font(.caption).foregroundColor(.secondary)
            }
            Text(orderCode.map { "Đơn \($0)" } ?? "Chưa gán đơn")
                .font(.subheadline)
                .foregroundColor(orderCode == nil ? .orange : .primary)
            if !payment.reference.isEmpty {
                Text(payment.reference)
                    .font(.caption).foregroundColor(.secondary).lineLimit(2)
            }
            Text(SGCRMDateText.short(payment.receivedAt))
                .font(.caption2).foregroundColor(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

struct SGShipmentRow: View {
    let shipment: SGShipment
    var orderCode: String?
    var customerName: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(shipment.trackingCode.isEmpty
                    ? "Chưa có mã vận đơn" : shipment.trackingCode)
                    .font(.headline).lineLimit(1)
                Spacer()
                Text(shipment.status.title)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(statusColor)
            }
            Text(subtitle)
                .font(.caption).foregroundColor(.secondary).lineLimit(2)
            if shipment.codAmountVND > 0 {
                Text("COD \(SGMoneyFormat.vnd(shipment.codAmountVND))")
                    .font(.caption).foregroundColor(.orange)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        let parts: [String?] = [
            shipment.carrierTitle, orderCode.map { "Đơn \($0)" }, customerName,
        ]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    private var statusColor: Color {
        switch shipment.status {
        case .preparing: return .secondary
        case .handedOver, .inTransit, .outForDelivery: return .blue
        case .delivered: return .green
        case .deliveryFailed, .returned: return .orange
        case .cancelled: return .red
        }
    }
}

// MARK: - Form ghi tiền

struct SGPaymentFormView: View {
    let payment: SGPaymentRecord?
    let orders: [SGOrder]
    let customers: [SGCustomer]
    let payments: [SGPaymentRecord]
    var onCancel: (() -> Void)?
    let onSave: (SGPaymentRecord) -> SGCRMActionResult
    @Environment(\.dismiss) private var dismiss
    @State private var orderIDText: String
    @State private var amountText: String
    @State private var method: SGPaymentMethod
    @State private var direction: SGPaymentDirection
    @State private var reference: String
    @State private var note: String
    @State private var receivedAt: Date
    @State private var errorMessage: String?

    init(
        payment: SGPaymentRecord?, orders: [SGOrder],
        customers: [SGCustomer], payments: [SGPaymentRecord],
        preselectedOrderID: UUID? = nil, suggestedAmountVND: Int? = nil,
        onCancel: (() -> Void)? = nil,
        onSave: @escaping (SGPaymentRecord) -> SGCRMActionResult
    ) {
        self.payment = payment
        self.orders = orders
        self.customers = customers
        self.payments = payments
        self.onCancel = onCancel
        self.onSave = onSave
        _orderIDText = State(initialValue:
            (payment?.orderID ?? preselectedOrderID)?.uuidString ?? "")
        _amountText = State(initialValue: SGCRMMoneyInput.text(
            payment?.amountVND ?? suggestedAmountVND ?? 0))
        _method = State(initialValue: payment?.method ?? .bankTransfer)
        _direction = State(initialValue: payment?.direction ?? .received)
        _reference = State(initialValue: payment?.reference ?? "")
        _note = State(initialValue: payment?.note ?? "")
        _receivedAt = State(initialValue: payment?.receivedAt ?? Date())
    }

    private func customerName(_ id: UUID) -> String {
        customers.first { $0.id == id }?.displayName ?? "Khách đã xoá/gộp"
    }

    private var selectableOrders: [SGOrder] {
        orders.sorted { $0.createdAt > $1.createdAt }
    }

    var body: some View {
        NavigationView {
            Form {
                if let errorMessage { SGErrorBanner(message: errorMessage) }
                Section("Khoản tiền") {
                    Picker("Loại", selection: $direction) {
                        ForEach(SGPaymentDirection.allCases, id: \.rawValue) { value in
                            Text(value.title).tag(value)
                        }
                    }
                    TextField("Số tiền (đ)", text: $amountText)
                        .keyboardType(.numberPad)
                    Picker("Hình thức", selection: $method) {
                        ForEach(SGPaymentMethod.allCases, id: \.rawValue) { value in
                            Text(value.title).tag(value)
                        }
                    }
                    DatePicker("Ngày nhận/hoàn", selection: $receivedAt)
                }
                Section("Đối soát vào đơn") {
                    Picker("Đơn hàng", selection: $orderIDText) {
                        Text("Chưa gán đơn (chờ đối soát)").tag("")
                        ForEach(selectableOrders) { order in
                            Text(orderLabel(order)).tag(order.id.uuidString)
                        }
                    }
                    TextField("Mã giao dịch / nội dung chuyển khoản", text: $reference)
                        .autocorrectionDisabled(true)
                    TextField("Ghi chú (không bắt buộc)", text: $note)
                    Text("Ghi đúng mã giao dịch hoặc nội dung khách chuyển khoản (có mã đơn DH…) để chống ghi trùng và gợi ý đúng đơn. Không nhập mật khẩu hay mã OTP ngân hàng vào đây.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .navigationTitle(payment == nil ? "Ghi khoản tiền" : "Sửa khoản tiền")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Huỷ") { close() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") { save() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func orderLabel(_ order: SGOrder) -> String {
        let summary = SGReconciler.summary(order: order, payments: payments)
        let remaining = summary.remainingVND > 0
            ? " · còn thiếu \(SGMoneyFormat.vnd(summary.remainingVND))"
            : ""
        return "\(order.shortCode) · \(customerName(order.customerID))\(remaining)"
    }

    private func close() {
        if let onCancel { onCancel() } else { dismiss() }
    }

    private func save() {
        guard let amount = SGCRMMoneyInput.parse(amountText), amount > 0 else {
            errorMessage = "Nhập số tiền lớn hơn 0, ví dụ 250000."
            return
        }
        let now = Date()
        let value = SGPaymentRecord(
            id: payment?.id ?? UUID(),
            orderID: UUID(uuidString: orderIDText),
            amountVND: amount, method: method, direction: direction,
            reference: reference, note: note, receivedAt: receivedAt,
            createdAt: payment?.createdAt ?? now, updatedAt: now)
        if let error = value.validationError {
            errorMessage = error
            return
        }
        let result = onSave(value)
        if result.isError {
            errorMessage = result.message ?? "Chưa lưu được khoản tiền."
            return
        }
        close()
    }
}

// MARK: - Form vận đơn

struct SGShipmentFormView: View {
    let shipment: SGShipment?
    let order: SGOrder
    var onCancel: (() -> Void)?
    let onSave: (SGShipment) -> SGCRMActionResult
    @Environment(\.dismiss) private var dismiss
    @State private var carrier: SGCarrier
    @State private var carrierName: String
    @State private var trackingCode: String
    @State private var status: SGShipmentStatus
    @State private var codText: String
    @State private var feeText: String
    @State private var note: String
    @State private var errorMessage: String?

    init(
        shipment: SGShipment?, order: SGOrder, suggestedCODVND: Int = 0,
        onCancel: (() -> Void)? = nil,
        onSave: @escaping (SGShipment) -> SGCRMActionResult
    ) {
        self.shipment = shipment
        self.order = order
        self.onCancel = onCancel
        self.onSave = onSave
        _carrier = State(initialValue: shipment?.carrier ?? .ghn)
        _carrierName = State(initialValue: shipment?.carrierName ?? "")
        _trackingCode = State(initialValue: shipment?.trackingCode ?? "")
        _status = State(initialValue: shipment?.status ?? .preparing)
        _codText = State(initialValue: SGCRMMoneyInput.text(
            shipment?.codAmountVND ?? suggestedCODVND))
        _feeText = State(initialValue: SGCRMMoneyInput.text(
            shipment?.carrierFeeVND ?? 0))
        _note = State(initialValue: shipment?.note ?? "")
    }

    private var allowedStatuses: [SGShipmentStatus] {
        guard let shipment else { return SGShipmentStatus.allCases }
        return SGShipmentStatus.allCases.filter {
            shipment.status.canTransition(to: $0)
        }
    }

    var body: some View {
        NavigationView {
            Form {
                if let errorMessage { SGErrorBanner(message: errorMessage) }
                Section("Kiện hàng của đơn \(order.shortCode)") {
                    Picker("Hãng vận chuyển", selection: $carrier) {
                        ForEach(SGCarrier.allCases, id: \.rawValue) { value in
                            Text(value.title).tag(value)
                        }
                    }
                    if carrier == .other {
                        TextField("Tên hãng vận chuyển", text: $carrierName)
                    }
                    TextField("Mã vận đơn", text: $trackingCode)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled(true)
                    Picker("Trạng thái giao", selection: $status) {
                        ForEach(allowedStatuses, id: \.rawValue) { value in
                            Text(value.title).tag(value)
                        }
                    }
                }
                Section("Tiền của kiện") {
                    TextField("Tiền COD thu hộ (đ)", text: $codText)
                        .keyboardType(.numberPad)
                    TextField("Phí thật trả hãng (đ)", text: $feeText)
                        .keyboardType(.numberPad)
                    TextField("Ghi chú (không bắt buộc)", text: $note)
                    Text("COD là tiền hãng thu của khách khi giao; ghi khoản COD vào đối soát khi hãng trả tiền về. Trạng thái giao do bạn cập nhật theo thông báo của hãng.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .navigationTitle(shipment == nil ? "Thêm vận đơn" : "Cập nhật vận đơn")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Huỷ") { close() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") { save() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func close() {
        if let onCancel { onCancel() } else { dismiss() }
    }

    private func save() {
        let cod = codText.isEmpty ? 0 : SGCRMMoneyInput.parse(codText)
        let fee = feeText.isEmpty ? 0 : SGCRMMoneyInput.parse(feeText)
        guard let cod, let fee else {
            errorMessage = "Tiền COD và phí hãng phải là số tiền."
            return
        }
        let now = Date()
        let value = SGShipment(
            id: shipment?.id ?? UUID(), orderID: order.id, carrier: carrier,
            carrierName: carrierName, trackingCode: trackingCode,
            status: status, codAmountVND: cod, carrierFeeVND: fee,
            shippedAt: shipment?.shippedAt, deliveredAt: shipment?.deliveredAt,
            note: note, createdAt: shipment?.createdAt ?? now, updatedAt: now)
        if let error = value.validationError {
            errorMessage = error
            return
        }
        let result = onSave(value)
        if result.isError {
            errorMessage = result.message ?? "Chưa lưu được vận đơn."
            return
        }
        close()
    }
}

// MARK: - Màn hình đối soát

struct SGReconciliationView: View {
    @Binding var orders: [SGOrder]
    @Binding var payments: [SGPaymentRecord]
    @Binding var shipments: [SGShipment]
    let customers: [SGCustomer]
    let onSavePayment: (SGPaymentRecord) -> SGCRMActionResult
    let onDeletePayment: (SGPaymentRecord) -> SGCRMActionResult
    @State private var showingAdd = false
    @State private var editingPayment: SGPaymentRecord?
    @State private var recordingForOrder: SGOrder?
    @State private var pendingDelete: SGPaymentRecord?
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var exportURL: URL?
    @State private var showingShareSheet = false

    private var report: SGReconciliationReport {
        SGReconciler.report(orders: orders, payments: payments, shipments: shipments)
    }

    private var unassigned: [SGPaymentRecord] {
        let orderIDs = Set(orders.map(\.id))
        return payments.filter {
            $0.orderID == nil || !orderIDs.contains($0.orderID!)
        }
    }

    private var attentionOrders: [SGOrder] {
        orders.filter { order in
            let summary = SGReconciler.summary(order: order, payments: payments)
            return summary.status.needsAttention
                || summary.status == .partial
                || (summary.status == .unpaid && order.state == .awaitingPayment)
        }.sorted { $0.createdAt > $1.createdAt }
    }

    private func customerName(_ id: UUID) -> String {
        customers.first { $0.id == id }?.displayName ?? "Khách đã xoá/gộp"
    }

    private func orderCode(_ id: UUID?) -> String? {
        guard let id else { return nil }
        return orders.first { $0.id == id }?.shortCode
    }

    var body: some View {
        List {
            if let statusMessage {
                Section { SGCRMStatusBanner(message: statusMessage) }
            }
            if let errorMessage {
                Section { SGErrorBanner(message: errorMessage) }
            }
            Section("Tổng đối soát") {
                SGValueRow(
                    title: "Còn phải thu",
                    value: "\(SGMoneyFormat.vnd(report.outstandingVND)) · \(report.outstandingOrderCount) đơn")
                SGValueRow(
                    title: "Đã nhận một phần",
                    value: "\(report.partialOrderCount) đơn")
                SGValueRow(
                    title: "Tiền chưa gán đơn",
                    value: "\(SGMoneyFormat.vnd(report.unassignedVND)) · \(report.unassignedCount) khoản")
                if report.overpaidVND > 0 {
                    SGValueRow(
                        title: "Khách trả thừa",
                        value: SGMoneyFormat.vnd(report.overpaidVND))
                }
                if report.refundDueVND > 0 {
                    SGValueRow(
                        title: "Đơn huỷ cần hoàn tiền",
                        value: SGMoneyFormat.vnd(report.refundDueVND))
                }
                if report.paidWithoutRecordCount > 0 {
                    SGValueRow(
                        title: "Đã thanh toán chưa có bản ghi tiền",
                        value: "\(report.paidWithoutRecordCount) đơn")
                }
                SGValueRow(
                    title: "COD đã giao chưa thu",
                    value: SGMoneyFormat.vnd(report.codOutstandingVND))
                SGValueRow(
                    title: "COD đang trên đường giao",
                    value: SGMoneyFormat.vnd(report.codInTransitVND))
                Button {
                    exportReconciliation(xlsx: true)
                } label: {
                    Label("Xuất bảng đối soát Excel", systemImage: "tablecells")
                }
                Button {
                    exportReconciliation(xlsx: false)
                } label: {
                    Label("Xuất bảng đối soát CSV", systemImage: "doc.text")
                }
            }
            Section("Tiền chưa gán đơn") {
                if unassigned.isEmpty {
                    SGEmptyState(
                        systemImage: "checkmark.circle",
                        title: "Không có tiền chờ đối soát",
                        message: "Khoản tiền chưa rõ của đơn nào sẽ nằm ở đây để bạn gán.")
                } else {
                    ForEach(unassigned) { payment in
                        unassignedRow(payment)
                    }
                }
            }
            let duplicates = SGReconciler.duplicateGroups(payments: payments)
            if !duplicates.isEmpty {
                Section("Nghi ghi trùng mã giao dịch") {
                    ForEach(Array(duplicates.enumerated()), id: \.offset) { _, group in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(group.first?.reference ?? "")
                                .font(.subheadline).lineLimit(2)
                            Text("\(group.count) bản ghi cùng mã và số tiền \(SGMoneyFormat.vnd(group.first?.amountVND ?? 0)). Kiểm tra sao kê, xoá bản ghi thừa nếu ghi hai lần.")
                                .font(.caption).foregroundColor(.orange)
                        }
                    }
                }
            }
            Section("Đơn cần đối soát") {
                if attentionOrders.isEmpty {
                    Text("Không có đơn nào lệch hoặc còn thiếu tiền.")
                        .font(.subheadline).foregroundColor(.secondary)
                } else {
                    ForEach(attentionOrders) { order in
                        attentionRow(order)
                    }
                }
            }
            Section("Khoản tiền gần đây") {
                if payments.isEmpty {
                    Text("Chưa ghi khoản tiền nào. Bấm dấu + khi thấy tiền vào tài khoản, nhận tiền mặt hoặc hãng trả COD.")
                        .font(.subheadline).foregroundColor(.secondary)
                } else {
                    ForEach(Array(payments.prefix(30))) { payment in
                        Button { editingPayment = payment } label: {
                            SGPaymentRow(
                                payment: payment,
                                orderCode: orderCode(payment.orderID))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Đối soát thanh toán")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showingAdd = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Ghi khoản tiền")
            }
        }
        .sheet(isPresented: $showingAdd) {
            SGPaymentFormView(
                payment: nil, orders: orders, customers: customers,
                payments: payments,
                onCancel: { showingAdd = false }) { payment in
                    handle(onSavePayment(payment))
                }
        }
        .sheet(item: $editingPayment) { payment in
            SGPaymentFormView(
                payment: payment, orders: orders, customers: customers,
                payments: payments,
                onCancel: { editingPayment = nil }) { updated in
                    handle(onSavePayment(updated))
                }
        }
        .sheet(item: $recordingForOrder) { order in
            SGPaymentFormView(
                payment: nil, orders: orders, customers: customers,
                payments: payments, preselectedOrderID: order.id,
                suggestedAmountVND: SGReconciler.summary(
                    order: order, payments: payments).remainingVND,
                onCancel: { recordingForOrder = nil }) { payment in
                    handle(onSavePayment(payment))
                }
        }
        .sheet(isPresented: $showingShareSheet) {
            if let exportURL {
                SGShareSheet(items: [exportURL])
            }
        }
        .confirmationDialog(
            "Xoá bản ghi tiền này?", isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Xoá bản ghi", role: .destructive) {
                if let pendingDelete {
                    handle(onDeletePayment(pendingDelete))
                }
                pendingDelete = nil
            }
            Button("Huỷ", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("Chỉ xoá khi ghi nhầm/trùng. Tiền đã hoàn cho khách hãy ghi khoản hoàn để giữ lịch sử.")
        }
    }

    private func unassignedRow(_ payment: SGPaymentRecord) -> some View {
        let suggestion = SGReconciler.suggestMatch(
            payment: payment, orders: orders, payments: payments)
        return VStack(alignment: .leading, spacing: 6) {
            SGPaymentRow(payment: payment, orderCode: nil)
            Text(suggestion.kind.title)
                .font(.caption.weight(.semibold))
                .foregroundColor(suggestion.kind == .exactCode ? .green : .orange)
            ForEach(suggestion.candidates, id: \.orderID) { candidate in
                if let order = orders.first(where: { $0.id == candidate.orderID }) {
                    Button {
                        var assigned = payment
                        assigned.orderID = order.id
                        handle(onSavePayment(assigned))
                    } label: {
                        Label(
                            "Gán vào \(order.shortCode) · \(customerName(order.customerID))",
                            systemImage: "link")
                            .font(.subheadline)
                    }
                    Text(candidate.reasons.joined(separator: " · "))
                        .font(.caption2).foregroundColor(.secondary)
                }
            }
            HStack(spacing: 16) {
                Button("Chọn đơn khác") { editingPayment = payment }
                    .font(.subheadline)
                Button("Xoá", role: .destructive) { pendingDelete = payment }
                    .font(.subheadline)
            }
        }
        .padding(.vertical, 4)
    }

    private func attentionRow(_ order: SGOrder) -> some View {
        let summary = SGReconciler.summary(order: order, payments: payments)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(order.shortCode) · \(customerName(order.customerID))")
                    .font(.headline).lineLimit(2)
                Spacer()
                Text(SGMoneyFormat.vnd(order.totalVND)).font(.headline)
            }
            Text(summary.status.title)
                .font(.caption.weight(.semibold))
                .foregroundColor(summary.status.needsAttention ? .orange : .secondary)
            if summary.remainingVND > 0 {
                Text("Đã nhận \(SGMoneyFormat.vnd(summary.netVND)), còn thiếu \(SGMoneyFormat.vnd(summary.remainingVND))")
                    .font(.caption).foregroundColor(.secondary)
            }
            if summary.overpaidVND > 0 {
                Text("Trả thừa \(SGMoneyFormat.vnd(summary.overpaidVND))")
                    .font(.caption).foregroundColor(.orange)
            }
            Button("Ghi khoản tiền cho đơn này") { recordingForOrder = order }
                .font(.subheadline)
        }
        .padding(.vertical, 4)
    }

    @discardableResult
    private func handle(_ result: SGCRMActionResult) -> SGCRMActionResult {
        if result.isError {
            errorMessage = result.message
            statusMessage = nil
        } else {
            statusMessage = result.message ?? "Đã cập nhật đối soát."
            errorMessage = nil
        }
        return result
    }

    private func exportReconciliation(xlsx: Bool) {
        let data = xlsx
            ? SGReconciler.exportXLSX(
                orders: orders, payments: payments, shipments: shipments,
                customers: customers)
            : Data(SGReconciler.exportCSV(
                orders: orders, payments: payments, shipments: shipments,
                customers: customers).utf8)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(xlsx ? "doi-soat.xlsx" : "doi-soat.csv")
        do {
            try data.write(to: url, options: [.atomic])
            exportURL = url
            showingShareSheet = true
            errorMessage = nil
        } catch {
            errorMessage = "Không tạo được file đối soát: \(error.localizedDescription)"
        }
    }
}

// MARK: - Màn hình vận chuyển

struct SGShipmentsView: View {
    @Binding var orders: [SGOrder]
    @Binding var payments: [SGPaymentRecord]
    @Binding var shipments: [SGShipment]
    let customers: [SGCustomer]
    let onSaveShipment: (SGShipment) -> SGCRMActionResult
    let onDeleteShipment: (SGShipment) -> SGCRMActionResult
    @State private var filter = "active"
    @State private var searchText = ""
    @State private var editingShipment: SGShipment?
    @State private var pendingDelete: SGShipment?
    @State private var copiedCode: String?
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private func order(for shipment: SGShipment) -> SGOrder? {
        orders.first { $0.id == shipment.orderID }
    }

    private func customerName(_ id: UUID) -> String {
        customers.first { $0.id == id }?.displayName ?? "Khách đã xoá/gộp"
    }

    private var filtered: [SGShipment] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return shipments.filter { shipment in
            let matchesFilter: Bool
            switch filter {
            case "active":
                matchesFilter = shipment.status.isActive
                    || shipment.status == .preparing
            case "delivered":
                matchesFilter = shipment.status == .delivered
            case "problem":
                matchesFilter = shipment.status == .deliveryFailed
                    || shipment.status == .returned
            default:
                matchesFilter = true
            }
            guard matchesFilter else { return false }
            guard !query.isEmpty else { return true }
            let order = order(for: shipment)
            return shipment.trackingCode.lowercased().contains(query)
                || shipment.carrierTitle.lowercased().contains(query)
                || (order?.shortCode.lowercased().contains(query) ?? false)
                || (order.map { customerName($0.customerID).lowercased()
                    .contains(query) } ?? false)
        }
    }

    var body: some View {
        List {
            if let statusMessage {
                Section { SGCRMStatusBanner(message: statusMessage) }
            }
            if let errorMessage {
                Section { SGErrorBanner(message: errorMessage) }
            }
            Section {
                Picker("Lọc kiện", selection: $filter) {
                    Text("Đang giao").tag("active")
                    Text("Đã giao").tag("delivered")
                    Text("Có vấn đề").tag("problem")
                    Text("Tất cả").tag("all")
                }
                .pickerStyle(.segmented)
            }
            Section("Kiện hàng") {
                if filtered.isEmpty {
                    SGEmptyState(
                        systemImage: "shippingbox",
                        title: "Chưa có kiện nào",
                        message: "Thêm vận đơn trong chi tiết đơn hàng khi đóng gói/bàn giao hãng.")
                } else {
                    ForEach(filtered) { shipment in
                        shipmentRow(shipment)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Vận chuyển & mã vận đơn")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Tìm mã vận đơn, hãng, mã đơn, khách")
        .sheet(item: $editingShipment) { shipment in
            if let order = order(for: shipment) {
                SGShipmentFormView(
                    shipment: shipment, order: order,
                    onCancel: { editingShipment = nil }) { updated in
                        handle(onSaveShipment(updated))
                    }
            }
        }
        .confirmationDialog(
            "Xoá vận đơn này?", isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Xoá vận đơn", role: .destructive) {
                if let pendingDelete {
                    handle(onDeleteShipment(pendingDelete))
                }
                pendingDelete = nil
            }
            Button("Huỷ", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("Chỉ kiện đang đóng gói hoặc đã huỷ mới xoá được.")
        }
    }

    private func shipmentRow(_ shipment: SGShipment) -> some View {
        let order = order(for: shipment)
        return VStack(alignment: .leading, spacing: 6) {
            Button { editingShipment = shipment } label: {
                SGShipmentRow(
                    shipment: shipment, orderCode: order?.shortCode,
                    customerName: order.map { customerName($0.customerID) })
            }
            .buttonStyle(.plain)
            HStack(spacing: 16) {
                if !shipment.trackingCode.isEmpty {
                    Button {
                        UIPasteboard.general.string = shipment.trackingCode
                        copiedCode = shipment.trackingCode
                    } label: {
                        Label(
                            copiedCode == shipment.trackingCode
                                ? "Đã sao chép mã" : "Sao chép mã vận đơn",
                            systemImage: "doc.on.doc")
                            .font(.subheadline)
                    }
                }
                if shipment.status == .preparing || shipment.status == .cancelled {
                    Button("Xoá", role: .destructive) {
                        pendingDelete = shipment
                    }
                    .font(.subheadline)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @discardableResult
    private func handle(_ result: SGCRMActionResult) -> SGCRMActionResult {
        if result.isError {
            errorMessage = result.message
            statusMessage = nil
        } else {
            statusMessage = result.message ?? "Đã cập nhật vận đơn."
            errorMessage = nil
        }
        return result
    }
}
