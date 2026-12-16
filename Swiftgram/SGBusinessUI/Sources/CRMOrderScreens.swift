import SwiftUI
import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SGBusinessCore
import SGAIEngine

// MARK: - Đơn hàng & VietQR

struct SGCRMStatusBanner: View {
    let message: String
    var isError = false
    var body: some View {
        Label(
            message,
            systemImage: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
            .font(.subheadline)
            .foregroundColor(isError ? .orange : .green)
            .accessibilityElement(children: .combine)
    }
}

enum SGCRMMoneyInput {
    static func parse(_ text: String) -> Int? {
        let digits = text.filter { $0.isNumber }
        guard !digits.isEmpty, digits.count <= 15 else { return nil }
        return Int(digits)
    }

    static func text(_ value: Int) -> String {
        value == 0 ? "" : String(value)
    }
}

enum SGCRMDateText {
    static func short(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "vi_VN")
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

public struct SGOrdersView: View {
    @Binding var orders: [SGOrder]
    let customers: [SGCustomer]
    @Binding var catalog: SGShopCatalog
    @Binding var bankAccount: SGBankAccountConfig
    var onSaveOrder: ((SGOrder) -> SGCRMActionResult)?
    var onDeleteOrder: ((UUID) -> SGCRMActionResult)?
    var onSaveBankAccount: ((SGBankAccountConfig) -> String?)?

    @State private var filter = "open"
    @State private var showingAdd = false
    @State private var selectedOrder: SGOrder?
    @State private var showingBankAccount = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    public init(
        orders: Binding<[SGOrder]>, customers: [SGCustomer],
        catalog: Binding<SGShopCatalog>, bankAccount: Binding<SGBankAccountConfig>,
        onSaveOrder: ((SGOrder) -> SGCRMActionResult)? = nil,
        onDeleteOrder: ((UUID) -> SGCRMActionResult)? = nil,
        onSaveBankAccount: ((SGBankAccountConfig) -> String?)? = nil
    ) {
        _orders = orders
        self.customers = customers
        _catalog = catalog
        _bankAccount = bankAccount
        self.onSaveOrder = onSaveOrder
        self.onDeleteOrder = onDeleteOrder
        self.onSaveBankAccount = onSaveBankAccount
    }

    private var filtered: [SGOrder] {
        let sorted = orders.sorted { $0.createdAt > $1.createdAt }
        switch filter {
        case "open": return sorted.filter { $0.state.isOpen }
        case "awaiting": return sorted.filter { $0.state == .awaitingPayment }
        case "done": return sorted.filter { !$0.state.isOpen }
        default: return sorted
        }
    }

    private var revenueToday: Int {
        orders.filter {
            $0.state.countsAsRevenue && Calendar.current.isDateInToday($0.updatedAt)
        }.reduce(0) { $0 + $1.totalVND }
    }

