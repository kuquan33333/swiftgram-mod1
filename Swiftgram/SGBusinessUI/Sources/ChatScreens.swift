import SwiftUI
import UIKit
import SGBusinessCore

// MARK: - Mô hình tin nhắn cho màn chat Zalo/Facebook
//
// Audit trước khi viết (2026-12-16): hộp thư chung mới có danh sách +
// `SGUnifiedInboxRoute`, chưa có màn chat; `SGBusinessUIActions` chưa có
// action nạp lịch sử/gửi tin/AI gợi ý; kho dữ liệu chỉ giữ tóm tắt hội thoại,
// chưa giữ lịch sử tin; transport Zalo (`SGZaloTransport.sendText`) và
// Fanpage (`SGFacebookPageTransport.sendMessage`) chỉ gửi được tin chữ.
// Vì vậy màn hình này nhận dữ liệu qua `SGChatActions` do tầng app cấp,
// thiếu action nào thì hiện rõ "chưa nối/chưa hỗ trợ", không giả vờ đã gửi.

public enum SGChatMessageState: String, Equatable, Sendable {
    /// Đang gọi action gửi, chưa có kết quả.
    case sending
    /// Đã xếp vào hàng đợi gửi của nick/Page, chưa chắc đã tới khách.
    case queued
    case sent
    /// Chắc chắn chưa gửi được, người dùng có thể gửi lại.
    case failed
    /// Không rõ đã gửi hay chưa. Không tự gửi lại để tránh trùng tin.
    case unknown
}

public enum SGChatMessageKind: Equatable, Sendable {
    case text
    /// Tin đính kèm (ảnh/file/ghi âm/sticker...) mà bản này chưa hiển thị
    /// được. Nhãn kèm theo để hiện rõ, không vẽ khung giả.
    case unsupported(label: String)
}

public struct SGChatMessage: Identifiable, Equatable, Sendable {
    public let id: String
    public var text: String
    public var isOutgoing: Bool
    /// Tên người gửi, hiện trong nhóm khi tin đến không phải của mình.
    public var senderName: String?
    public var sentAt: Date
    public var state: SGChatMessageState
    public var kind: SGChatMessageKind

    public init(
        id: String,
        text: String,
        isOutgoing: Bool,
        senderName: String? = nil,
        sentAt: Date,
        state: SGChatMessageState = .sent,
        kind: SGChatMessageKind = .text
    ) {
        self.id = id
        self.text = text
        self.isOutgoing = isOutgoing
        self.senderName = senderName
        self.sentAt = sentAt
        self.state = state
        self.kind = kind
    }

    /// Bong bóng lạc quan do màn hình tự tạo trước khi có kết quả gửi.
    var isLocalDraftBubble: Bool { id.hasPrefix("local-") }
}

/// Câu trả lời AI gợi ý cho nhân viên xem trước, không tự gửi.
public struct SGChatSuggestion: Equatable, Sendable {
    public var text: String
    /// AI chưa chắc chắn (thiếu dữ kiện, giá ngoài catalog...): chỉ cho
    /// sửa rồi gửi tay, không cho "Gửi luôn".
    public var needsHumanReview: Bool
    public var note: String?

    public init(text: String, needsHumanReview: Bool = false, note: String? = nil) {
        self.text = text
        self.needsHumanReview = needsHumanReview
        self.note = note
    }
}

/// Mẫu trả lời nhanh. Nguồn khả thi hiện có là luật từ khoá
/// (`SGKeywordRule.replyTemplate`) trong Tự động hoá & AI.
public struct SGChatQuickReply: Identifiable, Equatable, Sendable {
    public let id: String
    public var title: String
    public var text: String

    public init(id: String, title: String, text: String) {
        self.id = id
        self.title = title
        self.text = text
    }

    public static func from(rules: [SGKeywordRule]) -> [SGChatQuickReply] {
        rules.compactMap { rule in
            let template = rule.replyTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard rule.enabled, !template.isEmpty else { return nil }
            let title = rule.keywords.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                ?? "Mẫu trả lời"
            return SGChatQuickReply(id: rule.id, title: title, text: template)
        }
    }

