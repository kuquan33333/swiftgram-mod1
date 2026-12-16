import Foundation
import SGBusinessCore
import SGBusinessUI
import SGFacebookPage
import SGZaloWeb

/// Provider tầng app cho màn chat Zalo/Fanpage và mục Nhóm.
///
/// Trước vòng này UI đã có `SGChatActions`/`SGGroupsView` nhưng không nơi
/// nào cấp provider thật nên mở hội thoại chỉ thấy "chưa nối". File này là
/// điểm nối duy nhất: lịch sử tin bền vững trong SQLite (safety_state),
/// gửi tay đi qua cùng hàng đợi job của automation (claim nguyên tử,
/// spacing/circuit/cửa sổ 24h kiểm tra lúc gửi), AI gợi ý dùng cấu hình +
/// catalog đã lưu, transport nhóm Zalo dùng chung phiên/cổng proxy của nick.
/// Media/file Zalo cũng đi qua hàng đợi job đó (kênh zaloMedia, file
/// staged trong outbox), không gửi thẳng bypass spacing/circuit.
extension SGBusinessApp {

    // MARK: - Kho lịch sử tin

    private struct StoredChatMessage: Codable {
        var id: String
        var text: String
        var isOutgoing: Bool
        var senderName: String?
        var sentAt: Date
        var state: String
        /// Nhãn đính kèm chưa hiển thị được (Ảnh/File/Ghi âm...);
        /// nil = tin chữ. Optional để bản ghi cũ vẫn giải mã được.
        var kindLabel: String?
        /// Media mình gửi: nhãn + tên file để bong bóng hiện đúng sau
        /// khi mở lại app. Optional để bản ghi cũ vẫn giải mã được.
        var mediaLabel: String?
        var mediaFileNames: [String]?
        /// Media đến đã chuẩn hoá (thumbnail/nhãn/link https an
        /// toàn). Optional để bản ghi cũ vẫn giải mã được; decode
        /// của model tự lọc lại link không an toàn.
        var incomingMedia: [SGIncomingMediaAttachment]?
    }

