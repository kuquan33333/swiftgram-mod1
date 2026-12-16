import Foundation
import SGBusinessCore
import SGBusinessStorage
import SGAIEngine
#if canImport(UserNotifications)
import UserNotifications
#endif

/// Nối CRM vận hành (đơn hàng/VietQR, lịch hẹn, catalog AI, gộp khách,
/// nhập TXT) vào storage thật. Tách file riêng để không đụng luồng
/// tài khoản/proxy/campaign ở BusinessApp.swift.
extension SGBusinessApp {
    private static var bankAccountKey: String { "crm.bank-account.v1" }

    // MARK: - Tài khoản nhận VietQR

    public func loadBankAccountConfig() -> SGBankAccountConfig {
        sqliteStore.safetyValue(SGBankAccountConfig.self, forKey: Self.bankAccountKey)
            ?? SGBankAccountConfig()
    }

    public func saveBankAccountConfig(_ config: SGBankAccountConfig) -> String? {
        let normalized = SGBankAccountConfig(
            bankBIN: config.bankBIN, accountNumber: config.accountNumber,
            accountName: config.accountName)
        if let error = normalized.validationError { return error }
        sqliteStore.setSafetyValue(normalized, forKey: Self.bankAccountKey)
        guard loadBankAccountConfig() == normalized else {
            return "Chưa lưu được tài khoản nhận tiền. Thử lại sau."
        }
        return nil
    }

    // MARK: - Đơn hàng

    public func revenueTodayVND(now: Date = Date()) -> Int {
        sqliteStore.allOrders()
            .filter {
                $0.state.countsAsRevenue
                    && Calendar.current.isDate($0.updatedAt, inSameDayAs: now)
            }
            .reduce(0) { $0 + $1.totalVND }
    }

    /// Lưu đơn với kiểm tra chuyển trạng thái, khoá sửa tiền sau khi đã
    /// thu tiền, trừ/hoàn tồn kho đúng một lần và cập nhật điểm/giai đoạn
    /// khách theo lịch sử mua thật.
    public func saveOrder(_ rawOrder: SGOrder) -> SGCRMActionResult {
        var order = rawOrder
        order.items = Self.mergedOrderItems(order.items)
        order.shippingVND = max(0, order.shippingVND)
        order.discountVND = max(0, order.discountVND)
        order.note = order.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if let error = order.validationError { return .failure(error) }
        guard coordinator.store.customer(id: order.customerID) != nil else {
            return .failure("Không tìm thấy khách của đơn này. Khách có thể đã bị xoá hoặc gộp.")
        }

        let existing = sqliteStore.order(id: order.id)
        if let existing {
            guard existing.state.canTransition(to: order.state) else {
                return .failure(
                    "Đơn đang ở trạng thái “\(existing.state.title)” nên không chuyển sang “\(order.state.title)” được.")
            }
            if !existing.state.allowsItemEditing,
               existing.items != order.items
                || existing.shippingVND != order.shippingVND
                || existing.discountVND != order.discountVND
                || existing.customerID != order.customerID {
                return .failure(
                    "Đơn đã thu tiền nên không sửa món, tiền hoặc khách được nữa. Hãy huỷ đơn và tạo đơn mới nếu cần sửa.")
            }
            order.createdAt = existing.createdAt
        }

        let shouldApplyStock = order.state.countsAsRevenue
        let wasStockApplied = existing?.stockApplied ?? false
        var catalog = loadShopCatalog()
        if shouldApplyStock, !wasStockApplied {
            if let shortage = Self.stockShortage(order: order, catalog: catalog) {
                return .failure(shortage)
            }
        }
        order.stockApplied = shouldApplyStock
        order.updatedAt = Date()
        guard sqliteStore.upsertOrder(order) else {
            return .failure("Chưa lưu được đơn hàng. Thử lại sau.")
        }
        if shouldApplyStock, !wasStockApplied {
            Self.adjustStock(order: order, catalog: &catalog, delta: -1)
            saveShopCatalog(catalog)
            _ = sqliteStore.syncCatalogProducts(Self.productRecords(catalog))
        } else if !shouldApplyStock, wasStockApplied {
            Self.adjustStock(order: order, catalog: &catalog, delta: 1)
            saveShopCatalog(catalog)
            _ = sqliteStore.syncCatalogProducts(Self.productRecords(catalog))
        }
        refreshCustomerAfterOrders(customerID: order.customerID)
        return .ok
    }

