import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SGBusinessCore
import SGBusinessStorage

// MARK: - Connector ngân hàng / vận chuyển ở tầng app
//
// Cấu hình (không bí mật) lưu trong safety_state; khoá xác thực và
// khoá kiểm chữ ký webhook cất Keychain theo id kết nối, chỉ đọc vào
// bộ nhớ lúc gọi máy chủ. Đồng bộ đi qua đúng cổng ghi hiện có
// (`savePayment`/`saveShipment`) nên chống trùng tiền, luật chuyển
// trạng thái vận đơn và đồng bộ trạng thái đơn giữ nguyên như ghi tay.
// Chưa nối sẵn ngân hàng/hãng cụ thể nào: máy chủ là địa chỉ người
// dùng cấu hình (relay/dịch vụ trung gian của họ hoặc API hãng cấp
// theo hợp đồng generic, xem docs 27).

/// Chặn hai lần đồng bộ cùng một kết nối chạy chồng nhau (bấm hai
/// lần, hoặc đồng bộ tay trùng lúc đang chạy).
private final class SGConnectorInFlight: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: Set<UUID> = []

    func begin(_ id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return ids.insert(id).inserted
    }

    func end(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        ids.remove(id)
    }
}

private let sgConnectorInFlight = SGConnectorInFlight()

/// Vận chuyển HTTP thật bằng URLSession riêng: không cookie, timeout
/// ngắn, và chặn chuyển hướng sang máy chủ khác/giao thức khác để
/// header chứa khoá không bị gửi sang nơi khác.
public struct SGConnectorURLSessionTransport: SGConnectorTransport {
    public var timeout: TimeInterval

    public init(timeout: TimeInterval = 20) {
        self.timeout = timeout
    }

    private final class RedirectGuard: NSObject, URLSessionTaskDelegate,
        @unchecked Sendable {
        let allowedHost: String?

        init(allowedHost: String?) { self.allowedHost = allowedHost }

        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard request.url?.scheme?.lowercased() == "https",
                  request.url?.host == allowedHost else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }

    public func perform(
        _ request: SGConnectorHTTPRequest
    ) async throws -> SGConnectorHTTPResponse {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout * 2
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        #if !canImport(FoundationNetworking)
        configuration.waitsForConnectivity = false
        #endif
        let session = URLSession(
            configuration: configuration,
            delegate: RedirectGuard(allowedHost: request.url.host),
            delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var urlRequest = URLRequest(
            url: request.url, timeoutInterval: timeout)
        urlRequest.httpMethod = request.method
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        do {
            let (data, response) = try await session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else {
                throw SGConnectorError.transport(
                    "máy chủ không trả phản hồi HTTP.")
            }
            return SGConnectorHTTPResponse(
                statusCode: http.statusCode, data: data)
        } catch let error as SGConnectorError {
            throw error
        } catch {
            // Không đưa địa chỉ/header vào lỗi để tránh lộ khoá trong log.
            throw SGConnectorError.transport(error.localizedDescription)
        }
    }
}

extension SGBusinessApp {
    private static var connectorsKey: String { "crm.external-connectors.v1" }

    private static func secretRef(_ id: UUID) -> String {
        "connector.\(id.uuidString).secret"
    }

    private static func webhookSecretRef(_ id: UUID) -> String {
        "connector.\(id.uuidString).webhook-secret"
    }

    // MARK: Cấu hình + khoá Keychain

    public func loadConnectorConfigs() -> [SGExternalConnectorConfig] {
        sqliteStore.safetyValue(
            [SGExternalConnectorConfig].self, forKey: Self.connectorsKey)
            ?? []
    }

    private func persistConnectorConfigs(
        _ configs: [SGExternalConnectorConfig]
    ) -> Bool {
        sqliteStore.setSafetyValue(configs, forKey: Self.connectorsKey)
        return loadConnectorConfigs() == configs
    }

    public func connectorSummaries() -> [SGConnectorSummary] {
        let keychain = SGBusinessKeychain()
        return loadConnectorConfigs().map { config in
            SGConnectorSummary(
                config: config,
                hasSecret: ((try? keychain.get(
                    account: Self.secretRef(config.id))) ?? nil) != nil,
                hasWebhookSecret: ((try? keychain.get(
                    account: Self.webhookSecretRef(config.id))) ?? nil) != nil)
        }
    }

