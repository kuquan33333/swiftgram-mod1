import Foundation
import SGBusinessCore
import SGUnifiedInbox

/// Nối tin Telegram mới (đã qua `SGTelegramInboundGate` ở tầng
/// TelegramUI) vào AutomationExecutor.
///
/// Listener gốc nghe diff đỉnh chat list root + lưu trữ của mọi nick
/// đang đăng nhập; cổng lọc bảo đảm baseline không replay lịch sử,
/// dedupe/watermark, chỉ tin chữ thuần mới, cặp echo local->cloud
/// gộp một lần. File này chỉ chuẩn hoá ứng viên thành sự kiện +
/// tóm tắt + khách rồi gọi executor với route Telegram tường minh:
/// - 1-1: keyword/AI trả lời qua job `telegramMessage` + sender gốc.
/// - Nhóm: route `.telegram(isGroup: true)` để executor chặn AI
///   (`group-ai-disabled` -> handoff), keyword vẫn chạy có trần.
/// - Tin của chính nick: executor phân biệt echo automation (vân tay
///   nội dung, không takeover) với người thật gửi tay (ghi manual
///   takeover bền vững, automation dừng đủ cooldown).
/// - Bot/tài khoản dịch vụ: cờ đi kèm sự kiện, coordinator bỏ qua
///   `self-bot-system` kèm nhật ký như Zalo/Facebook.
///
/// Không sao chép lịch sử tin Telegram vào DB Business (chat gốc đã
/// là nơi đọc); chỉ tóm tắt hội thoại + khách CRM được cập nhật,
/// giống đồng bộ chat list.
extension SGBusinessApp {
    /// Nhận một lô ứng viên tin mới của một nick. Chuẩn bị khách/tóm
    /// tắt đồng bộ theo thứ tự, thực thi automation bất đồng bộ;
    /// executor tự xếp thứ tự theo từng hội thoại nên tin cùng hội
    /// thoại không đảo, hội thoại khác không chờ AI của nhau.
    public func handleTelegramInbound(
        _ candidates: [SGTelegramInboundCandidate],
        now: Date = Date()
    ) {
        for candidate in candidates {
            guard let prepared = prepareTelegramInbound(candidate) else {
                continue
            }
            let consent = loadConsentRecords()
            let executor = automationExecutor
            Task {
                _ = await executor?.execute(
                    event: prepared.event,
                    summary: prepared.summary,
                    customer: prepared.customer,
                    consentRecords: consent,
                    route: .telegram(
                        isGroup: candidate.snapshot.kind == .group),
                    now: now)
            }
        }
    }

    private struct PreparedTelegramInbound: Sendable {
        var event: SGInboundEvent
        var summary: SGConversationSummary
        var customer: SGCustomer?
    }

    private func prepareTelegramInbound(
        _ candidate: SGTelegramInboundCandidate
    ) -> PreparedTelegramInbound? {
        let snapshot = candidate.snapshot
        guard let account = SGTelegramInboxAdapter.accountKey(
                accountID: snapshot.accountID),
              let conversation = SGTelegramInboxAdapter.conversationKey(
                accountID: snapshot.accountID, peerID: snapshot.peerID)
        else { return nil }

        ensureTelegramAccountRecord(account)
        let customer = telegramCustomer(
            account: account, candidate: candidate)
        let existing = coordinator.store
            .conversations(platform: .telegram)
            .first { $0.key == conversation }
        let summary = Self.telegramInboundSummary(
            candidate: candidate,
            conversation: conversation,
            existing: existing,
            customerID: customer?.id)
        coordinator.store.upsertConversation(summary)
        applyInboxUpsert(summary)
        return PreparedTelegramInbound(
            event: Self.telegramInboundEvent(
                candidate: candidate, conversation: conversation),
            summary: summary,
            customer: customer)
    }