    /// Tin đến dạng đính kèm được listener/relay rút thành "[image]"
    /// "[file]"... khi chưa bóc được attachments: hiện nhãn chưa
    /// hỗ trợ rõ ràng, không vẽ bong bóng chữ giả. Có attachments
    /// thật thì đi đường `chatContent(caption:attachments:)`.
    static func chatContent(
        fromIncomingText raw: String
    ) -> (text: String, kind: SGChatMessageKind) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let labels = [
            "[image]": "Ảnh", "[photo]": "Ảnh", "[video]": "Video",
            "[audio]": "Ghi âm", "[voice]": "Ghi âm", "[file]": "File",
            "[sticker]": "Nhãn dán", "[attachment]": "Đính kèm",
            "[gif]": "GIF", "[link]": "Liên kết", "[other]": "Đính kèm",
        ]
        if let label = labels[trimmed.lowercased()] {
            return ("", .unsupported(label: label))
        }
        return (raw, .text)
    }

    /// Nội dung bong bóng cho tin đến có media thật: chú thích là
    /// text, attachments hiện thumbnail/nhãn/link an toàn. Chú
    /// thích dạng placeholder "[image]" không hiện lại thành chữ.
    static func chatContent(
        caption: String, attachments: [SGIncomingMediaAttachment]
    ) -> (text: String, kind: SGChatMessageKind) {
        guard !attachments.isEmpty else {
            return chatContent(fromIncomingText: caption)
        }
        let trimmed = caption.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let placeholders: Set<String> = [
            "[image]", "[photo]", "[video]", "[audio]", "[voice]",
            "[file]", "[sticker]", "[attachment]", "[gif]", "[link]",
            "[other]",
        ]
        return (placeholders.contains(trimmed) ? "" : caption,
                .incomingMedia(attachments))
    }

    /// Nhãn bong bóng media theo tên file (Ảnh/Video/GIF/File/Đính kèm).
    static func chatMediaLabel(fileNames: [String]) -> String {
        SGMediaAttachmentDraft.batchLabel(fileNames: fileNames)
    }

    /// Dịch mã lỗi job thành câu rõ ràng cho bong bóng failed/unknown.
    /// Mã lạ giữ nguyên dạng ngắn để còn tra cứu, không bịa nguyên nhân.
    static func chatStateDetail(for job: SGJob) -> String? {
        guard job.state == .failed || job.state == .deadLetter
            || job.state == .unknown else { return nil }
        let reason = job.lastError ?? ""
        let platformName = job.account.platform == .facebookPage
            ? "Fanpage" : "Zalo"
        if job.state == .unknown {
            if reason.hasPrefix("media-partial-") {
                return "Có thể đã gửi một phần. Kiểm tra trên \(platformName) trước, đừng gửi lại để tránh trùng."
            }
            return "Chưa rõ đã gửi hay chưa. Kiểm tra trên \(platformName) trước, đừng gửi lại để tránh trùng."
        }
        switch reason {
        case "session-expired":
            return "Phiên Zalo đã hết hạn. Đăng nhập lại nick rồi gửi lại."
        case "needs-login":
            return "Fanpage cần đăng nhập lại trước khi gửi. Kết nối lại Page rồi gửi lại."
        case "outside-window":
            return "Đã quá 24 giờ kể từ tin cuối của khách, Meta không cho nhắn tiếp."
        case "not-connected":
            return "Chưa kết nối được qua proxy của nick sau nhiều lần thử. Kiểm tra proxy rồi gửi lại."
        case "media-outbox-missing":
            return "File đã chọn không còn trên máy. Chọn lại ảnh/file rồi gửi."
        case "image-metadata-missing":
            return "Không đọc được kích thước ảnh. Chọn lại ảnh khác."
        case "bad-attachment", "empty-media-send":
            return "File không hợp lệ. Chọn lại ảnh/file khác."
        case "caption-needs-text-sender":
            return "Chưa gửi được chú thích kèm file. Thử gửi file không chú thích."
        default:
            break
        }
        if reason.hasPrefix("exceed-max-size-") {
            let mb = reason.dropFirst("exceed-max-size-".count)
                .replacingOccurrences(of: "mb", with: "")
            return "File vượt giới hạn dung lượng của Zalo (\(mb) MB). Chọn file nhẹ hơn."
        }
        if reason.hasPrefix("exceed-max-file-") {
            let count = reason.dropFirst("exceed-max-file-".count)
            return "Zalo chỉ nhận tối đa \(count) file một lần. Gửi thành nhiều lượt."
        }
        if reason.hasPrefix("restricted-extension-") {
            let ext = reason.dropFirst("restricted-extension-".count)
            return "Zalo không nhận file đuôi .\(ext). Đổi định dạng hoặc nén lại rồi gửi."
        }
        if reason.hasPrefix("zalo-") {
            return "Zalo từ chối gửi (\(reason)). Kiểm tra nick/hội thoại rồi gửi lại."
        }
        return reason.isEmpty ? nil : "Chưa gửi được (\(reason))."
    }

    private static func chatHistoryKey(_ conversation: SGConversationKey) -> String {
        // Tiền tố chứa nick để xoá nick dọn được theo prefix; phần hội
        // thoại mã hoá để ID chứa dấu phân cách không va chạm nhau.
        let encoded = Data(conversation.remoteConversationID.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "chat-history.v1.\(conversation.account.platform.rawValue)"
            + ".\(conversation.account.localAccountID).\(encoded)"
    }

    /// Ghi một tin vào lịch sử hội thoại (tối đa 200 tin gần nhất, chống
    /// trùng theo messageID). Gọi cho tin đến Zalo/Fanpage, tin gửi tay và
    /// tin automation đã xếp job.
    func recordChatMessage(
        conversation: SGConversationKey,
        messageID: String,
        text: String,
        isOutgoing: Bool,
        senderName: String? = nil,
        sentAt: Date = Date(),
        state: SGChatMessageState = .sent,
        kind: SGChatMessageKind = .text
    ) {
        let cleanID = messageID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else { return }
        let kindLabel: String?
        let mediaLabel: String?
        let mediaFileNames: [String]?
        let incomingMedia: [SGIncomingMediaAttachment]?
        switch kind {
        case .text:
            kindLabel = nil; mediaLabel = nil; mediaFileNames = nil
            incomingMedia = nil
        case .unsupported(let label):
            kindLabel = label; mediaLabel = nil; mediaFileNames = nil
            incomingMedia = nil
        case .media(let label, let fileNames):
            kindLabel = nil; mediaLabel = label; mediaFileNames = fileNames
            incomingMedia = nil
        case .incomingMedia(let attachments):
            kindLabel = nil; mediaLabel = nil; mediaFileNames = nil
            incomingMedia = SGIncomingMediaAttachment.normalized(attachments)
        }
        providerLock.lock()
        defer { providerLock.unlock() }
        let key = Self.chatHistoryKey(conversation)
        var stored = sqliteStore.safetyValue([StoredChatMessage].self, forKey: key) ?? []
        if let index = stored.firstIndex(where: { $0.id == cleanID }) {
            // Tin đã có: chỉ cập nhật trạng thái khi chưa kết thúc,
            // không hạ sent/failed/unknown xuống queued vì bản sao cũ.
            let current = SGChatMessageState(rawValue: stored[index].state) ?? .sent
            if current == .queued || current == .sending {
                stored[index].state = state.rawValue
            }
        } else {
            if isOutgoing, state == .queued {
                // Gửi lại sau khi thất bại tạo job mới: bỏ bong bóng
                // failed cùng nội dung để nạp lại không nhân đôi tin.
                // Media so cả tên file: hai lô khác nhau cùng chú
                // thích trống không được xoá nhầm bong bóng của nhau.
                stored.removeAll {
                    $0.isOutgoing && $0.state == SGChatMessageState.failed.rawValue
                        && $0.text == text
                        && $0.kindLabel == kindLabel
                        && $0.mediaLabel == mediaLabel
                        && $0.mediaFileNames == mediaFileNames
                }
            }
            stored.append(StoredChatMessage(
                id: cleanID,
                text: String(text.prefix(4000)),
                isOutgoing: isOutgoing,
                senderName: senderName,
                sentAt: sentAt,
                state: state.rawValue,
                kindLabel: kindLabel,
                mediaLabel: mediaLabel,
                mediaFileNames: mediaFileNames,
                incomingMedia: incomingMedia))
        }
        stored.sort { $0.sentAt < $1.sentAt }
        if stored.count > 200 { stored.removeFirst(stored.count - 200) }
        sqliteStore.setSafetyValue(stored, forKey: key)
    }

    /// Trạng thái bong bóng theo job gửi bền vững.
    private static func chatState(for jobState: SGJobState) -> SGChatMessageState {
        switch jobState {
        case .succeeded: return .sent
        case .failed, .deadLetter, .cancelled: return .failed
        case .unknown: return .unknown
        case .running, .cancelRequested: return .sending
        case .draft, .validated, .queued, .paused: return .queued
        }
    }

    func chatHistory(conversation: SGConversationKey) -> [SGChatMessage] {
        providerLock.lock()
        defer { providerLock.unlock() }
        let key = Self.chatHistoryKey(conversation)
        var stored = sqliteStore.safetyValue([StoredChatMessage].self, forKey: key) ?? []
        // Đồng bộ trạng thái tin đang xếp/đang gửi theo job thật mỗi
        // lần nạp (màn chat nạp lặng định kỳ): queued -> sent/failed/
        // unknown hiện đúng, kể cả job xong khi chat đang đóng.
        var changed = false
        for index in stored.indices
        where stored[index].state == SGChatMessageState.queued.rawValue
            || stored[index].state == SGChatMessageState.sending.rawValue {
            guard let jobID = UUID(uuidString: stored[index].id),
                  let job = sqliteStore.job(id: jobID) else { continue }
            let synced = Self.chatState(for: job.state).rawValue
            if synced != stored[index].state {
                stored[index].state = synced
                changed = true
            }
        }
        if changed { sqliteStore.setSafetyValue(stored, forKey: key) }
        return stored.map { storedMessage in
            let state = SGChatMessageState(rawValue: storedMessage.state) ?? .sent
            let kind: SGChatMessageKind
            if let incoming = storedMessage.incomingMedia, !incoming.isEmpty {
                kind = .incomingMedia(incoming)
            } else if let mediaLabel = storedMessage.mediaLabel {
                kind = .media(
                    label: mediaLabel,
                    fileNames: storedMessage.mediaFileNames ?? [])
            } else if let kindLabel = storedMessage.kindLabel {
                kind = .unsupported(label: kindLabel)
            } else {
                kind = .text
            }
            // Lý do lỗi lấy từ job thật mỗi lần nạp, không lưu bản sao
            // trong lịch sử để tránh lệch khi job được xử lý tay.
            var detail: String?
            if storedMessage.isOutgoing,
               state == .failed || state == .unknown,
               let jobID = UUID(uuidString: storedMessage.id),
               let job = sqliteStore.job(id: jobID) {
                detail = Self.chatStateDetail(for: job)
            }
            return SGChatMessage(
                id: storedMessage.id, text: storedMessage.text,
                isOutgoing: storedMessage.isOutgoing,
                senderName: storedMessage.senderName,
                sentAt: storedMessage.sentAt,
                state: state, kind: kind, stateDetail: detail)
        }
    }

    /// Poll Fanpage khi mở/nạp lại chat, có throttle + chống chồng
    /// lượt: màn chat nạp lặng 3 giây/lần không được biến thành
    /// gọi relay 3 giây/lần.
    private func pollFanpageEventsForChat() async {
        let shouldPoll: Bool = {
            providerLock.lock()
            defer { providerLock.unlock() }
            if fanpageChatPollInFlight { return false }
            if let last = lastFanpageChatPollAt,
               Date().timeIntervalSince(last) < 15 { return false }
            fanpageChatPollInFlight = true
            lastFanpageChatPollAt = Date()
            return true
        }()
        guard shouldPoll else { return }
        _ = await pollFanpageEvents()
        // NSLock.lock() không dùng trực tiếp trong ngữ cảnh async
        // (lỗi biên dịch warnings-as-errors): khoá trong closure đồng bộ.
        let finishPoll: () -> Void = { [self] in
            providerLock.lock()
            defer { providerLock.unlock() }
            fanpageChatPollInFlight = false
        }
        finishPoll()
    }

    // MARK: - Provider chat

    func makeChatActions() -> SGChatActions {
        SGChatActions(
            onLoadMessages: { [weak self] summary in
                guard let self else { return (nil, "Ứng dụng chưa sẵn sàng.") }
                if summary.key.account.platform == .facebookPage {
                    // Kéo sự kiện đang chờ trên relay trước khi hiện lịch sử,
                    // để tin mới nhất không bị thiếu khi mở từ thông báo.
                    await self.pollFanpageEventsForChat()
                    // Job chữ/media đang xếp từ trước restart gửi
                    // tiếp khi mở chat, không nằm chờ lần gửi sau.
                    let pageID = summary.key.account.localAccountID
                    self.drainFacebookJobs(page: SGFacebookPage(
                        id: pageID, name: pageID,
                        accountKey: summary.key.account,
                        tokenRef: SGFBOAuth.tokenRef(pageID: pageID)))
                }
                return (self.chatHistory(conversation: summary.key), nil)
            },
            onSendText: { [weak self] summary, text in
                guard let self else { return (nil, "Ứng dụng chưa sẵn sàng.") }
                return await self.sendManualChatText(summary: summary, text: text)
            },
            onSendMedia: { [weak self] summary, caption, attachments in
                guard let self else { return (nil, "Ứng dụng chưa sẵn sàng.") }
                return self.sendManualChatMedia(
                    summary: summary, caption: caption, attachments: attachments)
            },
            onRetryMedia: { [weak self] summary, message in
                guard let self else { return (nil, "Ứng dụng chưa sẵn sàng.") }
                return self.retryManualChatMedia(summary: summary, message: message)
            },
            onSuggestReply: { [weak self] summary, messages in
                guard let self else { return (nil, "Ứng dụng chưa sẵn sàng.") }
                return await self.suggestChatReply(summary: summary, messages: messages)
            },
            onMarkRead: { [weak self] summary in
                guard let self else { return }
                // Đọc bản mới nhất trong kho, không ghi đè bằng tóm tắt
                // cũ của màn hình; chỉ xoá chưa đọc, "cần trả lời" chỉ
                // tắt khi thật sự đã trả lời.
                var updated = self.coordinator.store.conversations(platform: nil)
                    .first(where: { $0.key == summary.key }) ?? summary
                guard updated.unreadCount != 0 else { return }
                updated.unreadCount = 0
                self.coordinator.store.upsertConversation(updated)
                self.applyInboxUpsert(updated)
            })
    }

    /// Lý do khoá nút gửi hiện rõ trên ô nhập; nil là gửi được.
    func chatSendBlockedReason(summary: SGConversationSummary) -> String? {
        let account = coordinator.store.account(for: summary.key.account)
        switch summary.key.account.platform {
        case .telegram:
            return "Hội thoại Telegram mở trong màn chat gốc."
        case .zalo:
            guard let account else { return "Không tìm thấy nick Zalo của hội thoại này." }
            if account.state == .needsLogin || account.state == .loggedOut {
                return "Nick Zalo cần đăng nhập lại trước khi gửi."
            }
            if account.state == .paused { return "Nick Zalo đang tạm dừng." }
            if account.state == .proxyFailed {
                return "Proxy của nick đang lỗi, nick tự dừng để không lộ IP thật."
            }
            if account.state == .restricted { return "Nick Zalo đang bị hạn chế." }
            return nil
        case .facebookPersonal:
            // Không dựng SGFacebookPage bằng khoá cá nhân (precondition
            // của model Page) và không giả vờ gửi được.
            return "Facebook cá nhân chưa hỗ trợ gửi tin trong app. Hiện chỉ gửi được qua Fanpage và Zalo đã kết nối."
        case .facebookPage:
            let pageID = summary.key.account.localAccountID
            let page = SGFacebookPage(
                id: pageID, name: account?.displayName ?? pageID,
                accountKey: summary.key.account,
                tokenRef: SGFBOAuth.tokenRef(pageID: pageID))
            let client = makeFacebookPageClient(page: page)
            if client.needsLogin {
                return "Fanpage cần đăng nhập lại trước khi gửi."
            }
            if !client.window(forPSID: summary.key.remoteConversationID).canReply(now: Date()) {
                return "Đã quá 24 giờ kể từ tin cuối của khách, Meta không cho nhắn tiếp."
            }
            return nil
        }
    }

    private func sendManualChatText(
        summary: SGConversationSummary, text: String
    ) async -> (SGChatMessage?, String?) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return (nil, "Nội dung tin đang trống.") }
        if let blocked = chatSendBlockedReason(summary: summary) {
            return (nil, blocked)
        }
        let now = Date()
        let idempotencyKey = "manual-\(UUID().uuidString)"
        let job: SGJob?
        switch summary.key.account.platform {
        case .zalo:
            guard let client = zaloClient(for: summary.key.account) else {
                return (nil, "Nick Zalo chưa sẵn sàng. Mở lại Business Suite hoặc đăng nhập lại nick.")
            }
            job = client.enqueueSend(
                conversationID: summary.key.remoteConversationID,
                isGroup: summary.kind == .group,
                text: clean,
                priority: .customerWaiting,
                idempotencyKey: idempotencyKey,
                metadata: ["source": "manual-chat"],
                now: now)
            if job != nil { drainZaloJobs(key: summary.key.account) }
        case .facebookPersonal:
            return (nil, "Facebook cá nhân chưa hỗ trợ gửi tin trong app.")
        case .facebookPage:
            let pageID = summary.key.account.localAccountID
            let page = SGFacebookPage(
                id: pageID,
                name: coordinator.store.account(for: summary.key.account)?.displayName ?? pageID,
                accountKey: summary.key.account,
                tokenRef: SGFBOAuth.tokenRef(pageID: pageID))
            let client = makeFacebookPageClient(page: page)
            job = client.enqueueSend(
                toPSID: summary.key.remoteConversationID,
                text: clean,
                idempotencyKey: idempotencyKey,
                priority: .customerWaiting,
                metadata: ["source": "manual-chat"],
                now: now)
            if job != nil { drainFacebookJobs(page: page) }
        case .telegram:
            return (nil, "Hội thoại Telegram gửi trong màn chat gốc.")
        }
        guard let job else {
            return (nil, "Chưa xếp được tin vào hàng đợi gửi. Kiểm tra trạng thái nick/Page rồi thử lại.")
        }
        // Nhân viên đã trả lời tay: automation không chen vào hội thoại này nữa.
        coordinator.recordManualReply(conversation: summary.key, at: now)
        recordChatMessage(
            conversation: summary.key, messageID: job.id.uuidString,
            text: clean, isOutgoing: true, sentAt: now, state: .queued)
        // Tóm tắt hộp thư phản ánh tin vừa trả lời tay ngay, không chờ
        // listener/echo quay lại.
        var updatedSummary = coordinator.store.conversations(platform: nil)
            .first(where: { $0.key == summary.key }) ?? summary
        updatedSummary.lastMessagePreview = String(clean.prefix(120))
        updatedSummary.lastMessageAt = now
        updatedSummary.unreadCount = 0
        updatedSummary.needsReply = false
        coordinator.store.upsertConversation(updatedSummary)
        applyInboxUpsert(updatedSummary)
        return (SGChatMessage(
            id: job.id.uuidString, text: clean, isOutgoing: true,
            sentAt: now, state: .queued), nil)
    }

    /// Gửi media/file tay qua hàng đợi job của nick Zalo hoặc
    /// Fanpage: file staged trên máy, job claim nguyên tử dùng
    /// chung cổng gửi với tin chữ/automation (spacing/circuit
    /// Zalo, cửa sổ 24h Fanpage). Trả lỗi ở đây nghĩa là chắc
    /// chắn chưa xếp được job; lỗi lúc gửi thật hiện qua trạng
    /// thái bong bóng đồng bộ từ job (failed kèm lý do, unknown
    /// không gửi lại). Telegram dùng composer gốc, không qua đây.
    private func sendManualChatMedia(
        summary: SGConversationSummary, caption: String,
        attachments: [SGMediaAttachmentDraft]
    ) -> (SGChatMessage?, String?) {
        let platform = summary.key.account.platform
        guard platform == .zalo || platform == .facebookPage else {
            return (nil, platform == .telegram
                ? "Hội thoại Telegram mở trong màn chat gốc, gửi ảnh/file bằng nút đính kèm của Telegram tại đó."
                : "Gửi ảnh/file hiện chỉ hỗ trợ qua Zalo và Fanpage đã kết nối trong app. Mở app gốc để gửi qua nền tảng này.")
        }
        if let blocked = chatSendBlockedReason(summary: summary) {
            return (nil, blocked)
        }
        let batchError = platform == .facebookPage
            ? SGMediaAttachmentDraft.facebookBatchValidationError(attachments)
            : SGMediaAttachmentDraft.batchValidationError(attachments)
        if let batchError {
            return (nil, batchError)
        }
        let cleanCaption = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date()
        let job: SGJob?
        switch platform {
        case .zalo:
            guard let client = zaloClient(for: summary.key.account) else {
                return (nil, "Nick Zalo chưa sẵn sàng. Mở lại Business Suite hoặc đăng nhập lại nick.")
            }
            job = client.enqueueMediaSend(
                conversationID: summary.key.remoteConversationID,
                isGroup: summary.kind == .group,
                caption: cleanCaption,
                attachments: attachments.map {
                    SGZaloMediaAttachment(
                        fileName: $0.fileName, data: $0.data,
                        imageWidth: $0.imageWidth, imageHeight: $0.imageHeight)
                },
                priority: .customerWaiting,
                idempotencyKey: "manual-media-\(UUID().uuidString)",
                metadata: ["source": "manual-chat"],
                now: now)
        case .facebookPage:
            let pageID = summary.key.account.localAccountID
            let page = SGFacebookPage(
                id: pageID,
                name: coordinator.store.account(for: summary.key.account)?.displayName ?? pageID,
                accountKey: summary.key.account,
                tokenRef: SGFBOAuth.tokenRef(pageID: pageID))
            job = makeFacebookPageClient(page: page).enqueueMediaSend(
                toPSID: summary.key.remoteConversationID,
                caption: cleanCaption,
                attachments: attachments,
                idempotencyKey: "manual-media-\(UUID().uuidString)",
                priority: .customerWaiting,
                metadata: ["source": "manual-chat"],
                now: now)
            if job != nil { drainFacebookJobs(page: page) }
        case .telegram, .facebookPersonal:
            job = nil
        }
        guard let job else {
            return (nil, "Chưa xếp được ảnh/file vào hàng đợi gửi. Kiểm tra trạng thái nick/Page và dung lượng trống trên máy rồi thử lại.")
        }
        if platform == .zalo { drainZaloJobs(key: summary.key.account) }
        // Nhân viên đã trả lời tay: automation không chen vào hội thoại này nữa.
        coordinator.recordManualReply(conversation: summary.key, at: now)
        let fileNames = attachments.map(\.fileName)
        let label = Self.chatMediaLabel(fileNames: fileNames)
        recordChatMessage(
            conversation: summary.key, messageID: job.id.uuidString,
            text: cleanCaption, isOutgoing: true, sentAt: now,
            state: .queued,
            kind: .media(label: label, fileNames: fileNames))
        var updatedSummary = coordinator.store.conversations(platform: nil)
            .first(where: { $0.key == summary.key }) ?? summary
        updatedSummary.lastMessagePreview = String(
            (cleanCaption.isEmpty
                ? "[\(label)] \(fileNames.joined(separator: ", "))"
                : "[\(label)] \(cleanCaption)").prefix(120))
        updatedSummary.lastMessageAt = now
        updatedSummary.unreadCount = 0
        updatedSummary.needsReply = false
        coordinator.store.upsertConversation(updatedSummary)
        applyInboxUpsert(updatedSummary)
        return (SGChatMessage(
            id: job.id.uuidString, text: cleanCaption, isOutgoing: true,
            sentAt: now, state: .queued,
            kind: .media(label: label, fileNames: fileNames)), nil)
    }

    /// Gửi lại tay bong bóng media failed sau khi mở lại app: lấy
    /// file staged của job cũ xếp job mới. Chỉ job failed/dead-letter
    /// (chắc chắn chưa gửi) mới đi đường này; job unknown bị chặn
    /// tuyệt đối để không gửi trùng cho khách.
    private func retryManualChatMedia(
        summary: SGConversationSummary, message: SGChatMessage
    ) -> (SGChatMessage?, String?) {
        let platform = summary.key.account.platform
        guard platform == .zalo || platform == .facebookPage else {
            return (nil, "Gửi ảnh/file hiện chỉ hỗ trợ qua Zalo và Fanpage đã kết nối trong app.")
        }
        let expectedChannel: SGJobChannel = platform == .zalo
            ? .zaloMedia : .facebookMedia
        guard message.state == .failed,
              let jobID = UUID(uuidString: message.id),
              let oldJob = sqliteStore.job(id: jobID),
              oldJob.account == summary.key.account,
              oldJob.payload?.channel == expectedChannel else {
            return (nil, "Không tìm thấy tác vụ gửi file cũ của tin này. Chọn lại ảnh/file rồi gửi.")
        }
        guard oldJob.state == .failed || oldJob.state == .deadLetter else {
            return (nil, "Tin này chưa rõ đã gửi hay chưa nên không gửi lại được. Kiểm tra trên \(platform == .zalo ? "Zalo" : "Fanpage") trước để tránh trùng tin cho khách.")
        }
        guard let ref = oldJob.payload?.attachmentRef else {
            return (nil, "File đã chọn không còn trên máy. Chọn lại ảnh/file rồi gửi.")
        }
        let drafts: [SGMediaAttachmentDraft]
        let removeStaged: () -> Void
        switch platform {
        case .zalo:
            guard let client = zaloClient(for: summary.key.account) else {
                return (nil, "Nick Zalo chưa sẵn sàng. Mở lại Business Suite hoặc đăng nhập lại nick.")
            }
            do {
                drafts = try client.mediaOutbox.load(ref: ref).map {
                    SGMediaAttachmentDraft(
                        fileName: $0.fileName, data: $0.data,
                        imageWidth: $0.imageWidth, imageHeight: $0.imageHeight)
                }
            } catch {
                return (nil, "File đã chọn không còn trên máy. Chọn lại ảnh/file rồi gửi.")
            }
            removeStaged = { client.mediaOutbox.remove(ref: ref) }
        case .facebookPage:
            let pageID = summary.key.account.localAccountID
            let page = SGFacebookPage(
                id: pageID,
                name: coordinator.store.account(for: summary.key.account)?.displayName ?? pageID,
                accountKey: summary.key.account,
                tokenRef: SGFBOAuth.tokenRef(pageID: pageID))
            let client = makeFacebookPageClient(page: page)
            do {
                drafts = try client.mediaStore.load(ref: ref)
            } catch {
                return (nil, "File đã chọn không còn trên máy. Chọn lại ảnh/file rồi gửi.")
            }
            removeStaged = { client.mediaStore.remove(ref: ref) }
        case .telegram, .facebookPersonal:
            return (nil, "Gửi ảnh/file hiện chỉ hỗ trợ qua Zalo và Fanpage đã kết nối trong app.")
        }
        let result = sendManualChatMedia(
            summary: summary,
            caption: oldJob.payload?.text ?? message.text,
            attachments: drafts)
        if result.0 != nil {
            // Job mới đã có bản staged riêng: bản của job cũ hết vai
            // trò, xoá để không giữ hai bản file của khách trên máy.
            removeStaged()
        }
        return result
    }

    private func suggestChatReply(
        summary: SGConversationSummary, messages: [SGChatMessage]
    ) async -> (SGChatSuggestion?, String?) {
        guard let lastInbound = messages.last(where: { !$0.isOutgoing }) else {
            return (nil, "Chưa có tin của khách để AI gợi ý trả lời.")
        }
        guard case .text = lastInbound.kind,
              !lastInbound.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (nil, "Tin mới nhất của khách là ảnh/file, AI không gợi ý dựa trên nội dung media chưa phân tích được. Xem đính kèm trong hội thoại rồi trả lời tay.")
        }
        let customer = summary.customerID.flatMap { id in
            coordinator.store.allCustomers().first(where: { $0.id == id })
        }
        let event = SGInboundEvent(
            message: SGMessageKey(conversation: summary.key, remoteMessageID: lastInbound.id),
            senderID: summary.key.remoteConversationID,
            text: lastInbound.text,
            receivedAt: lastInbound.sentAt)
        switch await automationAIReply(event: event, customer: customer) {
        case .ok(let text):
            return (SGChatSuggestion(text: text), nil)
        case .needsHuman(let reason, let draft):
            if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return (nil, "AI chưa gợi ý được (\(reason)). Kiểm tra cấu hình AI/catalog rồi thử lại.")
            }
            return (SGChatSuggestion(
                text: draft, needsHumanReview: true,
                note: "AI chưa chắc chắn (\(reason)), sửa lại trước khi gửi."), nil)
        }
    }

    // MARK: - Provider Nhóm

    /// Transport nhóm đúng nick: Zalo đã đăng nhập qua transport Zalo
    /// Web (chung phiên/cổng proxy của nick), Telegram đang active qua
    /// engine gốc TelegramUI đã đăng ký; Fanpage trả nil để UI báo rõ
    /// chưa nối. Consent `.groupInvite`/trần ngày/báo cáo dùng chung
    /// các provider dưới đây cho cả hai nền tảng.
    func groupTransport(for account: SGBusinessAccount) -> (any SGGroupTransport)? {
        switch account.key.platform {
        case .zalo:
            guard account.state == .active,
                  let transport = zaloTransport(for: account.key) else { return nil }
            return transport.groupTransport()
        case .telegram:
            return telegramGroupTransport(for: account)
        case .facebookPage, .facebookPersonal:
            return nil
        }
    }

    func groupConsentCustomerIDs(account: SGBusinessAccount) -> Set<UUID> {
        SGGroupInvitePlanner.consentGrantedCustomerIDs(
            customers: coordinator.store.allCustomers(),
            records: loadConsentRecords(),
            account: account.key)
    }

    func groupCustomerID(account: SGBusinessAccount, remoteUserID: String) -> UUID? {
        let identity = SGCustomerIdentity(
            platform: account.key.platform, remoteUserID: remoteUserID, account: account.key)
        return coordinator.store.allCustomers()
            .first(where: { $0.identities.contains(identity) })?.id
    }

    private static func groupInvitedTodayKey(_ account: SGAccountKey, now: Date = Date()) -> String {
        let day = Calendar.current.dateComponents([.year, .month, .day], from: now)
        return "group-invited.\(account.platform.rawValue).\(account.localAccountID).\(day.year ?? 0)-\(day.month ?? 0)-\(day.day ?? 0)"
    }

    func groupInvitedToday(account: SGBusinessAccount) -> Int {
        sqliteStore.safetyValue(Int.self, forKey: Self.groupInvitedTodayKey(account.key)) ?? 0
    }

    /// Ghi báo cáo mời: cộng trần ngày bền vững (kể cả unknown để không
    /// mời trùng khi restart) và lưu nhật ký lượt mời gần nhất.
    func recordGroupInviteReport(account: SGBusinessAccount, report: SGGroupInviteRunReport) {
        providerLock.lock()
        defer { providerLock.unlock() }
        let counted = report.invitedMemberIDs.count + report.unknownMemberIDs.count
        if counted > 0 {
            let key = Self.groupInvitedTodayKey(account.key)
            let current = sqliteStore.safetyValue(Int.self, forKey: key) ?? 0
            // Khoá theo ngày tự hết hạn sau 2 ngày, DB không phình.
            if let data = try? JSONEncoder().encode(current + counted) {
                sqliteStore.setSafetyData(
                    data, forKey: key,
                    expiresAt: Date().addingTimeInterval(2 * 24 * 60 * 60))
            }
        }
        let logKey = "group-invite-log.v1.\(account.key.platform.rawValue).\(account.key.localAccountID)"
        var log = sqliteStore.safetyValue([String].self, forKey: logKey) ?? []
        log.append(
            "\(ISO8601DateFormatter().string(from: Date())) "
                + "target=\(report.targetGroupID) "
                + "invited=\(report.invitedMemberIDs.joined(separator: ",")) "
                + "failed=\(report.failedMemberIDs.joined(separator: ",")) "
                + "unknown=\(report.unknownMemberIDs.joined(separator: ",")) "
                + "stopped=\(report.stoppedReason ?? "-")")
        if log.count > 100 { log.removeFirst(log.count - 100) }
        sqliteStore.setSafetyValue(log, forKey: logKey)
    }
}