    /// Lưu cấu hình + khoá (khoá để trống khi sửa = giữ khoá cũ trong
    /// Keychain, như cấu hình AI/proxy). Trả nil khi thành công.
    public func saveConnector(
        _ rawConfig: SGExternalConnectorConfig,
        secret: String, webhookSecret: String
    ) -> String? {
        var config = rawConfig
        config.displayName = config.displayName
            .trimmingCharacters(in: .whitespacesAndNewlines)
        config.baseURLString = config.baseURLString
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let error = config.validationError { return error }
        let keychain = SGBusinessKeychain()
        let cleanSecret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSecret.isEmpty {
            do {
                try keychain.set(
                    Data(cleanSecret.utf8),
                    account: Self.secretRef(config.id))
            } catch {
                return "Không cất được khoá xác thực vào Keychain."
            }
        }
        let cleanWebhook = webhookSecret
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanWebhook.isEmpty {
            do {
                try keychain.set(
                    Data(cleanWebhook.utf8),
                    account: Self.webhookSecretRef(config.id))
            } catch {
                return "Không cất được khoá kiểm chữ ký webhook vào Keychain."
            }
        }
        var configs = loadConnectorConfigs()
        config.updatedAt = Date()
        if let index = configs.firstIndex(where: { $0.id == config.id }) {
            config.createdAt = configs[index].createdAt
            config.lastSyncAt = configs[index].lastSyncAt
            config.lastSyncMessage = configs[index].lastSyncMessage
            configs[index] = config
        } else {
            configs.append(config)
        }
        guard persistConnectorConfigs(configs) else {
            return "Chưa lưu được cấu hình kết nối. Thử lại sau."
        }
        return nil
    }

    /// Xoá kết nối cùng khoá Keychain của nó. Tiền/vận đơn đã đồng bộ
    /// trước đó giữ nguyên trong đối soát.
    public func deleteConnector(id: UUID) -> String? {
        var configs = loadConnectorConfigs()
        guard configs.contains(where: { $0.id == id }) else {
            return "Không tìm thấy kết nối này."
        }
        configs.removeAll { $0.id == id }
        guard persistConnectorConfigs(configs) else {
            return "Chưa xoá được cấu hình kết nối. Thử lại sau."
        }
        let keychain = SGBusinessKeychain()
        keychain.delete(account: Self.secretRef(id))
        keychain.delete(account: Self.webhookSecretRef(id))
        return nil
    }