    public var body: some View {
        List {
            if let statusMessage {
                Section { SGCRMStatusBanner(message: statusMessage) }
            }
            if let errorMessage {
                Section { SGErrorBanner(message: errorMessage) }
            }
            Section("Hôm nay") {
                SGValueRow(title: "Doanh thu đã thu", value: SGMoneyFormat.vnd(revenueToday))
                SGValueRow(
                    title: "Đơn chờ thanh toán",
                    value: "\(orders.filter { $0.state == .awaitingPayment }.count)")
                Button {
                    showingBankAccount = true
                } label: {
                    SGMenuRow(
                        systemImage: "qrcode", color: .green,
                        title: "Tài khoản nhận VietQR",
                        value: bankAccount.isConfigured
                            ? "···\(String(bankAccount.accountNumber.suffix(4)))"
                            : "Chưa cấu hình")
                }
                .buttonStyle(.plain)
            }
            Section {
                Picker("Lọc đơn", selection: $filter) {
                    Text("Đang xử lý").tag("open")
                    Text("Chờ thanh toán").tag("awaiting")
                    Text("Đã xong").tag("done")
                    Text("Tất cả").tag("all")
                }
                .pickerStyle(.segmented)
            }
            Section("Đơn hàng") {
                if customers.isEmpty {
                    SGEmptyState(
                        systemImage: "person.crop.circle.badge.plus",
                        title: "Chưa có khách hàng",
                        message: "Thêm khách trong CRM trước khi tạo đơn.")
                } else if filtered.isEmpty {
                    SGEmptyState(
                        systemImage: "cart",
                        title: "Chưa có đơn nào",
                        message: "Bấm dấu + để tạo đơn đầu tiên.")
                } else {
                    ForEach(filtered) { order in
                        Button { selectedOrder = order } label: {
                            SGOrderRow(order: order, customerName: customerName(order.customerID))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Đơn hàng & VietQR")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showingAdd = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Tạo đơn hàng")
                    .disabled(customers.isEmpty)
            }
        }
        .sheet(isPresented: $showingAdd) {
            SGOrderFormView(
                order: nil, customers: customers, products: catalog.products,
                onCancel: { showingAdd = false }) { order in
                    save(order)
                }
        }
        .sheet(item: $selectedOrder) { order in
            SGOrderDetailView(
                order: order, customerName: customerName(order.customerID),
                customers: customers, products: catalog.products,
                bankAccount: bankAccount,
                onSave: { save($0) },
                onDelete: { delete($0) },
                onClose: { selectedOrder = nil })
        }
        .sheet(isPresented: $showingBankAccount) {
            SGBankAccountFormView(
                config: bankAccount,
                onCancel: { showingBankAccount = false }) { config in
                    guard let onSaveBankAccount else {
                        return "Chưa nối lưu tài khoản nhận tiền."
                    }
                    if let error = onSaveBankAccount(config) { return error }
                    bankAccount = SGBankAccountConfig(
                        bankBIN: config.bankBIN, accountNumber: config.accountNumber,
                        accountName: config.accountName)
                    statusMessage = "Đã lưu tài khoản nhận VietQR."
                    errorMessage = nil
                    return nil
                }
        }
    }

    private func customerName(_ id: UUID) -> String {
        customers.first { $0.id == id }?.displayName ?? "Khách đã xoá/gộp"
    }

    /// Lưu qua tầng app rồi đồng bộ danh sách + tồn kho hiển thị theo
    /// đúng lần trừ/hoàn kho mà tầng app đã thực hiện.
    private func save(_ rawOrder: SGOrder) -> SGCRMActionResult {
        guard let onSaveOrder else {
            return .failure("Chưa nối lưu đơn hàng nên đơn chưa được lưu.")
        }
        let existing = orders.first { $0.id == rawOrder.id }
        var order = rawOrder
        order.stockApplied = order.state.countsAsRevenue
        order.updatedAt = Date()
        let result = onSaveOrder(order)
        guard !result.isError else { return result }
        let wasApplied = existing?.stockApplied ?? false
        if order.stockApplied, !wasApplied {
            adjustLocalStock(order: order, delta: -1)
        } else if !order.stockApplied, wasApplied {
            adjustLocalStock(order: order, delta: 1)
        }
        if let index = orders.firstIndex(where: { $0.id == order.id }) {
            orders[index] = order
        } else {
            orders.insert(order, at: 0)
        }
        statusMessage = "Đã lưu đơn \(order.shortCode) · \(order.state.title)."
        errorMessage = nil
        return result
    }

    private func delete(_ order: SGOrder) -> SGCRMActionResult {
        guard let onDeleteOrder else {
            return .failure("Chưa nối xoá đơn hàng.")
        }
        let result = onDeleteOrder(order.id)
        guard !result.isError else { return result }
        if order.stockApplied {
            adjustLocalStock(order: order, delta: 1)
        }
        orders.removeAll { $0.id == order.id }
        statusMessage = "Đã xoá đơn \(order.shortCode)."
        errorMessage = nil
        return result
    }

    private func adjustLocalStock(order: SGOrder, delta: Int) {
        var quantities: [String: Int] = [:]
        for item in order.items where !item.productID.isEmpty {
            quantities[item.productID, default: 0] += item.quantity
        }
        for index in catalog.products.indices {
            guard let stock = catalog.products[index].stock,
                  let quantity = quantities[catalog.products[index].id] else { continue }
            catalog.products[index].stock = max(0, stock + delta * quantity)
        }
    }
}

struct SGOrderRow: View {
    let order: SGOrder
    let customerName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(order.shortCode) · \(customerName)")
                    .font(.headline).lineLimit(2)
                Spacer()
                Text(SGMoneyFormat.vnd(order.totalVND))
                    .font(.headline)
            }
            HStack(spacing: 8) {
                Text(order.state.title)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(stateColor)
                Text(order.items.map { "\($0.name) ×\($0.quantity)" }.joined(separator: ", "))
                    .font(.caption).foregroundColor(.secondary).lineLimit(2)
            }
            Text(SGCRMDateText.short(order.createdAt))
                .font(.caption2).foregroundColor(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var stateColor: Color {
        switch order.state {
        case .draft: return .secondary
        case .awaitingPayment: return .orange
        case .paid, .shipped: return .blue
        case .delivered: return .green
        case .cancelled: return .red
        }
    }
}

// MARK: - Chi tiết đơn + mã VietQR

struct SGOrderDetailView: View {
    @State private var order: SGOrder
    let customerName: String
    let customers: [SGCustomer]
    let products: [SGProduct]
    let bankAccount: SGBankAccountConfig
    let onSave: (SGOrder) -> SGCRMActionResult
    let onDelete: (SGOrder) -> SGCRMActionResult
    let onClose: () -> Void
    @State private var showingEdit = false
    @State private var confirmingDelete = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var copied = false

    init(
        order: SGOrder, customerName: String, customers: [SGCustomer],
        products: [SGProduct], bankAccount: SGBankAccountConfig,
        onSave: @escaping (SGOrder) -> SGCRMActionResult,
        onDelete: @escaping (SGOrder) -> SGCRMActionResult,
        onClose: @escaping () -> Void
    ) {
        _order = State(initialValue: order)
        self.customerName = customerName
        self.customers = customers
        self.products = products
        self.bankAccount = bankAccount
        self.onSave = onSave
        self.onDelete = onDelete
        self.onClose = onClose
    }

    private var vietQRPayload: String? {
        bankAccount.vietQRPayload(for: order)
    }

    var body: some View {
        NavigationView {
            List {
                if let statusMessage {
                    Section { SGCRMStatusBanner(message: statusMessage) }
                }
                if let errorMessage {
                    Section { SGErrorBanner(message: errorMessage) }
                }
                Section("Đơn \(order.shortCode)") {
                    SGValueRow(title: "Khách hàng", value: customerName)
                    SGValueRow(title: "Trạng thái", value: order.state.title)
                    SGValueRow(title: "Ngày tạo", value: SGCRMDateText.short(order.createdAt))
                    if !order.note.isEmpty {
                        SGValueRow(title: "Ghi chú", value: order.note)
                    }
                }
                Section("Sản phẩm") {
                    ForEach(Array(order.items.enumerated()), id: \.offset) { _, item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                Text("\(SGMoneyFormat.vnd(item.unitPriceVND)) × \(item.quantity)")
                                    .font(.caption).foregroundColor(.secondary)
                            }
                            Spacer()
                            Text(SGMoneyFormat.vnd(item.totalVND))
                        }
                    }
                    if order.shippingVND > 0 {
                        SGValueRow(title: "Phí giao hàng", value: SGMoneyFormat.vnd(order.shippingVND))
                    }
                    if order.discountVND > 0 {
                        SGValueRow(title: "Giảm giá", value: "−\(SGMoneyFormat.vnd(order.discountVND))")
                    }
                    HStack {
                        Text("Tổng thanh toán").font(.headline)
                        Spacer()
                        Text(SGMoneyFormat.vnd(order.totalVND)).font(.headline)
                    }
                }
                if order.state == .awaitingPayment || order.state == .draft {
                    Section("Thanh toán VietQR") {
                        if let payload = vietQRPayload {
                            SGVietQRCodeView(payload: payload)
                                .frame(maxWidth: .infinity)
                            SGValueRow(title: "Số tiền", value: SGMoneyFormat.vnd(order.totalVND))
                            SGValueRow(title: "Nội dung chuyển khoản", value: order.shortCode)
                            if !bankAccount.accountName.isEmpty {
                                SGValueRow(title: "Người nhận", value: bankAccount.accountName)
                            }
                            Button {
                                UIPasteboard.general.string = payload
                                copied = true
                            } label: {
                                Label(
                                    copied ? "Đã sao chép mã VietQR" : "Sao chép mã VietQR",
                                    systemImage: copied ? "checkmark" : "doc.on.doc")
                            }
                            Text("Khách quét mã bằng ứng dụng ngân hàng. Kiểm tra tiền đã vào tài khoản trước khi bấm “Đã thanh toán”.")
                                .font(.caption).foregroundColor(.secondary)
                        } else {
                            Label(
                                "Chưa cấu hình tài khoản nhận VietQR hoặc tổng đơn bằng 0 nên chưa tạo được mã.",
                                systemImage: "qrcode")
                                .font(.subheadline).foregroundColor(.orange)
                        }
                    }
                }
                Section("Cập nhật trạng thái") {
                    ForEach(nextStates, id: \.rawValue) { state in
                        Button {
                            transition(to: state)
                        } label: {
                            Label(stateActionTitle(state), systemImage: stateActionIcon(state))
                                .foregroundColor(state == .cancelled ? .red : .accentColor)
                        }
                    }
                    if nextStates.isEmpty {
                        Text("Đơn đã kết thúc, không đổi trạng thái nữa.")
                            .font(.subheadline).foregroundColor(.secondary)
                    }
                    if order.state.allowsItemEditing {
                        Button { showingEdit = true } label: {
                            Label("Sửa đơn", systemImage: "pencil")
                        }
                    }
                    if !order.state.countsAsRevenue {
                        Button(role: .destructive) {
                            confirmingDelete = true
                        } label: {
                            Label("Xoá đơn", systemImage: "trash")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(order.shortCode)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { onClose() }
                }
            }
            .sheet(isPresented: $showingEdit) {
                SGOrderFormView(
                    order: order, customers: customers, products: products,
                    onCancel: { showingEdit = false }) { updated in
                        let result = onSave(updated)
                        if !result.isError {
                            order = updated
                            statusMessage = "Đã cập nhật đơn \(updated.shortCode)."
                            errorMessage = nil
                        }
                        return result
                    }
            }
            .confirmationDialog(
                "Xoá đơn \(order.shortCode)?", isPresented: $confirmingDelete,
                titleVisibility: .visible
            ) {
                Button("Xoá đơn", role: .destructive) {
                    let result = onDelete(order)
                    if result.isError {
                        errorMessage = result.message
                    } else {
                        onClose()
                    }
                }
                Button("Huỷ", role: .cancel) {}
            } message: {
                Text("Đơn sẽ bị xoá khỏi danh sách. Nếu khách đã thanh toán, hãy huỷ đơn thay vì xoá.")
            }
        }
        .navigationViewStyle(.stack)
    }

    private var nextStates: [SGOrderState] {
        let all: [SGOrderState] = [.draft, .awaitingPayment, .paid, .shipped, .delivered, .cancelled]
        return all.filter { $0 != order.state && order.state.canTransition(to: $0) }
    }

    private func stateActionTitle(_ state: SGOrderState) -> String {
        switch state {
        case .draft: return "Đưa về đang soạn"
        case .awaitingPayment: return "Chờ khách thanh toán"
        case .paid: return "Đã nhận thanh toán"
        case .shipped: return "Bắt đầu giao hàng"
        case .delivered: return "Đã giao xong"
        case .cancelled: return "Huỷ đơn"
        }
    }

    private func stateActionIcon(_ state: SGOrderState) -> String {
        switch state {
        case .draft: return "pencil"
        case .awaitingPayment: return "qrcode"
        case .paid: return "checkmark.circle"
        case .shipped: return "shippingbox"
        case .delivered: return "checkmark.seal"
        case .cancelled: return "xmark.circle"
        }
    }

    private func transition(to state: SGOrderState) {
        var updated = order
        updated.state = state
        updated.updatedAt = Date()
        let result = onSave(updated)
        if result.isError {
            errorMessage = result.message ?? "Chưa cập nhật được trạng thái đơn."
            statusMessage = nil
        } else {
            order = updated
            statusMessage = "Đơn \(order.shortCode): \(state.title)."
            errorMessage = nil
            copied = false
        }
    }
}

struct SGVietQRCodeView: View {
    let payload: String

    var body: some View {
        if let image = Self.qrImage(payload: payload) {
            Image(uiImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .frame(width: 220, height: 220)
                .padding(12)
                .background(Color.white)
                .cornerRadius(12)
                .accessibilityLabel("Mã VietQR thanh toán")
        } else {
            Label("Không tạo được hình mã QR trên máy này.", systemImage: "qrcode")
                .foregroundColor(.orange)
        }
    }

    private static func qrImage(payload: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cgImage = CIContext().createCGImage(scaled, from: scaled.extent)
        else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

// MARK: - Form đơn hàng

struct SGOrderItemDraft: Identifiable {
    let id = UUID()
    var productID = ""
    var name = ""
    var priceText = ""
    var quantity = 1
}

struct SGOrderFormView: View {
    let order: SGOrder?
    let customers: [SGCustomer]
    let products: [SGProduct]
    var onCancel: (() -> Void)?
    let onSave: (SGOrder) -> SGCRMActionResult
    @Environment(\.dismiss) private var dismiss
    @State private var customerID: String
    @State private var items: [SGOrderItemDraft]
    @State private var shippingText: String
    @State private var discountText: String
    @State private var state: SGOrderState
    @State private var note: String
    @State private var errorMessage: String?

    init(
        order: SGOrder?, customers: [SGCustomer], products: [SGProduct],
        onCancel: (() -> Void)? = nil,
        onSave: @escaping (SGOrder) -> SGCRMActionResult
    ) {
        self.order = order
        self.customers = customers
        self.products = products
        self.onCancel = onCancel
        self.onSave = onSave
        _customerID = State(initialValue: order?.customerID.uuidString
            ?? customers.first?.id.uuidString ?? "")
        _items = State(initialValue: order?.items.map {
            SGOrderItemDraft(
                productID: $0.productID, name: $0.name,
                priceText: SGCRMMoneyInput.text($0.unitPriceVND), quantity: max(1, $0.quantity))
        } ?? [SGOrderItemDraft()])
        _shippingText = State(initialValue: SGCRMMoneyInput.text(order?.shippingVND ?? 0))
        _discountText = State(initialValue: SGCRMMoneyInput.text(order?.discountVND ?? 0))
        _state = State(initialValue: order?.state ?? .awaitingPayment)
        _note = State(initialValue: order?.note ?? "")
    }

    private var totalVND: Int {
        let itemsTotal = items.reduce(0) {
            $0 + (SGCRMMoneyInput.parse($1.priceText) ?? 0) * $1.quantity
        }
        let shipping = SGCRMMoneyInput.parse(shippingText) ?? 0
        let discount = SGCRMMoneyInput.parse(discountText) ?? 0
        return max(0, itemsTotal + shipping - discount)
    }

    var body: some View {
        NavigationView {
            Form {
                if let errorMessage { SGErrorBanner(message: errorMessage) }
                Section("Khách hàng") {
                    Picker("Khách", selection: $customerID) {
                        ForEach(customers) { customer in
                            Text(customer.displayName).tag(customer.id.uuidString)
                        }
                    }
                }
                Section("Sản phẩm") {
                    ForEach($items) { $item in
                        VStack(alignment: .leading, spacing: 8) {
                            if !products.isEmpty {
                                Picker("Chọn từ catalog", selection: $item.productID) {
                                    Text("Nhập tay").tag("")
                                    ForEach(products) { product in
                                        Text("\(product.name) · \(SGMoneyFormat.vnd(product.priceVND))")
                                            .tag(product.id)
                                    }
                                }
                                .onChange(of: item.wrappedValue.productID) { productID in
                                    guard let product = products.first(where: { $0.id == productID })
                                    else { return }
                                    item.name = product.name
                                    item.priceText = String(product.priceVND)
                                }
                            }
                            TextField("Tên sản phẩm", text: $item.name)
                            HStack {
                                TextField("Giá (đ)", text: $item.priceText)
                                    .keyboardType(.numberPad)
                                Stepper("Số lượng: \(item.quantity)", value: $item.quantity, in: 1...999)
                            }
                            if items.count > 1 {
                                Button(role: .destructive) {
                                    let draftID = item.wrappedValue.id
                                    items.removeAll { $0.id == draftID }
                                } label: {
                                    Label("Bỏ sản phẩm này", systemImage: "minus.circle")
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    Button {
                        items.append(SGOrderItemDraft())
                    } label: {
                        Label("Thêm sản phẩm", systemImage: "plus.circle")
                    }
                    if products.isEmpty {
                        Text("Chưa có sản phẩm trong catalog. Bạn vẫn nhập tay được; thêm catalog để AI báo đúng giá/tồn kho.")
                            .font(.caption).foregroundColor(.secondary)
                    }
                }
                Section("Thanh toán") {
                    TextField("Phí giao hàng (đ)", text: $shippingText)
                        .keyboardType(.numberPad)
                    TextField("Giảm giá (đ)", text: $discountText)
                        .keyboardType(.numberPad)
                    Picker("Trạng thái", selection: $state) {
                        ForEach(allowedStates, id: \.rawValue) { value in
                            Text(value.title).tag(value)
                        }
                    }
                    TextField("Ghi chú (không bắt buộc)", text: $note)
                    HStack {
                        Text("Tổng thanh toán").font(.headline)
                        Spacer()
                        Text(SGMoneyFormat.vnd(totalVND)).font(.headline)
                    }
                }
            }
            .navigationTitle(order == nil ? "Tạo đơn hàng" : "Sửa đơn \(order?.shortCode ?? "")")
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

    private var allowedStates: [SGOrderState] {
        let all: [SGOrderState] = [.draft, .awaitingPayment, .paid, .shipped, .delivered, .cancelled]
        guard let order else { return [.draft, .awaitingPayment, .paid] }
        return all.filter { order.state.canTransition(to: $0) }
    }

    private func close() {
        if let onCancel { onCancel() } else { dismiss() }
    }

    private func save() {
        guard let customerUUID = UUID(uuidString: customerID) else {
            errorMessage = "Chọn khách hàng cho đơn trước khi lưu."
            return
        }
        var orderItems: [SGOrderItem] = []
        for item in items {
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                errorMessage = "Có sản phẩm chưa có tên."
                return
            }
            guard let price = SGCRMMoneyInput.parse(item.priceText) else {
                errorMessage = "Nhập giá cho “\(name)” bằng số tiền, ví dụ 250000."
                return
            }
            orderItems.append(SGOrderItem(
                productID: item.productID, name: name,
                unitPriceVND: price, quantity: item.quantity))
        }
        let shipping = shippingText.isEmpty ? 0 : SGCRMMoneyInput.parse(shippingText)
        let discount = discountText.isEmpty ? 0 : SGCRMMoneyInput.parse(discountText)
        guard let shipping, let discount else {
            errorMessage = "Phí giao hàng và giảm giá phải là số tiền."
            return
        }
        let now = Date()
        let value = SGOrder(
            id: order?.id ?? UUID(), customerID: customerUUID, items: orderItems,
            shippingVND: shipping, discountVND: discount, state: state,
            createdAt: order?.createdAt ?? now, updatedAt: now,
            stockApplied: order?.stockApplied ?? false, note: note)
        if let error = value.validationError {
            errorMessage = error
            return
        }
        let result = onSave(value)
        if result.isError {
            errorMessage = result.message ?? "Chưa lưu được đơn hàng."
            return
        }
        close()
    }
}

// MARK: - Tài khoản nhận VietQR

struct SGBankAccountFormView: View {
    var onCancel: (() -> Void)?
    let onSave: (SGBankAccountConfig) -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var bankBIN: String
    @State private var accountNumber: String
    @State private var accountName: String
    @State private var errorMessage: String?

    init(
        config: SGBankAccountConfig,
        onCancel: (() -> Void)? = nil,
        onSave: @escaping (SGBankAccountConfig) -> String?
    ) {
        self.onCancel = onCancel
        self.onSave = onSave
        _bankBIN = State(initialValue: config.bankBIN)
        _accountNumber = State(initialValue: config.accountNumber)
        _accountName = State(initialValue: config.accountName)
    }

    var body: some View {
        NavigationView {
            Form {
                if let errorMessage { SGErrorBanner(message: errorMessage) }
                Section("Tài khoản nhận tiền") {
                    TextField("Mã ngân hàng BIN, 6 chữ số", text: $bankBIN)
                        .keyboardType(.numberPad)
                    TextField("Số tài khoản nhận tiền", text: $accountNumber)
                        .keyboardType(.numberPad)
                        .textInputAutocapitalization(.characters)
                    TextField("Tên chủ tài khoản", text: $accountName)
                        .textInputAutocapitalization(.characters)
                }
                Section {
                    Text("Mã BIN là mã 6 chữ số của ngân hàng theo chuẩn VietQR, không phải mã ngân hàng trên thẻ. Nếu chưa chắc, kiểm tra trong ứng dụng ngân hàng hoặc hỏi ngân hàng trước khi gửi mã cho khách. Không nhập mật khẩu hay mã OTP vào đây.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .navigationTitle("Tài khoản nhận VietQR")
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
        let config = SGBankAccountConfig(
            bankBIN: bankBIN, accountNumber: accountNumber, accountName: accountName)
        if let error = config.validationError {
            errorMessage = error
            return
        }
        if let error = onSave(config) {
            errorMessage = error
            return
        }
        close()
    }
}