    /// Xoá hẳn chỉ cho đơn chưa thu tiền/đã huỷ; đơn đã thu tiền phải huỷ
    /// để giữ lịch sử doanh thu.
    public func deleteOrder(id: UUID) -> SGCRMActionResult {
        guard let order = sqliteStore.order(id: id) else {
            return .failure("Không tìm thấy đơn hàng để xoá.")
        }
        guard !order.state.countsAsRevenue else {
            return .failure("Đơn đã thu tiền nên không xoá được. Hãy huỷ đơn để giữ lịch sử.")
        }
        if order.stockApplied {
            var catalog = loadShopCatalog()
            Self.adjustStock(order: order, catalog: &catalog, delta: 1)
            saveShopCatalog(catalog)
            _ = sqliteStore.syncCatalogProducts(Self.productRecords(catalog))
        }
        guard sqliteStore.deleteOrder(id: id) else {
            return .failure("Chưa xoá được đơn hàng. Thử lại sau.")
        }
        refreshCustomerAfterOrders(customerID: order.customerID)
        return .ok
    }

    private static func mergedOrderItems(_ items: [SGOrderItem]) -> [SGOrderItem] {
        var merged: [SGOrderItem] = []
        var indexByKey: [String: Int] = [:]
        for item in items {
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = item.productID.isEmpty
                ? "name:\(name.lowercased()):\(item.unitPriceVND)"
                : "id:\(item.productID):\(item.unitPriceVND)"
            if let index = indexByKey[key] {
                merged[index].quantity += max(0, item.quantity)
            } else {
                indexByKey[key] = merged.count
                merged.append(SGOrderItem(
                    productID: item.productID, name: name,
                    unitPriceVND: item.unitPriceVND, quantity: item.quantity))
            }
        }
        return merged
    }

    private static func stockShortage(order: SGOrder, catalog: SGShopCatalog) -> String? {
        var needed: [String: Int] = [:]
        for item in order.items where !item.productID.isEmpty {
            needed[item.productID, default: 0] += item.quantity
        }
        for product in catalog.products {
            guard let stock = product.stock, let quantity = needed[product.id],
                  quantity > stock else { continue }
            return "“\(product.name)” chỉ còn \(stock) trong kho, chưa đủ \(quantity) cho đơn này. Cập nhật tồn kho hoặc giảm số lượng trước khi ghi đã thanh toán."
        }
        return nil
    }

