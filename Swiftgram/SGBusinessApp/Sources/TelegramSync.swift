import Foundation
import SGBusinessCore
import SGUnifiedInbox

/// Ảnh chụp danh bạ Telegram do tầng Swiftgram gốc trích xuất.
/// Module Business không import TelegramCore: điểm nối chỉ truyền dữ liệu trung lập.
public struct SGTelegramContactSnapshot: Equatable, Sendable {
    public var peerID: Int64
    public var displayName: String
    public var phone: String?
    public var username: String?
    public init(peerID: Int64, displayName: String, phone: String? = nil, username: String? = nil) {
        self.peerID = peerID; self.displayName = displayName; self.phone = phone; self.username = username
    }
}

public extension SGBusinessApp {
    /// Đồng bộ nick Telegram đang đăng nhập + danh bạ vào CRM.
    /// Khách cũ giữ nguyên giai đoạn/nhãn/opt-out, chỉ cập nhật tên/số điện thoại.
    @discardableResult
    func syncTelegramAccount(accountID: String, displayName: String, contacts: [SGTelegramContactSnapshot]) -> Int {
        let cleanID = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else { return 0 }
        let key = SGAccountKey(platform: .telegram, localAccountID: cleanID)
        let existingAccount = coordinator.store.allAccounts().first { $0.key == key }
        coordinator.store.upsertAccount(SGBusinessAccount(
            key: key,
            displayName: displayName.isEmpty ? (existingAccount?.displayName ?? "Telegram") : displayName,
            state: .active, proxyID: existingAccount?.proxyID,
            allowsNoProxy: existingAccount?.proxyID == nil,
            dailySendLimit: existingAccount?.dailySendLimit ?? 100))
        var customers = coordinator.store.allCustomers()
        var synced = 0
        for contact in contacts where contact.peerID != 0 {
            let identity = SGCustomerIdentity(platform: .telegram, remoteUserID: String(contact.peerID), account: key)
            if let index = customers.firstIndex(where: { $0.identities.contains(identity) }) {
                if !contact.displayName.isEmpty { customers[index].displayName = contact.displayName }
                if let phone = contact.phone, !phone.isEmpty { customers[index].phone = phone }
                coordinator.store.upsertCustomer(customers[index])
            } else {
                let name = contact.displayName.isEmpty ? (contact.username.map { "@" + $0 } ?? "Khách Telegram") : contact.displayName
                let customer = SGCustomer(displayName: name, phone: contact.phone, identities: [identity])
                customers.append(customer)
                coordinator.store.upsertCustomer(customer)
            }
            synced += 1
        }
        return synced
    }

    /// Đổ tóm tắt hội thoại Telegram vào hộp thư chung + lưu bền vững.
    /// Không sao chép lịch sử tin nhắn, không chèn peer giả vào Postbox.
    /// Đường một lần (danh sách từng phần): chỉ upsert, không suy ra xoá
    /// từ việc vắng mặt. Đồng bộ liên tục dùng `applyTelegramChatListChanges`.
    @discardableResult
    func syncTelegramConversations(_ snapshots: [SGTelegramConversationSnapshot]) -> Int {
        let summaries = SGTelegramInboxAdapter.summaries(from: snapshots)
        applyTelegramChatListChanges(summaries.map(SGInboxChange.upsert))
        return summaries.count
    }

    /// Baseline diff cho một nick, seed từ tóm tắt Telegram đã lưu bền
    /// vững của đúng nick đó. Nhờ vậy lần phát đầy đủ đầu tiên sau khi
    /// mở lại app xoá được hội thoại đã lưu trữ/xoá từ phiên trước.
    func telegramChatListSyncState(accountID: String) -> SGTelegramChatListSyncState {
        guard let account = SGTelegramInboxAdapter.accountKey(accountID: accountID) else {
            return SGTelegramChatListSyncState()
        }
        let previous = coordinator.store.conversations(platform: .telegram)
            .filter { $0.key.account == account }
        return SGTelegramChatListSyncState(previous: previous)
    }

    /// Áp một lô diff chat list Telegram: lưu bền vững từng thay đổi rồi
    /// cập nhật hộp thư chung đúng một lần cho cả lô (tránh reload/badge
    /// nhấp nháy theo từng dòng). Lô rỗng là no-op thật: engine phát lại
    /// danh sách không đổi không gây ghi DB hay vòng lặp giao diện.
    /// Chỉ nhận khoá Telegram; khoá Zalo/Facebook lọt vào bị bỏ qua để
    /// đường đồng bộ này không bao giờ xoá dữ liệu nền tảng khác.
    @discardableResult
    func applyTelegramChatListChanges(_ changes: [SGInboxChange]) -> Int {
        let telegramChanges = changes.filter { $0.key.account.platform == .telegram }
        guard !telegramChanges.isEmpty else { return 0 }
        for change in telegramChanges {
            switch change {
            case .upsert(let summary):
                coordinator.store.upsertConversation(summary)
            case .remove(let key):
                coordinator.store.deleteConversation(key)
            }
        }
        applyInboxChanges(telegramChanges)
        return telegramChanges.count
    }
}