    /// Điền tên khách vào mẫu giống automation (`{ten}`/`{tên}`/`{name}`).
    /// Chỗ trống khác (ví dụ `{price}`) giữ nguyên trong ô nhập để nhân
    /// viên tự điền trước khi gửi, vì mẫu nhanh chỉ điền vào ô nhập,
    /// không tự gửi.
    public func rendered(customerName: String) -> String {
        let name = customerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = name.isEmpty ? "bạn" : name
        return text
            .replacingOccurrences(of: "{ten}", with: displayName)
            .replacingOccurrences(of: "{tên}", with: displayName)
            .replacingOccurrences(of: "{name}", with: displayName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Action thật do tầng app cấp cho màn chat. Thiếu action nào, màn hình
/// hiện rõ chưa nối ở chỗ đó thay vì giả vờ hoạt động.
///
/// Hợp đồng kết quả gửi (bám hàng đợi job hiện có):
/// - Trả tin nhắn: đã xếp hàng/đã gửi, trạng thái nằm trong tin trả về.
/// - Trả lỗi: chắc chắn CHƯA gửi, màn hình cho gửi lại.
/// - Trả (nil, nil) hoặc tin trạng thái `.unknown`: không rõ đã gửi hay
///   chưa, màn hình không cho gửi lại vội để tránh trùng tin cho khách.
public struct SGChatActions {
    /// Nạp lịch sử tin của hội thoại. Trả (nil, lỗi) khi nạp thất bại;
    /// trả ([], nil) khi hội thoại thật sự chưa có tin hiển thị được.
    public var onLoadMessages: ((SGConversationSummary) async -> ([SGChatMessage]?, String?))?
    /// Gửi tin chữ qua đúng nick/Page của hội thoại (xếp job + drain ở
    /// tầng app). Chỉ tin chữ: transport hiện tại chưa gửi được media.
    public var onSendText: ((SGConversationSummary, String) async -> (SGChatMessage?, String?))?
    /// AI gợi ý câu trả lời dựa trên các tin đang hiển thị.
    public var onSuggestReply: ((SGConversationSummary, [SGChatMessage]) async -> (SGChatSuggestion?, String?))?
    /// Đánh dấu đã đọc khi mở hội thoại.
    public var onMarkRead: ((SGConversationSummary) -> Void)?

    public init(
        onLoadMessages: ((SGConversationSummary) async -> ([SGChatMessage]?, String?))? = nil,
        onSendText: ((SGConversationSummary, String) async -> (SGChatMessage?, String?))? = nil,
        onSuggestReply: ((SGConversationSummary, [SGChatMessage]) async -> (SGChatSuggestion?, String?))? = nil,
        onMarkRead: ((SGConversationSummary) -> Void)? = nil
    ) {
        self.onLoadMessages = onLoadMessages
        self.onSendText = onSendText
        self.onSuggestReply = onSuggestReply
        self.onMarkRead = onMarkRead
    }

    public var canSendText: Bool { onSendText != nil }
    public var canSuggestReply: Bool { onSuggestReply != nil }
}

// MARK: - Màn chat hội thoại ngoài Telegram

/// Màn chat Zalo/Facebook đồng điệu Telegram: header avatar + tên + nền
/// tảng/nick, bong bóng tin, thẻ AI gợi ý trên ô nhập, mẫu nhanh, ô nhập
/// nhiều dòng và nút gửi.
///
/// Điều hướng: màn hình KHÔNG tự bọc `NavigationView`. Đẩy (push) trong
/// ngăn xếp của màn hình cha thì nút quay lại hệ thống lùi đúng một cấp và
/// giữ vuốt quay lại. Trình bày dạng sheet ở gốc thì tầng gọi truyền
/// `onCancel` để hiện nút Đóng; đóng khi còn nội dung đang soạn sẽ hỏi
/// xác nhận, Huỷ trong hộp xác nhận chỉ ở lại màn chat.
public struct SGExternalChatView: View {
    public let summary: SGConversationSummary
    /// Tên nick/Page gửi, để phân biệt khi có nhiều nick cùng nền tảng.
    public var accountName: String?
    public let actions: SGChatActions
    public var quickReplies: [SGChatQuickReply]
    /// Lý do chưa gửi được lúc này (nick tạm dừng, proxy lỗi, cần đăng
    /// nhập lại, ngoài cửa sổ 24 giờ của Fanpage...). Khác nil thì nút
    /// gửi bị khoá và lý do hiện rõ trên ô nhập.
    public var sendBlockedReason: String?
    public var avatarImageProvider: ((String) -> UIImage?)?
    /// Chỉ truyền khi màn hình là gốc của sheet. Đẩy trong ngăn xếp thì
    /// để nil để dùng nút quay lại hệ thống (lùi một cấp).
    public var onCancel: (() -> Void)?

    @State private var messages: [SGChatMessage]
    @State private var loadState: LoadState
    @State private var draft = ""
    @State private var bannerError: String?
    @State private var suggestion: SGChatSuggestion?
    @State private var isSuggesting = false
    @State private var suggestTask: Task<Void, Never>?
    @State private var showingQuickReplies = false
    @State private var unsupportedNotice: String?
    @State private var confirmingClose = false
    @State private var needsReply: Bool
    @State private var didReplySuccessfully = false
    @State private var didMarkRead = false
    @State private var focusToken = 0

    private enum LoadState: Equatable {
        case loading
        case loaded
        case failed(String)
        /// Tầng app chưa cấp action nạp lịch sử.
        case notConnected
    }

    public init(
        summary: SGConversationSummary,
        accountName: String? = nil,
        actions: SGChatActions = SGChatActions(),
        quickReplies: [SGChatQuickReply] = [],
        sendBlockedReason: String? = nil,
        avatarImageProvider: ((String) -> UIImage?)? = nil,
        initialMessages: [SGChatMessage] = [],
        onCancel: (() -> Void)? = nil
    ) {
        self.summary = summary
        self.accountName = accountName
        self.actions = actions
        self.quickReplies = quickReplies
        self.sendBlockedReason = sendBlockedReason
        self.avatarImageProvider = avatarImageProvider
        self.onCancel = onCancel
        _messages = State(initialValue: initialMessages)
        _loadState = State(initialValue: actions.onLoadMessages == nil ? .notConnected : .loading)
        _needsReply = State(initialValue: summary.needsReply)
    }

    private var platform: SGPlatform { summary.key.account.platform }
    private var title: String {
        summary.title.isEmpty ? summary.key.remoteConversationID : summary.title
    }
    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var sendNotice: String? {
        if let sendBlockedReason, !sendBlockedReason.isEmpty { return sendBlockedReason }
        if !actions.canSendText {
            if platform == .facebookPersonal {
                return "Facebook cá nhân chưa hỗ trợ gửi tin trong app. Hiện chỉ gửi được qua Fanpage và Zalo đã kết nối."
            }
            return "Chưa nối gửi tin cho hội thoại này ở bản hiện tại, nội dung soạn vẫn giữ trong ô nhập."
        }
        return nil
    }
    private var canSendNow: Bool { sendNotice == nil }

    public var body: some View {
        VStack(spacing: 0) {
            tagRow
            messageList
            if let bannerError {
                SGErrorBanner(message: bannerError)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color(UIColor.secondarySystemBackground))
            }
            if isSuggesting || suggestion != nil {
                suggestionCard
            }
            composerBar
        }
        .background(Color(UIColor.systemGroupedBackground))
        // Đang soạn dở thì không cho vuốt đóng sheet làm mất nội dung;
        // nút Đóng sẽ hỏi xác nhận, Huỷ ở lại màn chat.
        .interactiveDismissDisabled(!trimmedDraft.isEmpty)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let onCancel {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Đóng") {
                        if trimmedDraft.isEmpty {
                            onCancel()
                        } else {
                            confirmingClose = true
                        }
                    }
                }
            }
            ToolbarItem(placement: .principal) { headerTitle }
            ToolbarItem(placement: .navigationBarTrailing) { trailingMenu }
        }
        .confirmationDialog(
            "Bỏ nội dung đang soạn?",
            isPresented: $confirmingClose,
            titleVisibility: .visible
        ) {
            Button("Bỏ và đóng", role: .destructive) { onCancel?() }
            Button("Huỷ", role: .cancel) {}
        } message: {
            Text("Nội dung trong ô nhập chưa được gửi và sẽ mất khi đóng hội thoại.")
        }
        .alert(
            "Chưa hỗ trợ",
            isPresented: Binding(
                get: { unsupportedNotice != nil },
                set: { if !$0 { unsupportedNotice = nil } }
            )
        ) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(unsupportedNotice ?? "")
        }
        .sheet(isPresented: $showingQuickReplies) {
            NavigationView {
                SGChatQuickReplyPickerView(
                    quickReplies: quickReplies,
                    customerName: title,
                    onCancel: { showingQuickReplies = false },
                    onSelect: { reply in
                        showingQuickReplies = false
                        insertIntoDraft(reply.rendered(customerName: title))
                    }
                )
            }
            .navigationViewStyle(.stack)
        }
        .task {
            await loadMessages()
            // Tin mới (listener Zalo ghi kho, poll Fanpage ở tầng app,
            // trạng thái job gửi) cập nhật khi đang mở chat: nạp lại
            // lặng mỗi 3 giây, huỷ khi rời màn hình.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if Task.isCancelled { break }
                await loadMessages(quiet: true)
            }
        }
        .onAppear {
            guard !didMarkRead else { return }
            didMarkRead = true
            actions.onMarkRead?(summary)
        }
        .onDisappear { suggestTask?.cancel() }
    }

    // MARK: Header

    private var headerTitle: some View {
        HStack(spacing: 8) {
            SGConversationAvatar(
                title: title,
                platform: platform,
                size: 36,
                avatarCacheKey: summary.avatarCacheKey,
                imageProvider: avatarImageProvider
            )
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(subtitle)")
    }

    private var subtitle: String {
        var parts = [SGPlatformBadge.name(platform)]
        if let accountName, !accountName.isEmpty { parts.append(accountName) }
        switch summary.kind {
        case .group: parts.append("Nhóm")
        case .channel: parts.append("Kênh")
        case .direct, .pageInbox: break
        }
        if summary.isMuted { parts.append("Đã tắt thông báo") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var trailingMenu: some View {
        Menu {
            if actions.canSuggestReply {
                Button {
                    requestSuggestion()
                } label: {
                    Label("AI gợi ý trả lời", systemImage: "sparkles")
                }
                .disabled(isSuggesting)
            }
            Button {
                showingQuickReplies = true
            } label: {
                Label("Mẫu trả lời nhanh", systemImage: "text.bubble")
            }
            if actions.onLoadMessages != nil {
                Button {
                    Task { await loadMessages() }
                } label: {
                    Label("Tải lại lịch sử", systemImage: "arrow.clockwise")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("Thêm lựa chọn hội thoại")
    }

    @ViewBuilder
    private var tagRow: some View {
        if needsReply || !summary.tags.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if needsReply {
                        chip(text: "Cần trả lời", color: .orange)
                    }
                    ForEach(summary.tags, id: \.self) { tag in
                        chip(text: tag, color: .secondary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }
            .background(Color(UIColor.systemBackground))
        }
    }

    private func chip(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundColor(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.12))
            .clipShape(Capsule())
    }

    // MARK: Danh sách tin

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 6) {
                    listStateHeader
                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                        if index == 0 || !Calendar.current.isDate(
                            message.sentAt, inSameDayAs: messages[index - 1].sentAt) {
                            Text(Self.dayLabel(message.sentAt))
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3)
                                .background(Color.secondary.opacity(0.15))
                                .clipShape(Capsule())
                                .padding(.top, index == 0 ? 4 : 10)
                        }
                        SGChatBubbleView(
                            message: message,
                            platformName: SGPlatformBadge.name(platform),
                            showSenderName: summary.kind == .group && !message.isOutgoing,
                            onRetry: { retry(message) }
                        )
                        .id(message.id)
                    }
                    Color.clear.frame(height: 1).id("sg-chat-bottom")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .refreshable { await loadMessages() }
            .onTapGesture { Self.dismissKeyboard() }
            .onChange(of: messages.count) { _ in
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo("sg-chat-bottom", anchor: .bottom)
                }
            }
            .onAppear {
                DispatchQueue.main.async {
                    proxy.scrollTo("sg-chat-bottom", anchor: .bottom)
                }
            }
        }
    }

    @ViewBuilder
    private var listStateHeader: some View {
        switch loadState {
        case .loading where messages.isEmpty:
            VStack(spacing: 8) {
                ProgressView()
                Text("Đang tải hội thoại…")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
        case .failed(let reason):
            VStack(spacing: 8) {
                SGErrorBanner(message: reason)
                Button("Thử tải lại") { Task { await loadMessages() } }
                    .frame(minHeight: 44)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        case .notConnected where messages.isEmpty:
            SGEmptyState(
                systemImage: "bubble.left.and.bubble.right",
                title: "Chưa hiển thị được lịch sử",
                message: "Lịch sử chat chưa được nối ở bản này. Tin bạn gửi từ đây vẫn hiện trong màn hình này; mở \(SGPlatformBadge.name(platform)) để xem tin cũ."
            )
        case .loaded where messages.isEmpty:
            SGEmptyState(
                systemImage: "bubble.left.and.bubble.right",
                title: "Chưa có tin nhắn",
                message: "Hội thoại này chưa có tin nào hiển thị được. Soạn tin đầu tiên ở ô nhập bên dưới."
            )
        case .loading, .loaded, .notConnected:
            EmptyView()
        }
    }

    // MARK: Thẻ AI gợi ý

    @ViewBuilder
    private var suggestionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .foregroundColor(.purple)
                    .accessibilityHidden(true)
                Text("AI gợi ý")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                // Huỷ chỉ bỏ gợi ý, không đụng nội dung đang soạn và
                // không rời màn chat.
                Button("Huỷ") { cancelSuggestion() }
                    .frame(minHeight: 44)
            }
            if isSuggesting {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Đang soạn gợi ý…")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            } else if let suggestion {
                Text(suggestion.text)
                    .font(.subheadline)
                    .textSelection(.enabled)
                if suggestion.needsHumanReview {
                    Label(
                        suggestion.note ?? "AI chưa chắc chắn, kiểm tra kỹ trước khi gửi.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption)
                    .foregroundColor(.orange)
                } else if let note = suggestion.note, !note.isEmpty {
                    Text(note)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                HStack(spacing: 12) {
                    Button {
                        sendSuggestion(suggestion)
                    } label: {
                        Label("Gửi luôn", systemImage: "paperplane.fill")
                    }
                    .disabled(suggestion.needsHumanReview || !canSendNow)
                    .frame(minHeight: 44)
                    Button {
                        // Đưa vào ô nhập để sửa; đang soạn dở thì nối
                        // thêm, không xoá mất nội dung nhân viên đã gõ.
                        insertIntoDraft(suggestion.text)
                        self.suggestion = nil
                    } label: {
                        Label("Sửa", systemImage: "pencil")
                    }
                    .frame(minHeight: 44)
                    Button {
                        requestSuggestion()
                    } label: {
                        Label("Tạo lại", systemImage: "arrow.clockwise")
                    }
                    .frame(minHeight: 44)
                    Spacer()
                }
                if suggestion.needsHumanReview {
                    Text("Gợi ý này cần người kiểm tra nên không gửi luôn được. Bấm Sửa để đưa vào ô nhập.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.purple.opacity(0.08))
    }

    // MARK: Ô nhập tin

    private var composerBar: some View {
        VStack(spacing: 6) {
            if let sendNotice {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "pause.circle.fill")
                        .foregroundColor(.orange)
                        .accessibilityHidden(true)
                    Text(sendNotice)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer(minLength: 0)
                }
            }
            if !quickReplies.isEmpty || actions.canSuggestReply {
                HStack(spacing: 8) {
                    if !quickReplies.isEmpty {
                        composerChip(title: "Mẫu nhanh", systemImage: "text.bubble") {
                            showingQuickReplies = true
                        }
                    }
                    if actions.canSuggestReply {
                        composerChip(title: "AI gợi ý", systemImage: "sparkles") {
                            requestSuggestion()
                        }
                        .disabled(isSuggesting)
                    }
                    Spacer(minLength: 0)
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                attachmentMenu
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 18)
                        .fill(Color(UIColor.secondarySystemBackground))
                    if draft.isEmpty {
                        Text("Nhắn tin…")
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 10)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    SGChatComposerTextView(text: $draft, focusToken: focusToken)
                        .frame(height: composerHeight)
                        .padding(.horizontal, 4)
                }
                if trimmedDraft.isEmpty {
                    Button {
                        unsupportedNotice = "Ghi âm chưa hỗ trợ gửi qua \(SGPlatformBadge.name(platform)) trong app ở bản này. Hiện chỉ gửi được tin chữ."
                    } label: {
                        Image(systemName: "mic.fill")
                            .font(.title3)
                            .foregroundColor(.secondary)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Ghi âm, chưa hỗ trợ")
                } else {
                    Button {
                        sendDraft()
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 32))
                            .foregroundColor(canSendNow ? .accentColor : .secondary)
                            .frame(width: 44, height: 44)
                    }
                    .disabled(!canSendNow)
                    .accessibilityLabel("Gửi tin")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(Color(UIColor.systemBackground))
        .overlay(Divider(), alignment: .top)
    }

    private var composerHeight: CGFloat {
        let explicitLines = draft.components(separatedBy: "\n").count
        let wrappedLines = max(1, (draft.count + 37) / 38)
        let lines = max(explicitLines, wrappedLines)
        return min(112, max(38, 38 + CGFloat(lines - 1) * 20))
    }

    private func composerChip(title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .frame(minHeight: 36)
                .background(Color.secondary.opacity(0.12))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var attachmentMenu: some View {
        Menu {
            Button {
                showingQuickReplies = true
            } label: {
                Label("Mẫu trả lời nhanh", systemImage: "text.bubble")
            }
            if actions.canSuggestReply {
                Button {
                    requestSuggestion()
                } label: {
                    Label("AI gợi ý trả lời", systemImage: "sparkles")
                }
                .disabled(isSuggesting)
            }
            // Transport hiện tại chỉ gửi tin chữ: hiện rõ chưa hỗ trợ,
            // không mở trình chọn ảnh/file rồi bỏ đó.
            Button {
                unsupportedNotice = "Gửi ảnh chưa hỗ trợ qua \(SGPlatformBadge.name(platform)) trong app ở bản này. Hiện chỉ gửi được tin chữ; mở app gốc để gửi ảnh."
            } label: {
                Label("Ảnh (chưa hỗ trợ)", systemImage: "photo")
            }
            Button {
                unsupportedNotice = "Gửi file chưa hỗ trợ qua \(SGPlatformBadge.name(platform)) trong app ở bản này. Hiện chỉ gửi được tin chữ; mở app gốc để gửi file."
            } label: {
                Label("File (chưa hỗ trợ)", systemImage: "doc")
            }
            Button {
                unsupportedNotice = "Ghi âm chưa hỗ trợ qua \(SGPlatformBadge.name(platform)) trong app ở bản này. Hiện chỉ gửi được tin chữ."
            } label: {
                Label("Ghi âm (chưa hỗ trợ)", systemImage: "mic")
            }
        } label: {
            Image(systemName: "plus.circle.fill")
                .font(.system(size: 28))
                .foregroundColor(.secondary)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel("Thêm nội dung")
    }

    // MARK: Nạp lịch sử

    private func loadMessages(quiet: Bool = false) async {
        guard let onLoadMessages = actions.onLoadMessages else {
            loadState = .notConnected
            return
        }
        if messages.isEmpty && !quiet { loadState = .loading }
        let (loaded, error) = await onLoadMessages(summary)
        if Task.isCancelled { return }
        if let loaded {
            let merged = Self.merged(loaded: loaded, current: messages)
            if merged != messages { messages = merged }
            loadState = .loaded
            // Nạp lặng không xoá banner lỗi gửi đang hiện, cũng không
            // bật banner mới chỉ vì một vòng poll.
            if !quiet { bannerError = error }
        } else if !quiet || messages.isEmpty {
            loadState = .failed(error ?? "Chưa tải được lịch sử hội thoại. Kiểm tra kết nối rồi thử lại.")
        }
    }

    /// Lịch sử nạp về thay phần đã biết, nhưng giữ bong bóng lạc quan
    /// đang gửi/lỗi/chưa rõ để không mất tin nhân viên vừa soạn.
    static func merged(loaded: [SGChatMessage], current: [SGChatMessage]) -> [SGChatMessage] {
        let loadedIDs = Set(loaded.map(\.id))
        let localOnly = current.filter { $0.isLocalDraftBubble && !loadedIDs.contains($0.id) }
        return (loaded + localOnly).sorted { $0.sentAt < $1.sentAt }
    }

    // MARK: Gửi tin chữ

    private func sendDraft() {
        let text = trimmedDraft
        guard !text.isEmpty else { return }
        guard canSendNow else {
            bannerError = sendNotice
            return
        }
        draft = ""
        enqueueSend(text: text)
    }

    private func sendSuggestion(_ suggestion: SGChatSuggestion) {
        guard canSendNow else {
            bannerError = sendNotice
            return
        }
        self.suggestion = nil
        enqueueSend(text: suggestion.text)
    }

    private func enqueueSend(text: String) {
        let local = SGChatMessage(
            id: "local-\(UUID().uuidString)",
            text: text,
            isOutgoing: true,
            sentAt: Date(),
            state: .sending
        )
        messages.append(local)
        Task { await performSend(localID: local.id, text: text) }
    }

    private func retry(_ message: SGChatMessage) {
        guard message.state == .failed else { return }
        guard canSendNow else {
            bannerError = sendNotice
            return
        }
        updateMessage(id: message.id) { $0.state = .sending }
        Task { await performSend(localID: message.id, text: message.text) }
    }

    private func performSend(localID: String, text: String) async {
        guard let onSendText = actions.onSendText else {
            updateMessage(id: localID) { $0.state = .failed }
            if !didReplySuccessfully { needsReply = summary.needsReply }
            bannerError = sendNotice
            return
        }
        let (sent, error) = await onSendText(summary, text)
        if let sent {
            replaceLocalBubble(id: localID, with: sent)
            didReplySuccessfully = true
            needsReply = false
            bannerError = error
        } else if let error {
            // Lỗi rõ ràng, chắc chắn chưa gửi: giữ bong bóng để gửi lại.
            updateMessage(id: localID) { $0.state = .failed }
            if !didReplySuccessfully { needsReply = summary.needsReply }
            bannerError = error
        } else {
            // Không rõ kết quả: không cho gửi lại vội, tránh trùng tin.
            updateMessage(id: localID) { $0.state = .unknown }
            if !didReplySuccessfully { needsReply = summary.needsReply }
            bannerError = "Chưa rõ tin đã gửi hay chưa. Kiểm tra trên \(SGPlatformBadge.name(platform)) trước, đừng gửi lại vội để tránh trùng tin cho khách."
        }
    }

    private func replaceLocalBubble(id: String, with sent: SGChatMessage) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else {
            if !messages.contains(where: { $0.id == sent.id }) {
                messages.append(sent)
            }
            return
        }
        if messages.contains(where: { $0.id == sent.id && $0.id != id }) {
            messages.remove(at: index)
        } else {
            messages[index] = sent
        }
    }

    private func updateMessage(id: String, mutate: (inout SGChatMessage) -> Void) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        var updated = messages[index]
        mutate(&updated)
        messages[index] = updated
    }

    // MARK: AI gợi ý

    private func requestSuggestion() {
        guard !isSuggesting else { return }
        guard let onSuggestReply = actions.onSuggestReply else {
            bannerError = "Chưa nối AI gợi ý ở bản này. Kết nối AI trong Cài đặt → Business Suite → Tự động hoá & AI."
            return
        }
        let hasIncoming = messages.contains { !$0.isOutgoing }
        guard hasIncoming || !summary.lastMessagePreview.isEmpty else {
            bannerError = "Chưa có tin của khách trong hội thoại này để AI gợi ý trả lời."
            return
        }
        isSuggesting = true
        suggestion = nil
        bannerError = nil
        let currentMessages = messages
        suggestTask?.cancel()
        suggestTask = Task {
            let (result, error) = await onSuggestReply(summary, currentMessages)
            // Huỷ gợi ý chỉ bỏ kết quả này, không đụng ô nhập/màn chat.
            if Task.isCancelled { return }
            isSuggesting = false
            if let result, !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                suggestion = result
            } else {
                bannerError = error ?? "AI chưa soạn được gợi ý. Thử lại hoặc trả lời tay."
            }
        }
    }

    private func cancelSuggestion() {
        suggestTask?.cancel()
        suggestTask = nil
        isSuggesting = false
        suggestion = nil
    }

    // MARK: Soạn tin

    private func insertIntoDraft(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if trimmedDraft.isEmpty {
            draft = clean
        } else {
            draft = trimmedDraft + "\n" + clean
        }
        focusToken += 1
    }

    static func dismissKeyboard() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    static func dayLabel(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return "Hôm nay" }
        if calendar.isDateInYesterday(date) { return "Hôm qua" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "vi_VN")
        formatter.dateFormat = "d MMM yyyy"
        return formatter.string(from: date)
    }
}

// MARK: - Bong bóng tin

struct SGChatBubbleView: View {
    let message: SGChatMessage
    let platformName: String
    var showSenderName: Bool = false
    var onRetry: (() -> Void)?

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            if message.isOutgoing { Spacer(minLength: 48) }
            VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 3) {
                bubble
                stateLine
            }
            if !message.isOutgoing { Spacer(minLength: 48) }
        }
        // Tin lỗi giữ nút Gửi lại riêng cho VoiceOver, không gộp mất nút.
        .accessibilityElement(children: message.isOutgoing && message.state == .failed ? .contain : .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var bubble: some View {
        VStack(alignment: .leading, spacing: 3) {
            if showSenderName, let senderName = message.senderName, !senderName.isEmpty {
                Text(senderName)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.accentColor)
                    .lineLimit(1)
            }
            switch message.kind {
            case .text:
                Text(message.text)
                    .font(.body)
                    .foregroundColor(message.isOutgoing ? .white : .primary)
            case .unsupported(let label):
                Label(
                    "\(label) chưa hiển thị được trong app. Mở \(platformName) để xem.",
                    systemImage: "paperclip"
                )
                .font(.subheadline)
                .foregroundColor(message.isOutgoing ? .white : .secondary)
                if !message.text.isEmpty {
                    Text(message.text)
                        .font(.body)
                        .foregroundColor(message.isOutgoing ? .white : .primary)
                }
            }
            HStack(spacing: 3) {
                Spacer(minLength: 12)
                Text(Self.timeText(message.sentAt))
                    .font(.caption2)
                    .foregroundColor(message.isOutgoing ? Color.white.opacity(0.85) : .secondary)
                if message.isOutgoing {
                    Image(systemName: stateIcon)
                        .font(.caption2)
                        .foregroundColor(Color.white.opacity(0.85))
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(message.isOutgoing ? Color.accentColor : Color.secondary.opacity(0.15))
        .cornerRadius(18)
        .contextMenu {
            if case .text = message.kind, !message.text.isEmpty {
                Button {
                    UIPasteboard.general.string = message.text
                } label: {
                    Label("Sao chép", systemImage: "doc.on.doc")
                }
            }
        }
    }

    @ViewBuilder
    private var stateLine: some View {
        if message.isOutgoing {
            switch message.state {
            case .sending:
                Text("Đang gửi…")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            case .queued:
                Text("Đã xếp gửi, đang chờ tới lượt")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            case .failed:
                Button {
                    onRetry?()
                } label: {
                    Label("Chưa gửi được · Gửi lại", systemImage: "exclamationmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.red)
                        .frame(minHeight: 32)
                }
                .buttonStyle(.plain)
            case .unknown:
                Label("Chưa rõ đã gửi hay chưa, kiểm tra trên \(platformName)", systemImage: "questionmark.circle.fill")
                    .font(.caption2)
                    .foregroundColor(.orange)
            case .sent:
                EmptyView()
            }
        }
    }

    private var stateIcon: String {
        switch message.state {
        case .sending, .queued: return "clock"
        case .sent: return "checkmark"
        case .failed: return "exclamationmark.circle.fill"
        case .unknown: return "questionmark.circle.fill"
        }
    }

    private var accessibilityText: String {
        var parts: [String] = []
        if let senderName = message.senderName, !senderName.isEmpty, !message.isOutgoing {
            parts.append(senderName)
        }
        switch message.kind {
        case .text: parts.append(message.text)
        case .unsupported(let label): parts.append("\(label) chưa hiển thị được")
        }
        parts.append(Self.timeText(message.sentAt))
        if message.isOutgoing {
            switch message.state {
            case .sending: parts.append("đang gửi")
            case .queued: parts.append("đã xếp gửi")
            case .sent: parts.append("đã gửi")
            case .failed: parts.append("chưa gửi được, có nút gửi lại")
            case .unknown: parts.append("chưa rõ đã gửi hay chưa")
            }
        }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    static func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "vi_VN")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}

// MARK: - Chọn mẫu trả lời nhanh

/// Sheet mẫu nhanh: Huỷ chỉ đóng sheet này, chọn mẫu chỉ điền vào ô
/// nhập (không tự gửi) để nhân viên kiểm tra chỗ trống còn lại.
struct SGChatQuickReplyPickerView: View {
    let quickReplies: [SGChatQuickReply]
    let customerName: String
    var onCancel: (() -> Void)?
    let onSelect: (SGChatQuickReply) -> Void

    @Environment(\.dismiss) private var dismiss

    private func close() {
        if let onCancel { onCancel() } else { dismiss() }
    }

    var body: some View {
        List {
            if quickReplies.isEmpty {
                SGEmptyState(
                    systemImage: "text.bubble",
                    title: "Chưa có mẫu trả lời nhanh",
                    message: "Thêm luật trả lời trong Cài đặt → Business Suite → Tự động hoá & AI, mẫu sẽ hiện tại đây."
                )
                .listRowSeparator(.hidden)
            } else {
                Section {
                    ForEach(quickReplies) { reply in
                        Button {
                            onSelect(reply)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(reply.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                Text(reply.rendered(customerName: customerName))
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                                    .lineLimit(3)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } footer: {
                    Text("Chọn mẫu chỉ điền vào ô nhập, chưa gửi. Kiểm tra nội dung, nhất là chỗ trống trong dấu ngoặc, trước khi bấm gửi.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Mẫu trả lời nhanh")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Huỷ") { close() }
            }
        }
    }
}

// MARK: - Ô nhập nhiều dòng

/// UITextView bọc SwiftUI: TextEditor iOS 15 không xoá được nền mặc định
/// và không tự cao theo nội dung, ô nhập sẽ lệch tông Telegram.
struct SGChatComposerTextView: UIViewRepresentable {
    @Binding var text: String
    /// Tăng giá trị này để đưa con trỏ vào ô nhập (ví dụ sau khi chọn
    /// mẫu nhanh hoặc bấm Sửa ở thẻ AI).
    var focusToken: Int = 0

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.delegate = context.coordinator
        textView.backgroundColor = .clear
        textView.font = UIFont.preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.textColor = .label
        textView.textContainerInset = UIEdgeInsets(top: 9, left: 6, bottom: 9, right: 6)
        textView.textContainer.lineFragmentPadding = 0
        textView.accessibilityLabel = "Ô nhập tin nhắn"
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        context.coordinator.parent = self
        if textView.text != text {
            textView.text = text
        }
        if focusToken != context.coordinator.lastFocusToken {
            context.coordinator.lastFocusToken = focusToken
            if focusToken > 0, !textView.isFirstResponder {
                DispatchQueue.main.async { textView.becomeFirstResponder() }
            }
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: SGChatComposerTextView
        var lastFocusToken = 0

        init(parent: SGChatComposerTextView) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            if parent.text != textView.text {
                parent.text = textView.text
            }
        }
    }
}