    private static func adjustStock(order: SGOrder, catalog: inout SGShopCatalog, delta: Int) {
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

    private func refreshCustomerAfterOrders(customerID: UUID) {
        guard var customer = coordinator.store.customer(id: customerID) else { return }
        let orders = sqliteStore.orders(customerID: customerID)
        let paid = orders.filter { $0.state.countsAsRevenue }
        let spent = paid.reduce(0) { $0 + $1.totalVND }
        let hasOpen = orders.contains { $0.state.isOpen }
        let lastActivity = orders.map(\.updatedAt).max()
        let days = lastActivity.map {
            max(0, Calendar.current.dateComponents([.day], from: $0, to: Date()).day ?? 0)
        } ?? 999
        customer.score = SGCustomerScoring.score(
            purchaseCount: paid.count, totalSpentVND: spent,
            daysSinceLastContact: days, hasOpenOrder: hasOpen)
        if !paid.isEmpty, customer.stage != .vip {
            customer.stage = .purchased
        }
        coordinator.store.upsertCustomer(customer)
    }

    // MARK: - Lịch hẹn / nhắc việc

    /// Lưu lịch hẹn và đặt thông báo nhắc trên máy. Chưa cấp quyền thông
    /// báo thì lịch vẫn lưu, kết quả là cảnh báo rõ chứ không báo giả.
    public func saveAppointment(_ rawAppointment: SGAppointment) async -> SGCRMActionResult {
        var appointment = rawAppointment
        appointment.title = appointment.title.trimmingCharacters(in: .whitespacesAndNewlines)
        appointment.note = appointment.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if let error = appointment.validationError { return .failure(error) }
        guard let customer = coordinator.store.customer(id: appointment.customerID) else {
            return .failure("Không tìm thấy khách của lịch hẹn này.")
        }
        appointment.updatedAt = Date()
        guard sqliteStore.upsertAppointment(appointment) else {
            return .failure("Chưa lưu được lịch hẹn. Thử lại sau.")
        }
        if appointment.isDone {
            cancelAppointmentReminder(id: appointment.id)
            return .ok
        }
        if appointment.dueAt <= Date() {
            cancelAppointmentReminder(id: appointment.id)
            return .warning("Đã lưu lịch hẹn nhưng giờ hẹn đã qua nên không đặt nhắc nữa.")
        }
        let scheduled = await scheduleAppointmentReminder(
            appointment, customerName: customer.displayName, requestPermission: true)
        return scheduled
            ? .ok
            : .warning("Đã lưu lịch hẹn nhưng chưa đặt được thông báo nhắc. Kiểm tra quyền thông báo của ứng dụng trong Cài đặt iPhone.")
    }

    public func deleteAppointment(id: UUID) -> SGCRMActionResult {
        cancelAppointmentReminder(id: id)
        return sqliteStore.deleteAppointment(id: id)
            ? .ok : .failure("Không tìm thấy lịch hẹn để xoá.")
    }

    /// Đặt lại nhắc cho mọi lịch chưa xong (gọi khi nạp dữ liệu CRM):
    /// cùng mã thông báo nên iOS thay bản cũ, không nhắc trùng. Chỉ đặt
    /// khi đã có quyền, không tự bật hộp xin quyền lúc mở màn hình.
    public func rescheduleAppointmentReminders() {
        let customers = Dictionary(
            coordinator.store.allCustomers().map { ($0.id, $0.displayName) },
            uniquingKeysWith: { first, _ in first })
        let pending = sqliteStore.allAppointments()
            .filter { !$0.isDone && $0.dueAt > Date() }
        guard !pending.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            for appointment in pending {
                _ = await self.scheduleAppointmentReminder(
                    appointment,
                    customerName: customers[appointment.customerID] ?? "Khách hàng",
                    requestPermission: false)
            }
        }
    }

