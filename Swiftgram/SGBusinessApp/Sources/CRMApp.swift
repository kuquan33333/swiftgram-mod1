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
                    && Calendar.current.isDate($0.revenueDate, inSameDayAs: now)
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
            let moneyChanged = existing.items != order.items
                || existing.shippingVND != order.shippingVND
                || existing.discountVND != order.discountVND
                || existing.customerID != order.customerID
            if moneyChanged, !existing.state.allowsItemEditing {
                return .failure(
                    "Đơn đã thu tiền nên không sửa món, tiền hoặc khách được nữa. Hãy huỷ đơn và tạo đơn mới nếu cần sửa.")
            }
            // Đã ghi nhận tiền (kể cả trả một phần) hoặc kiện đã bàn
            // giao hãng thì tổng tiền/khách không đổi nữa: đổi sẽ làm
            // đối soát và tiền COD của kiện đang đi lệch khỏi thực tế.
            if moneyChanged,
               !sqliteStore.payments(orderID: order.id).isEmpty {
                return .failure(
                    "Đơn đã có bản ghi thanh toán đối soát nên không sửa món, tiền hoặc khách được nữa. Ghi thêm khoản nhận/hoàn tiền để điều chỉnh.")
            }
            if moneyChanged,
               sqliteStore.shipments(orderID: order.id).contains(where: {
                   $0.status != .preparing && $0.status != .cancelled
               }) {
                return .failure(
                    "Kiện hàng đã bàn giao hãng vận chuyển nên không sửa món, tiền hoặc khách của đơn được nữa.")
            }
            order.createdAt = existing.createdAt
            // Mốc thu tiền giữ nguyên của bản đã lưu; bản sửa từ giao
            // diện cũ không có mốc cũng không xoá mốc doanh thu.
            order.paidAt = existing.paidAt ?? order.paidAt
        }
        if order.state.countsAsRevenue, order.paidAt == nil {
            order.paidAt = Date()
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
        guard sqliteStore.payments(orderID: id).isEmpty else {
            return .failure("Đơn đã có bản ghi thanh toán đối soát nên không xoá được. Hãy huỷ đơn và ghi hoàn tiền nếu cần.")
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

    // MARK: - Đối soát thanh toán

    public func allPayments() -> [SGPaymentRecord] { sqliteStore.allPayments() }
    public func allShipments() -> [SGShipment] { sqliteStore.allShipments() }

    /// Ghi một khoản tiền thật (nhận hoặc hoàn), có thể chưa gán đơn.
    /// Chặn ghi trùng mã giao dịch, ngày nhận ở tương lai và gán vào
    /// đơn không tồn tại. Gán đủ tiền thì đơn tự chuyển đã thanh toán
    /// (trừ tồn kho đúng một lần qua saveOrder); trả một phần thì đơn
    /// đang soạn chuyển chờ thanh toán. Không tự hạ trạng thái đơn đã
    /// thu tiền khi số tiền ghi chưa đủ — báo lệch để người bán xử lý.
    public func savePayment(_ rawPayment: SGPaymentRecord) -> SGCRMActionResult {
        var payment = rawPayment
        payment.reference = payment.reference
            .trimmingCharacters(in: .whitespacesAndNewlines)
        payment.note = payment.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if let error = payment.validationError { return .failure(error) }
        if payment.receivedAt > Date().addingTimeInterval(24 * 60 * 60) {
            return .failure("Ngày nhận tiền đang ở tương lai. Kiểm tra lại ngày trên sao kê rồi ghi lại.")
        }
        var order: SGOrder?
        if let orderID = payment.orderID {
            guard let found = sqliteStore.order(id: orderID) else {
                return .failure("Không tìm thấy đơn để gán khoản tiền này. Đơn có thể đã bị xoá.")
            }
            order = found
        }
        // Sửa/gán lại bản ghi đang đỡ trạng thái đã thanh toán của một
        // đơn khác cũng phải qua cùng cổng như assignPayment/delete.
        if let existing = sqliteStore.payment(id: payment.id),
           existing.orderID != payment.orderID,
           let oldOrderID = existing.orderID,
           let oldOrder = sqliteStore.order(id: oldOrderID),
           oldOrder.state.countsAsRevenue {
            let summary = SGReconciler.summary(
                order: oldOrder, payments: sqliteStore.payments(orderID: oldOrder.id))
            if summary.netVND - existing.signedAmountVND < oldOrder.totalVND {
                return .failure("Đơn \(oldOrder.shortCode) đang dựa vào khoản tiền này để đủ thanh toán nên không chuyển đi được.")
            }
        }
        if sqliteStore.allPayments().contains(where: { $0.isDuplicate(of: payment) }) {
            return .failure("Mã giao dịch này đã được ghi với cùng số tiền rồi. Kiểm tra hộp đối soát để không ghi tiền hai lần.")
        }
        payment.updatedAt = Date()
        guard sqliteStore.upsertPayment(payment) else {
            return .failure("Chưa lưu được bản ghi thanh toán. Thử lại sau.")
        }
        guard let order else {
            return .warning("Đã ghi khoản tiền vào hộp chờ đối soát. Gán vào đúng đơn khi kiểm tra xong nội dung chuyển khoản.")
        }
        return reconcileOrderAfterPayment(order: order, payment: payment)
    }

    /// Gán/gỡ một khoản tiền khỏi đơn (xác nhận gợi ý đối soát).
    public func assignPayment(
        paymentID: UUID, toOrderID orderID: UUID?
    ) -> SGCRMActionResult {
        guard var payment = sqliteStore.payment(id: paymentID) else {
            return .failure("Không tìm thấy bản ghi thanh toán này.")
        }
        if let currentOrderID = payment.orderID, orderID != currentOrderID,
           let current = sqliteStore.order(id: currentOrderID),
           current.state.countsAsRevenue {
            let summary = SGReconciler.summary(
                order: current, payments: sqliteStore.payments(orderID: current.id))
            if summary.netVND - payment.signedAmountVND < current.totalVND {
                return .failure("Đơn \(current.shortCode) đang dựa vào khoản tiền này để đủ thanh toán nên không gỡ/chuyển đi được. Ghi hoàn tiền hoặc huỷ đơn trước.")
            }
        }
        payment.orderID = orderID
        return savePayment(payment)
    }

    public func deletePayment(id: UUID) -> SGCRMActionResult {
        guard let payment = sqliteStore.payment(id: id) else {
            return .failure("Không tìm thấy bản ghi thanh toán để xoá.")
        }
        if let orderID = payment.orderID,
           let order = sqliteStore.order(id: orderID),
           order.state.countsAsRevenue {
            let summary = SGReconciler.summary(
                order: order, payments: sqliteStore.payments(orderID: order.id))
            if summary.netVND - payment.signedAmountVND < order.totalVND {
                return .failure("Xoá khoản này sẽ làm đơn \(order.shortCode) thiếu tiền so với trạng thái đã thanh toán. Ghi hoàn tiền thay vì xoá để giữ lịch sử đối soát.")
            }
        }
        return sqliteStore.deletePayment(id: id)
            ? .ok : .failure("Chưa xoá được bản ghi thanh toán. Thử lại sau.")
    }

    private func reconcileOrderAfterPayment(
        order: SGOrder, payment: SGPaymentRecord
    ) -> SGCRMActionResult {
        let summary = SGReconciler.summary(
            order: order, payments: sqliteStore.payments(orderID: order.id))
        switch summary.status {
        case .paid, .overpaid:
            if order.state == .draft || order.state == .awaitingPayment {
                var updated = order
                updated.state = .paid
                if updated.paidAt == nil || payment.receivedAt < updated.paidAt! {
                    updated.paidAt = payment.receivedAt
                }
                let result = saveOrder(updated)
                if result.isError {
                    return .warning("Đã ghi tiền nhưng chưa chuyển đơn sang đã thanh toán được: \(result.message ?? "kiểm tra lại tồn kho/trạng thái đơn.")")
                }
                return summary.status == .overpaid
                    ? .warning("Đơn \(order.shortCode) đã đủ tiền và khách trả thừa \(summary.overpaidVND)đ. Liên hệ khách để hoàn phần thừa.")
                    : .ok
            }
            return summary.status == .overpaid
                ? .warning("Khách trả thừa \(summary.overpaidVND)đ cho đơn \(order.shortCode). Liên hệ khách để hoàn phần thừa.")
                : .ok
        case .partial:
            if order.state == .draft {
                var updated = order
                updated.state = .awaitingPayment
                _ = saveOrder(updated)
            }
            return .warning("Đã ghi một phần cho đơn \(order.shortCode), còn thiếu \(summary.remainingVND)đ.")
        case .refundDue:
            return .warning("Đơn \(order.shortCode) đã huỷ nhưng đang giữ \(summary.netVND)đ của khách. Hoàn tiền và ghi khoản hoàn để đối soát về 0.")
        case .overRefunded:
            return .warning("Đã hoàn nhiều hơn số tiền đã nhận của đơn \(order.shortCode). Kiểm tra lại các bản ghi tiền.")
        case .unpaid, .paidWithoutRecord, .cancelled:
            if order.state.countsAsRevenue {
                return .warning("Số tiền đã ghi chưa đủ tổng đơn \(order.shortCode) nhưng đơn đang ở trạng thái \(order.state.title). Kiểm tra lại bản ghi tiền, hệ thống không tự hạ trạng thái đơn.")
            }
            return .ok
        }
    }

    // MARK: - Vận chuyển / mã vận đơn

    /// Lưu vận đơn và đồng bộ trạng thái đơn theo kiện: bàn giao hãng
    /// thì đơn đã thanh toán chuyển đang giao, giao thành công thì đơn
    /// đang giao chuyển đã giao. Đơn COD chưa thu tiền giữ nguyên chờ
    /// thanh toán (không tính doanh thu trước khi thu COD) và được
    /// nhắc rõ. Trùng mã vận đơn cùng hãng ở đơn khác bị chặn.
    public func saveShipment(_ rawShipment: SGShipment) -> SGCRMActionResult {
        var shipment = rawShipment
        shipment.trackingCode = SGShipment.normalizedTrackingCode(shipment.trackingCode)
        shipment.carrierName = shipment.carrierName
            .trimmingCharacters(in: .whitespacesAndNewlines)
        shipment.note = shipment.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if let error = shipment.validationError { return .failure(error) }
        guard let order = sqliteStore.order(id: shipment.orderID) else {
            return .failure("Không tìm thấy đơn của vận đơn này. Đơn có thể đã bị xoá.")
        }
        if order.state == .cancelled,
           shipment.status != .cancelled, shipment.status != .returned {
            return .failure("Đơn \(order.shortCode) đã huỷ nên không tạo/cập nhật vận đơn đang giao được.")
        }
        if let existing = sqliteStore.shipment(id: shipment.id) {
            guard existing.orderID == shipment.orderID else {
                return .failure("Vận đơn không chuyển sang đơn khác được. Tạo vận đơn mới cho đơn kia.")
            }
            guard existing.status.canTransition(to: shipment.status) else {
                return .failure("Vận đơn đang ở trạng thái “\(existing.status.title)” nên không chuyển sang “\(shipment.status.title)” được.")
            }
            shipment.createdAt = existing.createdAt
            shipment.shippedAt = shipment.shippedAt ?? existing.shippedAt
            shipment.deliveredAt = shipment.deliveredAt ?? existing.deliveredAt
        }
        if !shipment.trackingCode.isEmpty,
           sqliteStore.allShipments().contains(where: {
               $0.id != shipment.id
                   && $0.carrier == shipment.carrier
                   && $0.trackingCode == shipment.trackingCode
                   && $0.status != .cancelled
           }) {
            return .failure("Mã vận đơn \(shipment.trackingCode) của \(shipment.carrierTitle) đã gắn với một kiện khác. Kiểm tra lại mã hãng cấp.")
        }
        if shipment.codAmountVND > order.totalVND {
            return .failure("Tiền COD của kiện lớn hơn tổng tiền đơn \(order.shortCode). Kiểm tra lại số COD trước khi lưu.")
        }
        let now = Date()
        if shipment.status.isActive || shipment.status == .delivered
            || shipment.status == .returned {
            if shipment.shippedAt == nil { shipment.shippedAt = now }
        }
        if shipment.status == .delivered, shipment.deliveredAt == nil {
            shipment.deliveredAt = now
        }
        shipment.updatedAt = now
        guard sqliteStore.upsertShipment(shipment) else {
            return .failure("Chưa lưu được vận đơn. Thử lại sau.")
        }
        // Đồng bộ trạng thái đơn, không đụng tiền/tồn kho ngoài các
        // chuyển trạng thái hợp lệ sẵn có của saveOrder.
        if shipment.status == .delivered, order.state == .shipped {
            var updated = order
            updated.state = .delivered
            let result = saveOrder(updated)
            if result.isError {
                return .warning("Đã lưu vận đơn giao thành công nhưng chưa chuyển đơn sang đã giao được: \(result.message ?? "kiểm tra lại đơn.")")
            }
            if shipment.codAmountVND > 0 {
                let collected = sqliteStore.payments(orderID: order.id)
                    .filter { $0.method == .cod && $0.direction == .received }
                    .reduce(0) { $0 > Int.max - $1.amountVND ? Int.max : $0 + $1.amountVND }
                if collected < shipment.codAmountVND {
                    return .warning("Kiện đã giao, còn \(shipment.codAmountVND - collected)đ COD chưa ghi nhận thu. Ghi khoản COD khi hãng đối soát trả tiền.")
                }
            }
            return .ok
        }
        if shipment.status.isActive, order.state == .paid {
            var updated = order
            updated.state = .shipped
            let result = saveOrder(updated)
            if result.isError {
                return .warning("Đã lưu vận đơn nhưng chưa chuyển đơn sang đang giao được: \(result.message ?? "kiểm tra lại đơn.")")
            }
            return .ok
        }
        if shipment.status.isActive,
           order.state == .draft || order.state == .awaitingPayment {
            return .warning("Kiện đang giao theo COD/chưa thu tiền: đơn \(order.shortCode) vẫn ở trạng thái \(order.state.title) và chưa tính doanh thu cho tới khi ghi nhận thu tiền.")
        }
        if shipment.status == .delivered, shipment.codAmountVND > 0 {
            let collected = sqliteStore.payments(orderID: order.id)
                .filter { $0.method == .cod && $0.direction == .received }
                .reduce(0) { $0 > Int.max - $1.amountVND ? Int.max : $0 + $1.amountVND }
            if collected < shipment.codAmountVND {
                return .warning("Kiện đã giao, còn \(shipment.codAmountVND - collected)đ COD chưa ghi nhận thu. Ghi khoản COD khi hãng đối soát trả tiền, rồi chuyển đơn qua đã thanh toán/đang giao/đã giao.")
            }
        }
        if shipment.status == .returned {
            return .warning("Kiện đã hoàn về shop. Kiểm tra hàng hoàn, nhập lại kho và hoàn tiền cho khách nếu đã thu; hệ thống không tự huỷ đơn hay hoàn tồn kho.")
        }
        if shipment.status == .deliveryFailed {
            return .warning("Kiện giao không thành công. Liên hệ khách/hãng để giao lại hoặc hoàn về, tiền COD chưa thu được.")
        }
        return .ok
    }

    public func deleteShipment(id: UUID) -> SGCRMActionResult {
        guard let shipment = sqliteStore.shipment(id: id) else {
            return .failure("Không tìm thấy vận đơn để xoá.")
        }
        guard shipment.status == .preparing || shipment.status == .cancelled else {
            return .failure("Kiện đã bàn giao hãng nên không xoá vận đơn được, để giữ lịch sử giao hàng và đối soát COD.")
        }
        return sqliteStore.deleteShipment(id: id)
            ? .ok : .failure("Chưa xoá được vận đơn. Thử lại sau.")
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
            bankAccount: bank.isConfigured ? bank : nil,
            payments: sqliteStore.allPayments(),
            shipments: sqliteStore.allShipments())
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
            currentBankAccount: loadBankAccountConfig(),
            currentPayments: sqliteStore.allPayments(),
            currentShipments: sqliteStore.allShipments())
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
        // Tiền/vận đơn khôi phục sau đơn (gán đơn phải tồn tại). Chỉ
        // bổ sung bản máy chưa có theo luật gộp ở Core, không ghi đè
        // bản ghi tiền hiện tại và không nhân đôi giao dịch trùng mã.
        for payment in merged.payments where !sqliteStore.upsertPayment(payment) {
            failedWrites += 1
        }
        for shipment in merged.shipments where !sqliteStore.upsertShipment(shipment) {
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
