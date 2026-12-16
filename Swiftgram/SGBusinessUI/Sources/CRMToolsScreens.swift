import SwiftUI
import UIKit
import UniformTypeIdentifiers
import SGBusinessCore
import SGAIEngine

// MARK: - Lịch hẹn & nhắc việc

public struct SGAppointmentsView: View {
    @Binding var appointments: [SGAppointment]
    let customers: [SGCustomer]
    var onSaveAppointment: ((SGAppointment) async -> SGCRMActionResult)?
    var onDeleteAppointment: ((UUID) -> SGCRMActionResult)?

    @State private var filter = "upcoming"
    @State private var showingAdd = false
    @State private var editing: SGAppointment?
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var isSaving = false

    public init(
        appointments: Binding<[SGAppointment]>, customers: [SGCustomer],
        onSaveAppointment: ((SGAppointment) async -> SGCRMActionResult)? = nil,
        onDeleteAppointment: ((UUID) -> SGCRMActionResult)? = nil
    ) {
        _appointments = appointments
        self.customers = customers
        self.onSaveAppointment = onSaveAppointment
        self.onDeleteAppointment = onDeleteAppointment
    }

    private var filtered: [SGAppointment] {
        let now = Date()
        let sorted = appointments.sorted {
            if $0.isDone != $1.isDone { return !$0.isDone }
            return $0.dueAt < $1.dueAt
        }
        switch filter {
        case "upcoming": return sorted.filter { !$0.isDone && $0.dueAt >= now }
        case "overdue": return sorted.filter { $0.isOverdue(now: now) }
        case "done": return sorted.filter { $0.isDone }
        default: return sorted
        }
    }