    private func scheduleAppointmentReminder(
        _ appointment: SGAppointment, customerName: String, requestPermission: Bool
    ) async -> Bool {
        #if canImport(UserNotifications)
        var state = await pushNotifications.permissionState()
        if state == .notDetermined, requestPermission {
            state = await pushNotifications.requestAuthorizationAndRegister()
        }
        guard state == .authorized || state == .provisional || state == .ephemeral
        else { return false }
        let content = UNMutableNotificationContent()
        content.title = "Nhắc việc: \(appointment.title)"
        content.subtitle = customerName
        content.body = appointment.note.isEmpty
            ? "Lịch hẹn lúc \(Self.timeText(appointment.dueAt))."
            : appointment.note
        content.sound = .default
        content.userInfo = [
            "sg_type": "crm_appointment",
            "appointment_id": appointment.id.uuidString,
            "customer_id": appointment.customerID.uuidString,
        ]
        let trigger: UNNotificationTrigger?
        if appointment.remindAt > Date() {
            let components = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute], from: appointment.remindAt)
            trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        } else {
            // Đã vào khung nhắc nhưng chưa tới giờ hẹn: nhắc ngay một lần.
            trigger = nil
        }
        let request = UNNotificationRequest(
            identifier: "sg-crm-appointment-\(appointment.id.uuidString)",
            content: content, trigger: trigger)
        do {
            try await UNUserNotificationCenter.current().add(request)
            return true
        } catch {
            return false
        }
        #else
        return false
        #endif
    }

    private func cancelAppointmentReminder(id: UUID) {
        #if canImport(UserNotifications)
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: ["sg-crm-appointment-\(id.uuidString)"])
        #endif
    }

    private static func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "vi_VN")
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    // MARK: - Sản phẩm / catalog cho AI

    /// Lưu catalog đã chuẩn hoá: AI chỉ được nói giá/tồn kho trong catalog
    /// này. Đồng bộ thêm bảng `products` để truy vấn/báo cáo.
    public func saveCatalog(_ rawCatalog: SGShopCatalog) -> SGCRMActionResult {
        var seenIDs = Set<String>()
        var products: [SGProduct] = []
        for product in rawCatalog.products {
            let name = product.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                return .failure("Có sản phẩm chưa có tên. Nhập tên hoặc xoá sản phẩm đó.")
            }
            let id = product.id.isEmpty ? UUID().uuidString : product.id
            guard seenIDs.insert(id).inserted else {
                return .failure("Hai sản phẩm đang trùng mã “\(id)”. Xoá bớt một sản phẩm rồi lưu lại.")
            }
            products.append(SGProduct(
                id: id, name: name, priceVND: max(0, product.priceVND),
                stock: product.stock.map { max(0, $0) },
                variants: Self.cleanedList(product.variants),
                keywords: Self.cleanedList(product.keywords)))
        }
        var knowledge: [SGKnowledgeItem] = []
        for item in rawCatalog.knowledge {
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let content = item.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, !content.isEmpty else {
                return .failure("Mục kiến thức cần có cả tiêu đề và nội dung cho AI dùng.")
            }
            knowledge.append(SGKnowledgeItem(
                id: item.id.isEmpty ? UUID().uuidString : item.id,
                title: title, content: content,
                keywords: Self.cleanedList(item.keywords)))
        }
        let catalog = SGShopCatalog(
            products: products, knowledge: knowledge,
            knownFeesVND: Array(Set(rawCatalog.knownFeesVND.map { max(0, $0) })).sorted(),
            knownDiscountPercents: Array(Set(
                rawCatalog.knownDiscountPercents
                    .filter { $0.isFinite }
                    .map { min(100, max(0, $0)) })).sorted())
        saveShopCatalog(catalog)
        guard sqliteStore.syncCatalogProducts(Self.productRecords(catalog)) else {
            return .warning("Catalog cho AI đã lưu nhưng chưa đồng bộ được bảng sản phẩm. Mở lại màn hình để kiểm tra.")
        }
        return .ok
    }

    private static func cleanedList(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.compactMap { value in
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, seen.insert(clean.lowercased()).inserted else { return nil }
            return clean
        }
    }

    private static func productRecords(_ catalog: SGShopCatalog) -> [SGCRMProductRecord] {
        catalog.products.map {
            SGCRMProductRecord(id: $0.id, name: $0.name, priceVND: $0.priceVND, stock: $0.stock)
        }
    }

    // MARK: - Gộp khách / nhập khách

    public func mergeCustomers(primaryID: UUID, secondaryID: UUID) -> SGCRMActionResult {
        guard primaryID != secondaryID else {
            return .failure("Chọn hai hồ sơ khác nhau để gộp.")
        }
        guard sqliteStore.mergeCustomers(primaryID: primaryID, secondaryID: secondaryID) != nil
        else {
            return .failure("Chưa gộp được hai hồ sơ. Một hồ sơ có thể đã bị xoá; hãy làm mới danh sách.")
        }
        rescheduleAppointmentReminders()
        return .ok
    }

    /// Nhập khách đã xem trước: bỏ qua trùng số điện thoại với khách sẵn
    /// có (không ghi đè hồ sơ cũ), báo số thêm/bỏ qua/lỗi từng dòng.
    public func importCustomers(_ parsed: SGImportExport.ImportResult) -> SGCRMImportSummary {
        var summary = SGCRMImportSummary(errors: parsed.errors)
        var existingPhones = Set(
            coordinator.store.allCustomers()
                .compactMap(\.phone)
                .map(SGImportExport.normalizePhone)
                .filter { !$0.isEmpty })
        var existingNamesWithoutPhone = Set(
            coordinator.store.allCustomers()
                .filter { ($0.phone ?? "").isEmpty }
                .map { $0.displayName.lowercased() })
        for customer in parsed.customers {
            if let phone = customer.phone {
                let normalized = SGImportExport.normalizePhone(phone)
                if existingPhones.contains(normalized) {
                    summary.skippedDuplicates += 1
                    continue
                }
                existingPhones.insert(normalized)
            } else if existingNamesWithoutPhone.contains(customer.displayName.lowercased()) {
                summary.skippedDuplicates += 1
                continue
            } else {
                existingNamesWithoutPhone.insert(customer.displayName.lowercased())
            }
            coordinator.store.upsertCustomer(customer)
            summary.added += 1
        }
        return summary
    }

    // MARK: - Sao lưu mã hoá v2 (đơn/lịch/catalog/VietQR)

    /// Bản sao lưu đầy đủ hiện tại. Không chứa token/cookie/API key/
    /// mật khẩu proxy; tài khoản VietQR chỉ là thông tin in trên mã QR.
    public func makeBusinessBackup() -> SGBusinessBackup {
        let bank = loadBankAccountConfig()
        return SGBusinessBackup(
            exportedAt: Date(),
            accounts: coordinator.store.allAccounts(),
            customers: coordinator.store.allCustomers(),
            flags: coordinator.flags,
            orders: sqliteStore.allOrders(),
            appointments: sqliteStore.allAppointments(),
            catalog: Self.backupCatalog(loadShopCatalog()),
            bankAccount: bank.isConfigured ? bank : nil)
    }

    /// Khôi phục theo luật gộp an toàn của Core: dữ liệu hiện tại thắng
    /// khi trùng mã (đơn đã thu tiền/tài khoản nhận tiền không bị bản
    /// cũ ghi đè), backup bổ sung phần máy chưa có. Không trừ tồn kho
    /// lại cho đơn khôi phục (stockApplied giữ nguyên từ backup).
    public func restoreBusinessBackup(_ backup: SGBusinessBackup) -> String? {
        let merged = backup.mergedSafely(
            currentAccounts: coordinator.store.allAccounts(),
            currentCustomers: coordinator.store.allCustomers(),
            currentFlags: coordinator.flags,
            currentOrders: sqliteStore.allOrders(),
            currentAppointments: sqliteStore.allAppointments(),
            currentCatalog: Self.backupCatalog(loadShopCatalog()),
            currentBankAccount: loadBankAccountConfig())
        for account in merged.accounts { coordinator.store.upsertAccount(account) }
        for customer in merged.customers { coordinator.store.upsertCustomer(customer) }
        var failedWrites = 0
        for order in merged.orders where !sqliteStore.upsertOrder(order) {
            failedWrites += 1
        }
        for appointment in merged.appointments
        where !sqliteStore.upsertAppointment(appointment) {
            failedWrites += 1
        }
        let catalog = Self.shopCatalog(merged.catalog)
        saveShopCatalog(catalog)
        if !sqliteStore.syncCatalogProducts(Self.productRecords(catalog)) {
            failedWrites += 1
        }
        if let bank = merged.bankAccount, bank.isConfigured,
           bank != loadBankAccountConfig() {
            sqliteStore.setSafetyValue(bank, forKey: Self.bankAccountKey)
            if loadBankAccountConfig() != bank { failedWrites += 1 }
        }
        flags = merged.flags
        persist()
        // Lịch khôi phục còn hạn phải có nhắc trên máy như lịch tạo tay.
        rescheduleAppointmentReminders()
        guard failedWrites == 0 else {
            return "Khôi phục chưa trọn vẹn: \(failedWrites) mục chưa lưu được. Kiểm tra lại đơn/lịch/catalog rồi thử khôi phục lại."
        }
        return nil
    }

    private static func backupCatalog(_ catalog: SGShopCatalog) -> SGBackupCatalog {
        SGBackupCatalog(
            products: catalog.products.map {
                SGBackupProduct(
                    id: $0.id, name: $0.name, priceVND: $0.priceVND,
                    stock: $0.stock, variants: $0.variants, keywords: $0.keywords)
            },
            knowledge: catalog.knowledge.map {
                SGBackupKnowledgeItem(
                    id: $0.id, title: $0.title, content: $0.content,
                    keywords: $0.keywords)
            },
            knownFeesVND: catalog.knownFeesVND,
            knownDiscountPercents: catalog.knownDiscountPercents)
    }

    private static func shopCatalog(_ backup: SGBackupCatalog) -> SGShopCatalog {
        SGShopCatalog(
            products: backup.products.map {
                SGProduct(
                    id: $0.id, name: $0.name, priceVND: $0.priceVND,
                    stock: $0.stock, variants: $0.variants, keywords: $0.keywords)
            },
            knowledge: backup.knowledge.map {
                SGKnowledgeItem(
                    id: $0.id, title: $0.title, content: $0.content,
                    keywords: $0.keywords)
            },
            knownFeesVND: backup.knownFeesVND,
            knownDiscountPercents: backup.knownDiscountPercents)
    }
}