    private func connectorSecret(_ id: UUID) -> String? {
        guard let data = (try? SGBusinessKeychain().get(
            account: Self.secretRef(id))) ?? nil else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func connectorWebhookSecret(_ id: UUID) -> String? {
        guard let data = (try? SGBusinessKeychain().get(
            account: Self.webhookSecretRef(id))) ?? nil else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func recordConnectorSync(
        id: UUID, at date: Date?, message: String
    ) {
        var configs = loadConnectorConfigs()
        guard let index = configs.firstIndex(where: { $0.id == id })
        else { return }
        if let date { configs[index].lastSyncAt = date }
        configs[index].lastSyncMessage = String(message.prefix(300))
        configs[index].updatedAt = Date()
        _ = persistConnectorConfigs(configs)
    }

    // MARK: Đồng bộ

    /// Đồng bộ một kết nối ngay. Tiền ngân hàng vào hộp chờ đối soát
    /// (không tự gán đơn); trạng thái vận đơn áp theo luật chuyển
    /// trạng thái hiện có. Lỗi một kiện không chặn các kiện còn lại,
    /// trừ lỗi xác thực thì dừng ngay.
    public func syncConnector(
        id: UUID,
        transport: any SGConnectorTransport = SGConnectorURLSessionTransport()
    ) async -> SGConnectorSyncSummary {
        var summary = SGConnectorSyncSummary()
        guard let config = loadConnectorConfigs()
            .first(where: { $0.id == id }) else {
            summary.isError = true
            summary.message = "Không tìm thấy kết nối này."
            return summary
        }
        guard config.isEnabled else {
            summary.isError = true
            summary.message = "Kết nối “\(config.displayName)” đang tắt. Bật kết nối rồi đồng bộ lại."
            return summary
        }
        if let error = config.validationError {
            summary.isError = true
            summary.message = error
            return summary
        }
        guard sgConnectorInFlight.begin(id) else {
            summary.isError = true
            summary.message = "Kết nối này đang đồng bộ. Chờ lần đồng bộ hiện tại xong."
            return summary
        }
        defer { sgConnectorInFlight.end(id) }

        let client = SGConnectorClient(transport: transport)
        let secret = connectorSecret(id)
        // Lần đầu lấy 30 ngày gần nhất; lần sau chồng lấn 1 ngày để
        // không sót giao dịch đến muộn — chống trùng mã giao dịch giữ
        // cho không ghi tiền hai lần.
        let since = config.lastSyncAt.map {
            $0.addingTimeInterval(-24 * 60 * 60)
        } ?? Date().addingTimeInterval(-30 * 24 * 60 * 60)
        do {
            switch (config.kind, config.mode) {
            case (.bank, .restPoll):
                let transactions = try await client.fetchBankTransactions(
                    config: config, secret: secret, since: since)
                applyBankTransactions(
                    transactions, config: config, into: &summary)
            case (.carrier, .restPoll):
                try await syncCarrierByPolling(
                    client: client, config: config, secret: secret,
                    into: &summary)
            case (_, .webhookInbox):
                let result = try await client.fetchWebhookEvents(
                    config: config, secret: secret,
                    webhookSecret: connectorWebhookSecret(id), since: since)
                summary.skippedInvalid += result.invalidEvents
                if result.rejectedSignatures > 0 {
                    summary.failed += result.rejectedSignatures
                }
                if config.kind == .bank {
                    applyBankTransactions(
                        result.bankTransactions, config: config,
                        into: &summary)
                } else {
                    applyCarrierUpdates(
                        result.shipmentUpdates, config: config,
                        into: &summary)
                }
                if result.rejectedSignatures > 0 {
                    summary.message += " Bỏ \(result.rejectedSignatures) sự kiện sai chữ ký webhook — kiểm tra khoá webhook của relay."
                }
            }
        } catch let error as SGConnectorError {
            summary.isError = true
            summary.message = error.userMessage
            recordConnectorSync(id: id, at: nil, message: summary.message)
            return summary
        } catch {
            summary.isError = true
            summary.message = "Đồng bộ chưa xong: \(error.localizedDescription)"
            recordConnectorSync(id: id, at: nil, message: summary.message)
            return summary
        }
        if summary.message.isEmpty {
            summary.message = Self.syncMessage(config: config, summary: summary)
        }
        recordConnectorSync(id: id, at: Date(), message: summary.message)
        return summary
    }

    private static func syncMessage(
        config: SGExternalConnectorConfig,
        summary: SGConnectorSyncSummary
    ) -> String {
        switch config.kind {
        case .bank:
            var parts = ["Đã ghi \(summary.importedPayments) khoản tiền vào hộp chờ đối soát"]
            if summary.skippedDuplicates > 0 {
                parts.append("bỏ \(summary.skippedDuplicates) khoản trùng mã giao dịch")
            }
            if summary.skippedInvalid > 0 {
                parts.append("bỏ \(summary.skippedInvalid) khoản không đọc được")
            }
            if summary.failed > 0 {
                parts.append("\(summary.failed) khoản chưa ghi được")
            }
            return parts.joined(separator: ", ") + ". Vào Đối soát thanh toán để gán đơn."
        case .carrier:
            var parts = ["Đã cập nhật \(summary.updatedShipments) kiện"]
            if summary.skippedUnchanged > 0 {
                parts.append("\(summary.skippedUnchanged) kiện không đổi")
            }
            if summary.skippedInvalid > 0 {
                parts.append("bỏ \(summary.skippedInvalid) trạng thái chưa có trong ánh xạ/không chuyển được")
            }
            if summary.failed > 0 {
                parts.append("\(summary.failed) kiện lỗi khi hỏi máy chủ")
            }
            return parts.joined(separator: ", ") + "."
        }
    }

    private func applyBankTransactions(
        _ transactions: [SGExternalBankTransaction],
        config: SGExternalConnectorConfig,
        into summary: inout SGConnectorSyncSummary
    ) {
        let plan = SGConnectorSyncPlanner.planBankImport(
            transactions: transactions,
            existingPayments: sqliteStore.allPayments(),
            connectorName: config.displayName)
        summary.skippedDuplicates += plan.skippedDuplicates
        summary.skippedInvalid += plan.skippedInvalid
        for payment in plan.paymentsToImport {
            let result = savePayment(payment)
            if result.isError {
                // Trùng phát sinh giữa lúc lập kế hoạch và ghi vẫn là
                // bỏ qua an toàn, không phải lỗi mất tiền.
                if (result.message ?? "").contains("đã được ghi") {
                    summary.skippedDuplicates += 1
                } else {
                    summary.failed += 1
                }
            } else {
                summary.importedPayments += 1
            }
        }
    }

    private func syncCarrierByPolling(
        client: SGConnectorClient, config: SGExternalConnectorConfig,
        secret: String?, into summary: inout SGConnectorSyncSummary
    ) async throws {
        let targets = SGConnectorSyncPlanner.shipmentsToSync(
            shipments: sqliteStore.allShipments(), config: config)
        if targets.isEmpty {
            summary.message = "Không có kiện đang giao nào có mã vận đơn để hỏi trạng thái."
            return
        }
        for shipment in targets {
            do {
                let update = try await client.fetchShipmentUpdate(
                    config: config, secret: secret,
                    trackingCode: shipment.trackingCode)
                applyCarrierUpdate(
                    shipment: shipment, update: update, config: config,
                    into: &summary)
            } catch let error as SGConnectorError {
                // Sai khoá/thiếu quyền thì mọi kiện sau cũng lỗi:
                // dừng ngay thay vì gọi máy chủ hàng chục lần.
                if case .httpStatus(let status) = error,
                   status == 401 || status == 403 {
                    throw error
                }
                if error == .missingSecret { throw error }
                summary.failed += 1
            }
        }
    }

    private func applyCarrierUpdates(
        _ updates: [SGExternalShipmentUpdate],
        config: SGExternalConnectorConfig,
        into summary: inout SGConnectorSyncSummary
    ) {
        let shipments = sqliteStore.allShipments()
        for update in updates {
            let matches = shipments.filter {
                $0.trackingCode == update.trackingCode
                    && $0.status != .returned && $0.status != .cancelled
                    && (config.carrier == nil || $0.carrier == config.carrier)
            }
            guard matches.count == 1, let shipment = matches.first else {
                // Không rõ kiện nào (chưa có mã này, hoặc trùng mã
                // nhiều kiện): không đoán, đếm là bỏ qua.
                summary.skippedInvalid += 1
                continue
            }
            applyCarrierUpdate(
                shipment: shipment, update: update, config: config,
                into: &summary)
        }
    }

    private func applyCarrierUpdate(
        shipment: SGShipment, update: SGExternalShipmentUpdate,
        config: SGExternalConnectorConfig,
        into summary: inout SGConnectorSyncSummary
    ) {
        switch SGConnectorSyncPlanner.planCarrierUpdate(
            shipment: shipment, update: update,
            statusMapping: config.statusMapping) {
        case .updated(let updated):
            let result = saveShipment(updated)
            if result.isError {
                summary.failed += 1
            } else {
                summary.updatedShipments += 1
            }
        case .unchanged:
            summary.skippedUnchanged += 1
        case .unmappedStatus, .invalidTransition:
            summary.skippedInvalid += 1
        }
    }

    // MARK: Kiểm tra kết nối (không ghi dữ liệu)

    /// Gọi thử máy chủ với cấu hình/khoá hiện tại, không ghi tiền hay
    /// đổi vận đơn. Vận chuyển REST cần một mã vận đơn mẫu để tra thử.
    public func testConnector(
        id: UUID, sampleTrackingCode: String = "",
        transport: any SGConnectorTransport = SGConnectorURLSessionTransport()
    ) async -> SGConnectorSyncSummary {
        var summary = SGConnectorSyncSummary()
        guard let config = loadConnectorConfigs()
            .first(where: { $0.id == id }) else {
            summary.isError = true
            summary.message = "Không tìm thấy kết nối này. Lưu cấu hình trước khi kiểm tra."
            return summary
        }
        let client = SGConnectorClient(transport: transport)
        let secret = connectorSecret(id)
        do {
            switch (config.kind, config.mode) {
            case (.bank, .restPoll):
                let transactions = try await client.fetchBankTransactions(
                    config: config, secret: secret, since: Date())
                summary.message = "Kết nối được. Máy chủ trả \(transactions.count) giao dịch trong khoảng kiểm tra; chưa ghi khoản nào vào đối soát."
            case (.carrier, .restPoll):
                let code = SGShipment.normalizedTrackingCode(sampleTrackingCode)
                guard code.count >= 4 else {
                    summary.isError = true
                    summary.message = "Nhập một mã vận đơn thật của hãng để tra thử kết nối."
                    return summary
                }
                let update = try await client.fetchShipmentUpdate(
                    config: config, secret: secret, trackingCode: code)
                let mapped = config.statusMapping[
                    update.rawStatus.lowercased()]
                summary.message = mapped != nil
                    ? "Kết nối được. Máy chủ báo trạng thái “\(update.rawStatus)” cho mã \(code); chưa đổi vận đơn nào."
                    : "Kết nối được nhưng trạng thái “\(update.rawStatus)” chưa có trong ánh xạ. Thêm dòng ánh xạ cho trạng thái này trước khi đồng bộ."
                summary.isError = mapped == nil
            case (_, .webhookInbox):
                let result = try await client.fetchWebhookEvents(
                    config: config, secret: secret,
                    webhookSecret: connectorWebhookSecret(id), since: Date())
                let total = result.bankTransactions.count
                    + result.shipmentUpdates.count
                summary.message = "Kết nối được tới relay. Có \(total) sự kiện đúng chữ ký trong khoảng kiểm tra, \(result.rejectedSignatures) sự kiện sai chữ ký; chưa xử lý sự kiện nào."
                summary.isError = result.rejectedSignatures > 0
            }
        } catch let error as SGConnectorError {
            summary.isError = true
            summary.message = error.userMessage
        } catch {
            summary.isError = true
            summary.message = "Kiểm tra chưa xong: \(error.localizedDescription)"
        }
        return summary
    }
}