    public var body: some View {
        List {
            if let statusMessage {
                Section { SGCRMStatusBanner(message: statusMessage) }
            }
            if let errorMessage {
                Section { SGErrorBanner(message: errorMessage) }
            }
            Section {
                Picker("Lọc lịch", selection: $filter) {
                    Text("Sắp tới").tag("upcoming")
                    Text("Quá hạn").tag("overdue")
                    Text("Đã xong").tag("done")
                    Text("Tất cả").tag("all")
                }
                .pickerStyle(.segmented)
                Text("Ứng dụng nhắc trên máy trước giờ hẹn. Nếu chưa cấp quyền thông báo, lịch vẫn được lưu và hiện trong danh sách này.")
                    .font(.caption).foregroundColor(.secondary)
            }
            Section("Lịch hẹn") {
                if customers.isEmpty {
                    SGEmptyState(
                        systemImage: "person.crop.circle.badge.plus",
                        title: "Chưa có khách hàng",
                        message: "Thêm khách trong CRM trước khi tạo lịch hẹn.")
                } else if filtered.isEmpty {
                    SGEmptyState(
                        systemImage: "calendar",
                        title: "Chưa có lịch nào",
                        message: "Bấm dấu + để tạo lịch hẹn/nhắc việc.")
                } else {
                    ForEach(filtered) { appointment in
                        HStack(spacing: 12) {
                            Button {
                                toggleDone(appointment)
                            } label: {
                                Image(systemName: appointment.isDone
                                    ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(appointment.isDone ? .green : .secondary)
                                    .font(.title3)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(appointment.isDone
                                ? "Đánh dấu chưa xong" : "Đánh dấu đã xong")
                            Button { editing = appointment } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(appointment.isDone
                                        ? "Đã xong · \(appointment.title)" : appointment.title)
                                        .font(.headline)
                                        .foregroundColor(appointment.isDone ? .secondary : .primary)
                                        .lineLimit(2)
                                    Text("\(customerName(appointment.customerID)) · \(SGCRMDateText.short(appointment.dueAt))")
                                        .font(.caption)
                                        .foregroundColor(appointment.isOverdue() ? .red : .secondary)
                                    if appointment.isOverdue() {
                                        Text("Đã quá hạn").font(.caption.weight(.semibold))
                                            .foregroundColor(.red)
                                    } else if !appointment.isDone {
                                        Text(remindText(appointment.remindMinutesBefore))
                                            .font(.caption2).foregroundColor(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Lịch hẹn & nhắc việc")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showingAdd = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Tạo lịch hẹn")
                    .disabled(customers.isEmpty || isSaving)
            }
        }
        .sheet(isPresented: $showingAdd) {
            SGAppointmentFormView(
                appointment: nil, customers: customers,
                onCancel: { showingAdd = false },
                onSave: { await save($0) },
                onDelete: nil)
        }
        .sheet(item: $editing) { appointment in
            SGAppointmentFormView(
                appointment: appointment, customers: customers,
                onCancel: { editing = nil },
                onSave: { await save($0) },
                onDelete: { delete($0) })
        }
    }

    private func customerName(_ id: UUID) -> String {
        customers.first { $0.id == id }?.displayName ?? "Khách đã xoá/gộp"
    }

    private func remindText(_ minutes: Int) -> String {
        switch minutes {
        case 0: return "Nhắc đúng giờ hẹn"
        case 60: return "Nhắc trước 1 giờ"
        case 1440: return "Nhắc trước 1 ngày"
        default: return "Nhắc trước \(minutes) phút"
        }
    }

    @MainActor
    private func save(_ appointment: SGAppointment) async -> SGCRMActionResult {
        guard let onSaveAppointment else {
            return .failure("Chưa nối lưu lịch hẹn nên lịch chưa được lưu.")
        }
        let result = await onSaveAppointment(appointment)
        guard !result.isError else { return result }
        if let index = appointments.firstIndex(where: { $0.id == appointment.id }) {
            appointments[index] = appointment
        } else {
            appointments.append(appointment)
        }
        statusMessage = result.message ?? "Đã lưu lịch hẹn “\(appointment.title)”."
        errorMessage = nil
        return result
    }

    private func toggleDone(_ appointment: SGAppointment) {
        var updated = appointment
        updated.isDone.toggle()
        updated.updatedAt = Date()
        isSaving = true
        Task {
            let result = await save(updated)
            await MainActor.run {
                isSaving = false
                if result.isError {
                    errorMessage = result.message ?? "Chưa cập nhật được lịch hẹn."
                    statusMessage = nil
                }
            }
        }
    }

    private func delete(_ appointment: SGAppointment) -> SGCRMActionResult {
        guard let onDeleteAppointment else {
            return .failure("Chưa nối xoá lịch hẹn.")
        }
        let result = onDeleteAppointment(appointment.id)
        guard !result.isError else { return result }
        appointments.removeAll { $0.id == appointment.id }
        statusMessage = "Đã xoá lịch hẹn “\(appointment.title)”."
        errorMessage = nil
        return result
    }
}

struct SGAppointmentFormView: View {
    let appointment: SGAppointment?
    let customers: [SGCustomer]
    var onCancel: (() -> Void)?
    let onSave: (SGAppointment) async -> SGCRMActionResult
    var onDelete: ((SGAppointment) -> SGCRMActionResult)?
    @Environment(\.dismiss) private var dismiss
    @State private var customerID: String
    @State private var title: String
    @State private var note: String
    @State private var dueAt: Date
    @State private var remindMinutes: Int
    @State private var isDone: Bool
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var confirmingDelete = false

    init(
        appointment: SGAppointment?, customers: [SGCustomer],
        onCancel: (() -> Void)? = nil,
        onSave: @escaping (SGAppointment) async -> SGCRMActionResult,
        onDelete: ((SGAppointment) -> SGCRMActionResult)? = nil
    ) {
        self.appointment = appointment
        self.customers = customers
        self.onCancel = onCancel
        self.onSave = onSave
        self.onDelete = onDelete
        _customerID = State(initialValue: appointment?.customerID.uuidString
            ?? customers.first?.id.uuidString ?? "")
        _title = State(initialValue: appointment?.title ?? "")
        _note = State(initialValue: appointment?.note ?? "")
        _dueAt = State(initialValue: appointment?.dueAt
            ?? Date().addingTimeInterval(60 * 60))
        _remindMinutes = State(initialValue: appointment?.remindMinutesBefore ?? 15)
        _isDone = State(initialValue: appointment?.isDone ?? false)
    }

    var body: some View {
        NavigationView {
            Form {
                if let errorMessage { SGErrorBanner(message: errorMessage) }
                Section("Lịch hẹn") {
                    Picker("Khách", selection: $customerID) {
                        ForEach(customers) { customer in
                            Text(customer.displayName).tag(customer.id.uuidString)
                        }
                    }
                    TextField("Việc cần làm, ví dụ: Gọi chốt đơn", text: $title)
                    TextField("Ghi chú (không bắt buộc)", text: $note)
                    DatePicker("Giờ hẹn", selection: $dueAt)
                    Picker("Nhắc trước", selection: $remindMinutes) {
                        Text("Đúng giờ").tag(0)
                        Text("5 phút").tag(5)
                        Text("15 phút").tag(15)
                        Text("30 phút").tag(30)
                        Text("1 giờ").tag(60)
                        Text("1 ngày").tag(1440)
                    }
                    Toggle("Đã xong", isOn: $isDone)
                }
                if appointment != nil, onDelete != nil {
                    Section {
                        Button(role: .destructive) {
                            confirmingDelete = true
                        } label: {
                            Label("Xoá lịch hẹn", systemImage: "trash")
                        }
                    }
                }
            }
            .navigationTitle(appointment == nil ? "Tạo lịch hẹn" : "Sửa lịch hẹn")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Huỷ") { close() }.disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Đang lưu…" : "Lưu") { save() }
                        .disabled(isSaving)
                }
            }
            .confirmationDialog(
                "Xoá lịch hẹn này?", isPresented: $confirmingDelete,
                titleVisibility: .visible
            ) {
                Button("Xoá lịch hẹn", role: .destructive) { delete() }
                Button("Huỷ", role: .cancel) {}
            }
        }
        .navigationViewStyle(.stack)
    }

    private func close() {
        if let onCancel { onCancel() } else { dismiss() }
    }

    private func save() {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            errorMessage = "Nhập nội dung lịch hẹn trước khi lưu."
            return
        }
        guard let customerUUID = UUID(uuidString: customerID) else {
            errorMessage = "Chọn khách cho lịch hẹn trước khi lưu."
            return
        }
        let now = Date()
        let value = SGAppointment(
            id: appointment?.id ?? UUID(), customerID: customerUUID,
            title: cleanTitle, note: note, dueAt: dueAt,
            remindMinutesBefore: remindMinutes, isDone: isDone,
            createdAt: appointment?.createdAt ?? now, updatedAt: now)
        isSaving = true
        Task {
            let result = await onSave(value)
            await MainActor.run {
                isSaving = false
                if result.isError {
                    errorMessage = result.message ?? "Chưa lưu được lịch hẹn."
                } else {
                    close()
                }
            }
        }
    }

    private func delete() {
        guard let appointment, let onDelete else { return }
        let result = onDelete(appointment)
        if result.isError {
            errorMessage = result.message ?? "Chưa xoá được lịch hẹn."
        } else {
            close()
        }
    }
}

// MARK: - Sản phẩm & kiến thức cho AI

public struct SGCatalogView: View {
    @Binding var catalog: SGShopCatalog
    var onSaveCatalog: ((SGShopCatalog) -> SGCRMActionResult)?
    @State private var draft: SGShopCatalog
    @State private var feesText: String
    @State private var discountsText: String
    @State private var editingProduct: SGProduct?
    @State private var showingAddProduct = false
    @State private var editingKnowledge: SGKnowledgeItem?
    @State private var showingAddKnowledge = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    public init(
        catalog: Binding<SGShopCatalog>,
        onSaveCatalog: ((SGShopCatalog) -> SGCRMActionResult)? = nil
    ) {
        _catalog = catalog
        self.onSaveCatalog = onSaveCatalog
        _draft = State(initialValue: catalog.wrappedValue)
        _feesText = State(initialValue: catalog.wrappedValue.knownFeesVND
            .map(String.init).joined(separator: ", "))
        _discountsText = State(initialValue: catalog.wrappedValue.knownDiscountPercents
            .map { $0 == $0.rounded() ? String(Int($0)) : String($0) }
            .joined(separator: ", "))
    }

    public var body: some View {
        List {
            if let statusMessage {
                Section { SGCRMStatusBanner(message: statusMessage) }
            }
            if let errorMessage {
                Section { SGErrorBanner(message: errorMessage) }
            }
            Section {
                Text("AI chỉ được báo giá, tồn kho và chính sách có trong danh sách này. Sản phẩm chưa nhập thì AI phải chuyển người thật thay vì tự bịa.")
                    .font(.subheadline).foregroundColor(.secondary)
            }
            Section("Sản phẩm") {
                if draft.products.isEmpty {
                    SGEmptyState(
                        systemImage: "tag",
                        title: "Chưa có sản phẩm",
                        message: "Thêm sản phẩm, giá và tồn kho để AI tư vấn đúng.")
                } else {
                    ForEach(draft.products) { product in
                        Button { editingProduct = product } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(product.name).font(.headline)
                                        .foregroundColor(.primary).lineLimit(2)
                                    Spacer()
                                    Text(SGMoneyFormat.vnd(product.priceVND))
                                        .foregroundColor(.primary)
                                }
                                Text(productSubtitle(product))
                                    .font(.caption).foregroundColor(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { offsets in
                        draft.products.remove(atOffsets: offsets)
                    }
                }
                Button { showingAddProduct = true } label: {
                    Label("Thêm sản phẩm", systemImage: "plus.circle")
                }
            }
            Section("Kiến thức shop") {
                if draft.knowledge.isEmpty {
                    Text("Chưa có chính sách giao hàng, đổi trả, bảo hành… Thêm để AI trả lời đúng chính sách của shop.")
                        .font(.subheadline).foregroundColor(.secondary)
                } else {
                    ForEach(draft.knowledge) { item in
                        Button { editingKnowledge = item } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title).font(.headline)
                                    .foregroundColor(.primary).lineLimit(2)
                                Text(item.content).font(.caption)
                                    .foregroundColor(.secondary).lineLimit(3)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { offsets in
                        draft.knowledge.remove(atOffsets: offsets)
                    }
                }
                Button { showingAddKnowledge = true } label: {
                    Label("Thêm kiến thức", systemImage: "plus.circle")
                }
            }
            Section("Phí & giảm giá đã công bố") {
                TextField("Phí giao hàng (đ), cách nhau dấu phẩy", text: $feesText)
                    .keyboardType(.numbersAndPunctuation)
                TextField("Mức giảm giá (%), cách nhau dấu phẩy", text: $discountsText)
                    .keyboardType(.numbersAndPunctuation)
                Text("Ví dụ phí: 0, 25000. Ví dụ giảm giá: 5, 10. AI không được hứa mức ngoài danh sách này.")
                    .font(.caption).foregroundColor(.secondary)
            }
            Section {
                Button {
                    save()
                } label: {
                    Label("Lưu catalog cho AI", systemImage: "checkmark.circle.fill")
                        .font(.headline)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Sản phẩm & kiến thức AI")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .sheet(isPresented: $showingAddProduct) {
            SGProductFormView(product: nil, onCancel: { showingAddProduct = false }) { product in
                draft.products.append(product)
                showingAddProduct = false
            }
        }
        .sheet(item: $editingProduct) { product in
            SGProductFormView(product: product, onCancel: { editingProduct = nil }) { updated in
                if let index = draft.products.firstIndex(where: { $0.id == updated.id }) {
                    draft.products[index] = updated
                }
                editingProduct = nil
            }
        }
        .sheet(isPresented: $showingAddKnowledge) {
            SGKnowledgeFormView(item: nil, onCancel: { showingAddKnowledge = false }) { item in
                draft.knowledge.append(item)
                showingAddKnowledge = false
            }
        }
        .sheet(item: $editingKnowledge) { item in
            SGKnowledgeFormView(item: item, onCancel: { editingKnowledge = nil }) { updated in
                if let index = draft.knowledge.firstIndex(where: { $0.id == updated.id }) {
                    draft.knowledge[index] = updated
                }
                editingKnowledge = nil
            }
        }
    }

    private func productSubtitle(_ product: SGProduct) -> String {
        var parts: [String] = []
        if let stock = product.stock {
            parts.append(stock > 0 ? "Còn \(stock)" : "Hết hàng")
        } else {
            parts.append("Không theo dõi tồn kho")
        }
        if !product.variants.isEmpty {
            parts.append(product.variants.joined(separator: ", "))
        }
        if !product.keywords.isEmpty {
            parts.append("Từ khoá: \(product.keywords.joined(separator: ", "))")
        }
        return parts.joined(separator: " · ")
    }

    private func save() {
        guard let onSaveCatalog else {
            errorMessage = "Chưa nối lưu catalog nên thay đổi chưa được lưu."
            statusMessage = nil
            return
        }
        let fees = feesText.split(separator: ",").compactMap {
            SGCRMMoneyInput.parse(String($0))
        }
        if !feesText.trimmingCharacters(in: .whitespaces).isEmpty,
           fees.count != feesText.split(separator: ",").count {
            errorMessage = "Phí giao hàng phải là các số tiền cách nhau dấu phẩy."
            return
        }
        let discountParts = discountsText.split(separator: ",")
        let discounts = discountParts.compactMap {
            Double($0.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: "%", with: ""))
        }
        if !discountsText.trimmingCharacters(in: .whitespaces).isEmpty,
           discounts.count != discountParts.count
            || discounts.contains(where: { $0 < 0 || $0 > 100 }) {
            errorMessage = "Mức giảm giá phải từ 0 đến 100%, cách nhau dấu phẩy."
            return
        }
        var value = draft
        value.knownFeesVND = fees
        value.knownDiscountPercents = discounts
        let result = onSaveCatalog(value)
        if result.isError {
            errorMessage = result.message ?? "Chưa lưu được catalog."
            statusMessage = nil
        } else {
            draft = value
            catalog = value
            statusMessage = result.message
                ?? "Đã lưu \(value.products.count) sản phẩm và \(value.knowledge.count) mục kiến thức cho AI."
            errorMessage = nil
        }
    }
}

struct SGProductFormView: View {
    let product: SGProduct?
    var onCancel: (() -> Void)?
    let onSave: (SGProduct) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var priceText: String
    @State private var trackStock: Bool
    @State private var stockText: String
    @State private var variantsText: String
    @State private var keywordsText: String
    @State private var errorMessage: String?

    init(
        product: SGProduct?, onCancel: (() -> Void)? = nil,
        onSave: @escaping (SGProduct) -> Void
    ) {
        self.product = product
        self.onCancel = onCancel
        self.onSave = onSave
        _name = State(initialValue: product?.name ?? "")
        _priceText = State(initialValue: SGCRMMoneyInput.text(product?.priceVND ?? 0))
        _trackStock = State(initialValue: product?.stock != nil)
        _stockText = State(initialValue: product?.stock.map(String.init) ?? "")
        _variantsText = State(initialValue: product?.variants.joined(separator: ", ") ?? "")
        _keywordsText = State(initialValue: product?.keywords.joined(separator: ", ") ?? "")
    }

    var body: some View {
        NavigationView {
            Form {
                if let errorMessage { SGErrorBanner(message: errorMessage) }
                Section("Sản phẩm") {
                    TextField("Tên sản phẩm", text: $name)
                    TextField("Giá bán (đ)", text: $priceText)
                        .keyboardType(.numberPad)
                    Toggle("Theo dõi tồn kho", isOn: $trackStock)
                    if trackStock {
                        TextField("Số lượng còn trong kho", text: $stockText)
                            .keyboardType(.numberPad)
                    }
                    TextField("Lựa chọn: màu, size… cách nhau dấu phẩy", text: $variantsText)
                    TextField("Từ khoá khách hay hỏi, cách nhau dấu phẩy", text: $keywordsText)
                }
                Section {
                    Text("Từ khoá giúp AI nhận ra sản phẩm khi khách hỏi tắt, ví dụ: áo đen, size L, màu trắng.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .navigationTitle(product == nil ? "Thêm sản phẩm" : "Sửa sản phẩm")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Huỷ") { close() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { save() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func close() {
        if let onCancel { onCancel() } else { dismiss() }
    }

    private func save() {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else {
            errorMessage = "Nhập tên sản phẩm trước khi lưu."
            return
        }
        guard let price = SGCRMMoneyInput.parse(priceText) else {
            errorMessage = "Nhập giá bán bằng số tiền, ví dụ 250000."
            return
        }
        var stock: Int?
        if trackStock {
            guard let value = Int(stockText.trimmingCharacters(in: .whitespaces)),
                  value >= 0 else {
                errorMessage = "Nhập số lượng tồn kho từ 0 trở lên, hoặc tắt theo dõi tồn kho."
                return
            }
            stock = value
        }
        onSave(SGProduct(
            id: product?.id ?? UUID().uuidString, name: cleanName, priceVND: price,
            stock: stock,
            variants: Self.list(variantsText), keywords: Self.list(keywordsText)))
        close()
    }

    private static func list(_ text: String) -> [String] {
        text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

struct SGKnowledgeFormView: View {
    let item: SGKnowledgeItem?
    var onCancel: (() -> Void)?
    let onSave: (SGKnowledgeItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var content: String
    @State private var keywordsText: String
    @State private var errorMessage: String?

    init(
        item: SGKnowledgeItem?, onCancel: (() -> Void)? = nil,
        onSave: @escaping (SGKnowledgeItem) -> Void
    ) {
        self.item = item
        self.onCancel = onCancel
        self.onSave = onSave
        _title = State(initialValue: item?.title ?? "")
        _content = State(initialValue: item?.content ?? "")
        _keywordsText = State(initialValue: item?.keywords.joined(separator: ", ") ?? "")
    }

    var body: some View {
        NavigationView {
            Form {
                if let errorMessage { SGErrorBanner(message: errorMessage) }
                Section("Kiến thức shop") {
                    TextField("Tiêu đề, ví dụ: Chính sách đổi trả", text: $title)
                    TextEditor(text: $content)
                        .frame(minHeight: 120)
                    TextField("Từ khoá, cách nhau dấu phẩy", text: $keywordsText)
                }
                Section {
                    Text("Viết đúng chính sách thật của shop. AI chỉ được dùng nội dung này, không tự hứa thêm.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .navigationTitle(item == nil ? "Thêm kiến thức" : "Sửa kiến thức")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Huỷ") { close() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { save() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func close() {
        if let onCancel { onCancel() } else { dismiss() }
    }

    private func save() {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, !cleanContent.isEmpty else {
            errorMessage = "Nhập cả tiêu đề và nội dung kiến thức."
            return
        }
        onSave(SGKnowledgeItem(
            id: item?.id ?? UUID().uuidString, title: cleanTitle, content: cleanContent,
            keywords: keywordsText.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }))
        close()
    }
}

// MARK: - Gộp & nhập khách

public struct SGCustomerToolsView: View {
    @Binding var customers: [SGCustomer]
    @Binding var orders: [SGOrder]
    @Binding var appointments: [SGAppointment]
    var onMergeCustomers: ((UUID, UUID) -> SGCRMActionResult)?
    var onImportCustomers: ((SGImportExport.ImportResult) -> SGCRMImportSummary)?

    @State private var primaryID = ""
    @State private var secondaryID = ""
    @State private var confirmingMerge = false
    @State private var importText = ""
    @State private var importFileName = ""
    @State private var preview: SGImportExport.ImportResult?
    @State private var showingImporter = false
    @State private var exportURL: URL?
    @State private var showingShareSheet = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    public init(
        customers: Binding<[SGCustomer]>, orders: Binding<[SGOrder]>,
        appointments: Binding<[SGAppointment]>,
        onMergeCustomers: ((UUID, UUID) -> SGCRMActionResult)? = nil,
        onImportCustomers: ((SGImportExport.ImportResult) -> SGCRMImportSummary)? = nil
    ) {
        _customers = customers
        _orders = orders
        _appointments = appointments
        self.onMergeCustomers = onMergeCustomers
        self.onImportCustomers = onImportCustomers
    }

    private var primary: SGCustomer? {
        customers.first { $0.id.uuidString == primaryID }
    }

    private var secondary: SGCustomer? {
        customers.first { $0.id.uuidString == secondaryID }
    }

    private var mergePreview: SGCustomerMergePreview? {
        guard let primary, let secondary, primary.id != secondary.id else { return nil }
        return SGCustomerMerger.preview(primary: primary, secondary: secondary)
    }

    public var body: some View {
        List {
            if let statusMessage {
                Section { SGCRMStatusBanner(message: statusMessage) }
            }
            if let errorMessage {
                Section { SGErrorBanner(message: errorMessage) }
            }
            Section("Gộp hai hồ sơ thành một khách") {
                if customers.count < 2 {
                    Text("Cần ít nhất hai hồ sơ khách mới gộp được.")
                        .font(.subheadline).foregroundColor(.secondary)
                } else {
                    Picker("Hồ sơ giữ lại", selection: $primaryID) {
                        Text("Chọn hồ sơ chính").tag("")
                        ForEach(customers) { customer in
                            Text(customerLabel(customer)).tag(customer.id.uuidString)
                        }
                    }
                    Picker("Hồ sơ gộp vào", selection: $secondaryID) {
                        Text("Chọn hồ sơ phụ").tag("")
                        ForEach(customers.filter { $0.id.uuidString != primaryID }) { customer in
                            Text(customerLabel(customer)).tag(customer.id.uuidString)
                        }
                    }
                    if let preview = mergePreview {
                        SGValueRow(title: "Tên sau khi gộp", value: preview.merged.displayName)
                        SGValueRow(
                            title: "Số điện thoại",
                            value: preview.merged.phone ?? "Chưa có")
                        SGValueRow(
                            title: "Tài khoản liên hệ",
                            value: "\(preview.merged.identities.count)")
                        SGValueRow(
                            title: "Đơn hàng chuyển sang",
                            value: "\(orders.filter { $0.customerID == secondary?.id }.count)")
                        SGValueRow(
                            title: "Lịch hẹn chuyển sang",
                            value: "\(appointments.filter { $0.customerID == secondary?.id }.count)")
                        ForEach(Array(preview.warnings.enumerated()), id: \.offset) { _, warning in
                            Label(warning, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption).foregroundColor(.orange)
                        }
                        Button(role: .destructive) {
                            confirmingMerge = true
                        } label: {
                            Label("Gộp hai hồ sơ này", systemImage: "person.2.badge.gearshape")
                        }
                    } else {
                        Text("Chọn hồ sơ chính và hồ sơ phụ. Đơn hàng, lịch hẹn, hội thoại và đồng ý nhận tin của hồ sơ phụ sẽ chuyển sang hồ sơ chính.")
                            .font(.caption).foregroundColor(.secondary)
                    }
                }
            }
            Section("Nhập khách từ Excel / TXT / CSV / vCard") {
                Button { showingImporter = true } label: {
                    Label(
                        importFileName.isEmpty ? "Chọn file Excel (.xlsx), TXT, CSV hoặc vCard" : importFileName,
                        systemImage: "doc.badge.plus")
                }
                Text("Hoặc dán danh sách vào đây, mỗi dòng một khách:")
                    .font(.caption).foregroundColor(.secondary)
                TextEditor(text: $importText)
                    .frame(minHeight: 110)
                    .font(.body)
                Text("Ví dụ TXT: Chị Lan | 0901234567 | VIP\nAnh Đức - 0912345678\n0901234567")
                    .font(.caption).foregroundColor(.secondary)
                Button {
                    preview = SGImportExport.parseTXT(importText)
                    importFileName = ""
                    statusMessage = nil
                    errorMessage = nil
                } label: {
                    Label("Xem trước danh sách đã dán", systemImage: "eye")
                }
                .disabled(importText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let preview {
                    SGValueRow(title: "Khách đọc được", value: "\(preview.customers.count)")
                    ForEach(Array(preview.customers.prefix(20).enumerated()), id: \.offset) { _, customer in
                        HStack {
                            Text(customer.displayName).lineLimit(1)
                            Spacer()
                            Text(customer.phone ?? "Chưa có số")
                                .foregroundColor(.secondary)
                        }
                        .font(.subheadline)
                    }
                    if preview.customers.count > 20 {
                        Text("… và \(preview.customers.count - 20) khách nữa")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    ForEach(Array(preview.errors.enumerated()), id: \.offset) { _, error in
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundColor(.orange)
                    }
                    Button {
                        importPreview()
                    } label: {
                        Label("Nhập \(preview.customers.count) khách này", systemImage: "square.and.arrow.down")
                            .font(.headline)
                    }
                    .disabled(preview.customers.isEmpty)
                    Text("Khách trùng số điện thoại với hồ sơ sẵn có sẽ bị bỏ qua, không ghi đè hồ sơ cũ.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Section("Xuất danh sách khách") {
                Button {
                    exportXLSX()
                } label: {
                    Label("Xuất Excel (.xlsx) để lưu/chia sẻ", systemImage: "tablecells")
                }
                .disabled(customers.isEmpty)
                Button {
                    exportCSV()
                } label: {
                    Label("Xuất CSV cho Excel", systemImage: "square.and.arrow.up")
                }
                .disabled(customers.isEmpty)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Gộp & nhập khách")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Gộp hai hồ sơ khách?", isPresented: $confirmingMerge,
            titleVisibility: .visible
        ) {
            Button("Gộp hồ sơ", role: .destructive) { merge() }
            Button("Huỷ", role: .cancel) {}
        } message: {
            Text("Hồ sơ phụ sẽ bị xoá sau khi chuyển đơn hàng, lịch hẹn và liên hệ sang hồ sơ chính. Không hoàn tác tự động được.")
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.plainText, .commaSeparatedText, .vCard, .spreadsheet, .data],
            allowsMultipleSelection: false
        ) { result in
            importFile(result)
        }
        .sheet(isPresented: $showingShareSheet) {
            if let exportURL {
                SGShareSheet(items: [exportURL])
            }
        }
    }

    private func customerLabel(_ customer: SGCustomer) -> String {
        if let phone = customer.phone, !phone.isEmpty {
            return "\(customer.displayName) · \(phone)"
        }
        return customer.displayName
    }

    private func merge() {
        guard let primary, let secondary, let preview = mergePreview else { return }
        guard let onMergeCustomers else {
            errorMessage = "Chưa nối gộp khách nên hai hồ sơ chưa thay đổi."
            statusMessage = nil
            return
        }
        let result = onMergeCustomers(primary.id, secondary.id)
        guard !result.isError else {
            errorMessage = result.message ?? "Chưa gộp được hai hồ sơ."
            statusMessage = nil
            return
        }
        if let index = customers.firstIndex(where: { $0.id == primary.id }) {
            customers[index] = preview.merged
        }
        customers.removeAll { $0.id == secondary.id }
        for index in orders.indices where orders[index].customerID == secondary.id {
            orders[index].customerID = primary.id
        }
        for index in appointments.indices where appointments[index].customerID == secondary.id {
            appointments[index].customerID = primary.id
        }
        statusMessage = "Đã gộp “\(secondary.displayName)” vào “\(primary.displayName)”."
        errorMessage = nil
        secondaryID = ""
    }

    private func importFile(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            if (error as? CocoaError)?.code == .userCancelled { return }
            errorMessage = "Không đọc được file: \(error.localizedDescription)"
            statusMessage = nil
        case .success(let urls):
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                guard data.count <= SGImportExport.maxImportBytes else {
                    errorMessage = "File vượt quá 10 MB."
                    return
                }
                let ext = url.pathExtension.lowercased()
                // XLSX là file nén nhị phân: đọc theo byte, không qua
                // chuỗi chữ. Nhận cả khi đuôi file bị đổi tên nhưng
                // ruột là ZIP chứa trang tính Excel.
                if ext == "xlsx" || (data.count > 4 && data[0] == 0x50 && data[1] == 0x4B) {
                    preview = SGImportExport.parseXLSX(data)
                    importFileName = url.lastPathComponent
                    importText = ""
                    statusMessage = nil
                    errorMessage = nil
                    return
                }
                guard let text = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .utf16) else {
                    errorMessage = "File không đọc được dạng chữ. Hãy lưu lại dạng TXT/CSV UTF-8 hoặc Excel .xlsx."
                    return
                }
                if ext == "csv" {
                    preview = SGImportExport.parseCSV(text)
                } else if ext == "vcf" || text.uppercased().contains("BEGIN:VCARD") {
                    preview = SGImportExport.parseVCard(text)
                } else {
                    preview = SGImportExport.parseTXT(text)
                }
                importFileName = url.lastPathComponent
                importText = ""
                statusMessage = nil
                errorMessage = nil
            } catch {
                errorMessage = "Không đọc được file: \(error.localizedDescription)"
                statusMessage = nil
            }
        }
    }

    private func importPreview() {
        guard let preview else { return }
        guard let onImportCustomers else {
            errorMessage = "Chưa nối nhập khách nên danh sách chưa được lưu."
            statusMessage = nil
            return
        }
        // Bản sao cục bộ theo đúng luật chống trùng của tầng app để danh
        // sách trên màn hình khớp số khách thật sự được thêm.
        var existingPhones = Set(customers.compactMap(\.phone)
            .map(SGImportExport.normalizePhone).filter { !$0.isEmpty })
        var existingNames = Set(customers
            .filter { ($0.phone ?? "").isEmpty }
            .map { $0.displayName.lowercased() })
        var addedLocally: [SGCustomer] = []
        for customer in preview.customers {
            if let phone = customer.phone {
                let normalized = SGImportExport.normalizePhone(phone)
                guard !existingPhones.contains(normalized) else { continue }
                existingPhones.insert(normalized)
            } else {
                guard !existingNames.contains(customer.displayName.lowercased())
                else { continue }
                existingNames.insert(customer.displayName.lowercased())
            }
            addedLocally.append(customer)
        }
        let summary = onImportCustomers(preview)
        customers.append(contentsOf: addedLocally.prefix(summary.added))
        var message = "Đã nhập \(summary.added) khách mới."
        if summary.skippedDuplicates > 0 {
            message += " Bỏ qua \(summary.skippedDuplicates) khách trùng."
        }
        if !summary.errors.isEmpty {
            message += " Có \(summary.errors.count) dòng lỗi đã liệt kê ở trên."
        }
        statusMessage = message
        errorMessage = nil
        self.preview = nil
        importText = ""
        importFileName = ""
    }

    private func exportXLSX() {
        let data = SGImportExport.exportCustomersXLSX(customers: customers)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("khach-hang-crm.xlsx")
        do {
            try data.write(to: url, options: [.atomic])
            exportURL = url
            showingShareSheet = true
            errorMessage = nil
        } catch {
            errorMessage = "Không tạo được file Excel: \(error.localizedDescription)"
        }
    }

    private func exportCSV() {
        // CSV có BOM/CRLF để Excel đọc đúng dấu tiếng Việt.
        let csv = SGImportExport.exportExcelCSV(customers: customers)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("khach-hang-crm.csv")
        do {
            try Data(csv.utf8).write(to: url, options: [.atomic])
            exportURL = url
            showingShareSheet = true
            errorMessage = nil
        } catch {
            errorMessage = "Không tạo được file CSV: \(error.localizedDescription)"
        }
    }
}