    /// Nick không active có thể chưa từng qua đồng bộ danh bạ: tạo
    /// bản ghi để coordinator không bỏ qua `unknown-account`. Bản ghi
    /// đã có giữ nguyên trạng thái người dùng chọn (paused/restricted
    /// vẫn chặn gửi); chỉ `loggedOut` được mở lại vì listener chỉ
    /// chạy cho nick engine gốc xác nhận đang đăng nhập.
    private func ensureTelegramAccountRecord(_ account: SGAccountKey) {
        if var existing = coordinator.store.account(for: account) {
            if existing.state == .loggedOut {
                existing.state = .active
                coordinator.store.upsertAccount(existing)
            }
            return
        }
        coordinator.store.upsertAccount(SGBusinessAccount(
            key: account, displayName: "Telegram", state: .active,
            allowsNoProxy: true))
    }

    /// Khách CRM cho hội thoại 1-1: identity theo peerID đóng gói
    /// namespace, khớp đồng bộ danh bạ (`syncTelegramAccount`) nên
    /// không tạo khách trùng. Nhóm/bot/dịch vụ không tạo khách;
    /// tin của chính nick chỉ tra khách đã có.
    private func telegramCustomer(
        account: SGAccountKey,
        candidate: SGTelegramInboundCandidate
    ) -> SGCustomer? {
        let snapshot = candidate.snapshot
        guard snapshot.kind == .direct,
              !snapshot.authorIsBot,
              !snapshot.authorIsService else { return nil }
        let identity = SGCustomerIdentity(
            platform: .telegram,
            remoteUserID: String(snapshot.peerID),
            account: account)
        if let existing = coordinator.store.allCustomers().first(where: {
            $0.identities.contains(identity)
        }) {
            return existing
        }
        guard candidate.classification == .incomingText else { return nil }
        let name = [snapshot.title, snapshot.authorName]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "Khách Telegram"
        let customer = SGCustomer(
            displayName: name, identities: [identity])
        coordinator.store.upsertCustomer(customer)
        return customer
    }

    /// Sự kiện chuẩn hoá cho coordinator/executor. Khoá tin là
    /// namespace_id gốc nên dedupe bền vững + idempotency job khớp
    /// qua restart/đổi nick.
    static func telegramInboundEvent(
        candidate: SGTelegramInboundCandidate,
        conversation: SGConversationKey
    ) -> SGInboundEvent {
        let snapshot = candidate.snapshot
        return SGInboundEvent(
            message: SGMessageKey(
                conversation: conversation,
                remoteMessageID: snapshot.remoteMessageID),
            senderID: snapshot.authorPeerID.map(String.init)
                ?? String(snapshot.peerID),
            text: snapshot.text,
            receivedAt: snapshot.receivedAt,
            isFromSelf: candidate.classification == .selfText,
            isBot: snapshot.authorIsBot,
            isSystem: snapshot.authorIsService)
    }

    /// Tóm tắt hội thoại từ tin mới, giữ nhãn/khách/ghim CRM đã gắn
    /// để listener không xoá dữ liệu đồng bộ chat list đã ghi.
    static func telegramInboundSummary(
        candidate: SGTelegramInboundCandidate,
        conversation: SGConversationKey,
        existing: SGConversationSummary?,
        customerID: UUID?
    ) -> SGConversationSummary {
        let snapshot = candidate.snapshot
        let title = snapshot.title
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let preview = snapshot.text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return SGConversationSummary(
            key: conversation,
            kind: snapshot.kind,
            title: title.isEmpty
                ? (existing?.title ?? String(snapshot.peerID)) : title,
            avatarCacheKey: existing?.avatarCacheKey,
            lastMessagePreview: String(
                preview.prefix(SGTelegramInboxAdapter.previewLimit)),
            lastMessageAt: snapshot.receivedAt,
            unreadCount: snapshot.unreadCount,
            isPinned: existing?.isPinned ?? false,
            isMuted: snapshot.isMuted,
            customerID: customerID ?? existing?.customerID,
            tags: existing?.tags ?? [],
            needsReply: candidate.classification == .incomingText
                && snapshot.kind != .channel)
    }
}
