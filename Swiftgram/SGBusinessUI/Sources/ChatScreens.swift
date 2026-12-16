import SwiftUI
import UIKit
import UniformTypeIdentifiers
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
// Vòng media: composer chọn ảnh/video (PHPicker, không xin quyền thư
// viện ảnh) + file (Files), xem trước, chú thích, gửi qua action media
// của tầng app (job Zalo/Fanpage); Telegram mở màn chat gốc nên dùng
// composer gốc, Facebook cá nhân vẫn báo chưa hỗ trợ. Media đến hiện
// thumbnail/nhãn/link https an toàn trong bong bóng.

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
    /// Media/file mình gửi qua hàng đợi job (hiện nhãn + tên file +
    /// chú thích; bản này chưa xem lại được nội dung đã gửi trong app).
    case media(label: String, fileNames: [String])
    /// Media/file/link đến đã chuẩn hoá: thumbnail (nếu có), nhãn,
    /// tên/dung lượng/thời lượng, chạm mở link https an toàn.
    /// `text` của tin là chú thích kèm theo.
    case incomingMedia([SGIncomingMediaAttachment])
    /// Tin đính kèm đến chưa bóc được URL/loại (bản ghi cũ, loại
    /// lạ). Nhãn kèm theo để hiện rõ, không vẽ khung giả.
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
    /// Lý do cụ thể khi failed/unknown (file quá lớn, đuôi bị cấm,
    /// phiên hết hạn...), do tầng app dịch từ lỗi job. Nil thì UI
    /// hiện câu mặc định theo trạng thái.
    public var stateDetail: String?

    public init(
        id: String,
        text: String,
        isOutgoing: Bool,
        senderName: String? = nil,
        sentAt: Date,
        state: SGChatMessageState = .sent,
        kind: SGChatMessageKind = .text,
        stateDetail: String? = nil
    ) {
        self.id = id
        self.text = text
        self.isOutgoing = isOutgoing
        self.senderName = senderName
        self.sentAt = sentAt
        self.state = state
        self.kind = kind
        self.stateDetail = stateDetail
    }

    public var isMedia: Bool {
        if case .media = kind { return true }
        return false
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
    /// tầng app).
    public var onSendText: ((SGConversationSummary, String) async -> (SGChatMessage?, String?))?
    /// Gửi media/file + chú thích qua hàng đợi job của nick Zalo.
    /// Cùng hợp đồng kết quả như gửi chữ: trả lỗi = chắc chắn chưa
    /// xếp/gửi, trả (nil, nil) hoặc tin `.unknown` = không rõ, UI
    /// không cho gửi lại để tránh trùng. Nil action = nền tảng này
    /// chưa gửi media trong app, composer báo rõ chưa hỗ trợ.
    public var onSendMedia: ((SGConversationSummary, String, [SGMediaAttachmentDraft]) async -> (SGChatMessage?, String?))?
    /// Gửi lại tay một bong bóng media `failed` sau khi mở lại app:
    /// tầng app lấy file staged của job cũ xếp job mới. Chỉ gọi cho
    /// tin failed; tin unknown không bao giờ đi đường này.
    public var onRetryMedia: ((SGConversationSummary, SGChatMessage) async -> (SGChatMessage?, String?))?
    /// AI gợi ý câu trả lời dựa trên các tin đang hiển thị.
    public var onSuggestReply: ((SGConversationSummary, [SGChatMessage]) async -> (SGChatSuggestion?, String?))?
    /// Đánh dấu đã đọc khi mở hội thoại.
    public var onMarkRead: ((SGConversationSummary) -> Void)?

    public init(
        onLoadMessages: ((SGConversationSummary) async -> ([SGChatMessage]?, String?))? = nil,
        onSendText: ((SGConversationSummary, String) async -> (SGChatMessage?, String?))? = nil,
        onSendMedia: ((SGConversationSummary, String, [SGMediaAttachmentDraft]) async -> (SGChatMessage?, String?))? = nil,
        onRetryMedia: ((SGConversationSummary, SGChatMessage) async -> (SGChatMessage?, String?))? = nil,
        onSuggestReply: ((SGConversationSummary, [SGChatMessage]) async -> (SGChatSuggestion?, String?))? = nil,
        onMarkRead: ((SGConversationSummary) -> Void)? = nil
    ) {
        self.onLoadMessages = onLoadMessages
        self.onSendText = onSendText
        self.onSendMedia = onSendMedia
        self.onRetryMedia = onRetryMedia
        self.onSuggestReply = onSuggestReply
        self.onMarkRead = onMarkRead
    }

    public var canSendText: Bool { onSendText != nil }
    public var canSendMedia: Bool { onSendMedia != nil }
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
    public var avatarImageProvider: ((SGConversationSummary) -> UIImage?)?
    public var mediaThumbnailProvider: ((SGConversationSummary, URL) -> UIImage?)?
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
    /// Đính kèm đã chọn, đang xem trước trong composer, chưa gửi.
    @State private var pendingAttachments: [SGMediaAttachmentDraft] = []
    @State private var showingPhotoPicker = false
    @State private var showingFileImporter = false
    @State private var isLoadingAttachments = false
    /// File của bong bóng media failed trong phiên này, giữ để gửi
    /// lại tay ngay; mở lại app thì gửi lại qua file staged của job.
    @State private var retainedMediaDrafts: [String: [SGMediaAttachmentDraft]] = [:]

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
        avatarImageProvider: ((SGConversationSummary) -> UIImage?)? = nil,
        mediaThumbnailProvider: ((SGConversationSummary, URL) -> UIImage?)? = nil,
        initialMessages: [SGChatMessage] = [],
        onCancel: (() -> Void)? = nil
    ) {
        self.summary = summary
        self.accountName = accountName
        self.actions = actions
        self.quickReplies = quickReplies
        self.sendBlockedReason = sendBlockedReason
        self.avatarImageProvider = avatarImageProvider
        self.mediaThumbnailProvider = mediaThumbnailProvider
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
    /// Gửi media được khi nick/Page không bị khoá gửi và tầng app
    /// đã nối action media (Zalo + Fanpage). Telegram không dùng
    /// màn này: hội thoại Telegram mở màn chat gốc với composer
    /// media gốc, nên ở đây chỉ báo rõ đường đó thay vì dựng
    /// composer trùng.
    private var mediaSendNotice: String? {
        if platform == .telegram {
            return "Hội thoại Telegram mở trong màn chat gốc, gửi ảnh/file bằng nút đính kèm của Telegram tại đó."
        }
        if (platform != .zalo && platform != .facebookPage)
            || !actions.canSendMedia {
            return "Gửi ảnh/file chưa hỗ trợ qua \(SGPlatformBadge.name(platform)) trong app ở bản này. Hiện chỉ gửi được qua Zalo và Fanpage đã kết nối; mở app gốc để gửi ảnh/file."
        }
        if let sendBlockedReason, !sendBlockedReason.isEmpty { return sendBlockedReason }
        return nil
    }
    private var canSendMediaNow: Bool { mediaSendNotice == nil }
    private var hasComposerContent: Bool {
        !trimmedDraft.isEmpty || !pendingAttachments.isEmpty
    }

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
        .interactiveDismissDisabled(hasComposerContent)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // Deployment target iOS 15: ToolbarContentBuilder chưa có
            // buildOptional (chỉ từ iOS 16) nên KHÔNG đặt `if` trực tiếp
            // trong .toolbar — điều kiện nằm trong nội dung ToolbarItem
            // (ViewBuilder, buildOptional có từ iOS 14). onCancel nil thì
            // item rỗng, nút quay lại hệ thống vẫn hiện khi push.
            ToolbarItem(placement: .navigationBarLeading) {
                if let onCancel {
                    Button("Đóng") {
                        if !hasComposerContent {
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
            Text("Nội dung và ảnh/file đang chọn chưa được gửi và sẽ mất khi đóng hội thoại.")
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
        // PHPicker chạy ngoài tiến trình: người dùng tự chọn ảnh/video,
        // app không xin quyền thư viện ảnh và không thấy ảnh chưa chọn.
        .sheet(isPresented: $showingPhotoPicker) {
            SGChatPhotoPicker(
                selectionLimit: max(
                    1, SGMediaAttachmentDraft.maxBatchCount - pendingAttachments.count),
                onFinish: { drafts, error in
                    showingPhotoPicker = false
                    addPendingAttachments(drafts, loadError: error)
                },
                onCancel: { showingPhotoPicker = false }
            )
            .ignoresSafeArea()
        }
        // Files: hệ thống cấp quyền đọc đúng file đã chọn qua
        // security-scoped URL, không cần quyền thư mục.
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            importFiles(result)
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
                imageProvider: avatarImageProvider.map { provider in { _ in provider(summary) } }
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
                            thumbnailImageProvider: mediaThumbnailProvider.map { provider in
                                { url in provider(summary, url) }
                            },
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
            // Đang chọn đính kèm thì lý do khoá gửi media là lý do
            // hiện; còn lại hiện lý do khoá gửi chữ như trước.
            if let notice = pendingAttachments.isEmpty ? sendNotice : mediaSendNotice {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "pause.circle.fill")
                        .foregroundColor(.orange)
                        .accessibilityHidden(true)
                    Text(notice)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer(minLength: 0)
                }
            }
            if isLoadingAttachments {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Đang đọc ảnh/file đã chọn…")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer(minLength: 0)
                }
            }
            if !pendingAttachments.isEmpty {
                pendingAttachmentPreview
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
                        Text(pendingAttachments.isEmpty ? "Nhắn tin…" : "Thêm chú thích…")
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
                if !hasComposerContent {
                    Button {
                        unsupportedNotice = "Ghi âm chưa hỗ trợ gửi qua \(SGPlatformBadge.name(platform)) trong app ở bản này."
                    } label: {
                        Image(systemName: "mic.fill")
                            .font(.title3)
                            .foregroundColor(.secondary)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Ghi âm, chưa hỗ trợ")
                } else {
                    // Có đính kèm thì nút gửi theo cổng media, chữ
                    // trong ô nhập thành chú thích của lô file.
                    let sendEnabled = pendingAttachments.isEmpty
                        ? canSendNow : canSendMediaNow
                    Button {
                        sendDraft()
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 32))
                            .foregroundColor(sendEnabled ? .accentColor : .secondary)
                            .frame(width: 44, height: 44)
                    }
                    .disabled(!sendEnabled || isLoadingAttachments)
                    .accessibilityLabel(
                        pendingAttachments.isEmpty ? "Gửi tin" : "Gửi ảnh/file đã chọn")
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

    /// Xem trước đính kèm đã chọn: ảnh hiện thumbnail, file/video
    /// hiện biểu tượng + tên + dung lượng; xoá từng file trước khi gửi.
    private var pendingAttachmentPreview: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(pendingAttachments) { attachment in
                        VStack(spacing: 3) {
                            ZStack(alignment: .topTrailing) {
                                attachmentThumbnail(attachment)
                                Button {
                                    pendingAttachments.removeAll { $0.id == attachment.id }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundColor(.white)
                                        .background(Circle().fill(Color.black.opacity(0.55)))
                                        .frame(width: 28, height: 28)
                                }
                                .accessibilityLabel("Bỏ \(attachment.fileName)")
                            }
                            Text(attachment.fileName)
                                .font(.caption2)
                                .lineLimit(1)
                                .frame(width: 72)
                            Text(SGMediaAttachmentDraft.sizeText(attachment.data.count))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            Text("\(pendingAttachments.count) file · \(SGMediaAttachmentDraft.sizeText(pendingAttachments.reduce(0) { $0 + $1.data.count })) · chữ trong ô nhập sẽ là chú thích")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }

    @ViewBuilder
    private func attachmentThumbnail(_ attachment: SGMediaAttachmentDraft) -> some View {
        if attachment.isImage, let image = UIImage(data: attachment.data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 72, height: 72)
                .clipped()
                .cornerRadius(10)
                .accessibilityLabel("Ảnh \(attachment.fileName)")
        } else {
            VStack(spacing: 4) {
                Image(systemName: attachment.isVideo ? "video.fill" : "doc.fill")
                    .font(.title2)
                Text(attachment.kindLabel)
                    .font(.caption2.weight(.semibold))
            }
            .foregroundColor(.secondary)
            .frame(width: 72, height: 72)
            .background(Color(UIColor.secondarySystemBackground))
            .cornerRadius(10)
            .accessibilityLabel("\(attachment.kindLabel) \(attachment.fileName)")
        }
    }

    /// Nhận đính kèm từ trình chọn: kiểm tra cả lô (số lượng, dung
    /// lượng, kích thước ảnh) trước khi đưa vào preview; file hỏng
    /// bị loại kèm lý do, file tốt vẫn giữ.
    private func addPendingAttachments(
        _ drafts: [SGMediaAttachmentDraft], loadError: String?
    ) {
        isLoadingAttachments = false
        var accepted: [SGMediaAttachmentDraft] = []
        var problems: [String] = []
        if let loadError, !loadError.isEmpty { problems.append(loadError) }
        for draft in drafts {
            if let error = draft.validationError {
                problems.append(error)
            } else {
                accepted.append(draft)
            }
        }
        let combined = pendingAttachments + accepted
        // Fanpage trần 25 MB/file: báo ngay lúc chọn, không chờ bấm gửi.
        let batchError = platform == .facebookPage
            ? SGMediaAttachmentDraft.facebookBatchValidationError(combined)
            : SGMediaAttachmentDraft.batchValidationError(combined)
        if let batchError, !accepted.isEmpty {
            // Lô vượt trần: giữ nguyên preview cũ, báo rõ để bỏ bớt.
            bannerError = batchError
            return
        }
        pendingAttachments = combined
        bannerError = problems.isEmpty ? nil : problems.joined(separator: "\n")
        if !accepted.isEmpty { focusToken += 1 }
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            // Huỷ chọn file không phải lỗi, không xoá preview đang có.
            if (error as? CocoaError)?.code == .userCancelled { return }
            bannerError = "Không đọc được file đã chọn: \(error.localizedDescription)"
        case .success(let urls):
            guard !urls.isEmpty else { return }
            isLoadingAttachments = true
            Task {
                let loaded = await Task.detached(priority: .userInitiated) {
                    SGChatAttachmentLoader.loadFiles(urls: urls)
                }.value
                await MainActor.run {
                    addPendingAttachments(loaded.drafts, loadError: loaded.error)
                }
            }
        }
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
            if actions.canSendMedia,
               platform == .zalo || platform == .facebookPage {
                // Chọn xong mới xem trước + thêm chú thích, chưa gửi
                // ngay; nick đang bị khoá gửi thì nút gửi khoá kèm lý do.
                Button {
                    showingPhotoPicker = true
                } label: {
                    Label("Ảnh hoặc video", systemImage: "photo")
                }
                .disabled(isLoadingAttachments)
                Button {
                    showingFileImporter = true
                } label: {
                    Label("File", systemImage: "doc")
                }
                .disabled(isLoadingAttachments)
            } else {
                // Nền tảng chưa nối media: hiện rõ chưa hỗ trợ, không
                // mở trình chọn ảnh/file rồi bỏ đó.
                Button {
                    unsupportedNotice = mediaSendNotice
                } label: {
                    Label("Ảnh (chưa hỗ trợ)", systemImage: "photo")
                }
                Button {
                    unsupportedNotice = mediaSendNotice
                } label: {
                    Label("File (chưa hỗ trợ)", systemImage: "doc")
                }
            }
            Button {
                unsupportedNotice = "Ghi âm chưa hỗ trợ qua \(SGPlatformBadge.name(platform)) trong app ở bản này."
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
            // Tin media đã gửi hoặc chưa rõ kết quả thì không còn
            // đường gửi lại trong phiên: bỏ dữ liệu file đang giữ tạm.
            for message in merged where message.state == .sent || message.state == .unknown {
                retainedMediaDrafts.removeValue(forKey: message.id)
            }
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

    // MARK: Gửi tin chữ / media

    private func sendDraft() {
        if !pendingAttachments.isEmpty {
            guard canSendMediaNow else {
                bannerError = mediaSendNotice
                return
            }
            if let batchError = SGMediaAttachmentDraft.batchValidationError(
                pendingAttachments) {
                bannerError = batchError
                return
            }
            let caption = trimmedDraft
            let attachments = pendingAttachments
            draft = ""
            pendingAttachments = []
            suggestion = nil
            enqueueMediaSend(caption: caption, attachments: attachments)
            return
        }
        let text = trimmedDraft
        guard !text.isEmpty else { return }
        guard canSendNow else {
            bannerError = sendNotice
            return
        }
        draft = ""
        enqueueSend(text: text)
    }

    private func enqueueMediaSend(
        caption: String, attachments: [SGMediaAttachmentDraft]
    ) {
        let local = SGChatMessage(
            id: "local-\(UUID().uuidString)",
            text: caption,
            isOutgoing: true,
            sentAt: Date(),
            state: .sending,
            kind: .media(
                label: SGMediaAttachmentDraft.batchLabel(attachments),
                fileNames: attachments.map(\.fileName))
        )
        messages.append(local)
        retainedMediaDrafts[local.id] = attachments
        Task {
            await performMediaSend(
                localID: local.id, caption: caption, attachments: attachments)
        }
    }

    private func performMediaSend(
        localID: String, caption: String,
        attachments: [SGMediaAttachmentDraft]
    ) async {
        guard let onSendMedia = actions.onSendMedia else {
            updateMessage(id: localID) { $0.state = .failed }
            if !didReplySuccessfully { needsReply = summary.needsReply }
            bannerError = mediaSendNotice
            return
        }
        let (sent, error) = await onSendMedia(summary, caption, attachments)
        if let sent {
            replaceLocalBubble(id: localID, with: sent)
            // Job đã xếp: giữ file theo mã job để job failed sau đó
            // còn gửi lại tay được trong phiên này.
            retainedMediaDrafts.removeValue(forKey: localID)
            if sent.state == .queued || sent.state == .sending
                || sent.state == .failed {
                retainedMediaDrafts[sent.id] = attachments
            }
            didReplySuccessfully = true
            needsReply = false
            bannerError = error
        } else if let error {
            // Lỗi rõ ràng, chắc chắn chưa xếp/gửi: bong bóng failed
            // kèm nút gửi lại, file vẫn giữ trong phiên.
            updateMessage(id: localID) {
                $0.state = .failed
                $0.stateDetail = error
            }
            if !didReplySuccessfully { needsReply = summary.needsReply }
            bannerError = error
        } else {
            // Không rõ kết quả: không gửi lại, bỏ file giữ tạm.
            updateMessage(id: localID) { $0.state = .unknown }
            retainedMediaDrafts.removeValue(forKey: localID)
            if !didReplySuccessfully { needsReply = summary.needsReply }
            bannerError = "Chưa rõ ảnh/file đã gửi hay chưa. Kiểm tra trên \(SGPlatformBadge.name(platform)) trước, đừng gửi lại vội để tránh trùng tin cho khách."
        }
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
        // Chỉ tin failed (chắc chắn chưa gửi) mới gửi lại được. Tin
        // unknown không có nút gửi lại ở UI và cũng chặn ở đây.
        guard message.state == .failed else { return }
        if message.isMedia {
            guard canSendMediaNow else {
                bannerError = mediaSendNotice
                return
            }
            if let attachments = retainedMediaDrafts[message.id],
               !attachments.isEmpty {
                updateMessage(id: message.id) {
                    $0.state = .sending
                    $0.stateDetail = nil
                }
                Task {
                    await performMediaSend(
                        localID: message.id, caption: message.text,
                        attachments: attachments)
                }
            } else if let onRetryMedia = actions.onRetryMedia {
                // Mở lại app: file nằm ở outbox của job cũ, tầng app
                // xếp job mới từ file staged đó.
                updateMessage(id: message.id) {
                    $0.state = .sending
                    $0.stateDetail = nil
                }
                Task {
                    let (sent, error) = await onRetryMedia(summary, message)
                    if let sent {
                        replaceLocalBubble(id: message.id, with: sent)
                        didReplySuccessfully = true
                        needsReply = false
                        bannerError = error
                    } else if let error {
                        updateMessage(id: message.id) {
                            $0.state = .failed
                            $0.stateDetail = error
                        }
                        bannerError = error
                    } else {
                        updateMessage(id: message.id) { $0.state = .unknown }
                        bannerError = "Chưa rõ ảnh/file đã gửi hay chưa. Kiểm tra trên \(SGPlatformBadge.name(platform)) trước, đừng gửi lại vội để tránh trùng tin cho khách."
                    }
                }
            } else {
                bannerError = "Không còn file của tin này trên máy. Chọn lại ảnh/file rồi gửi."
            }
            return
        }
        guard canSendNow else {
            bannerError = sendNotice
            return
        }
        updateMessage(id: message.id) {
            $0.state = .sending
            $0.stateDetail = nil
        }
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
    var thumbnailImageProvider: ((URL) -> UIImage?)?
    var onRetry: (() -> Void)?

    @Environment(\.openURL) private var openURL
    /// Liên kết khách gửi chờ xác nhận mở (hiện rõ host đích).
    @State private var pendingLink: SGIncomingMediaAttachment?

    private var hasTappableMedia: Bool {
        if case .incomingMedia(let attachments) = message.kind {
            return attachments.contains { $0.url != nil }
        }
        return false
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            if message.isOutgoing { Spacer(minLength: 48) }
            VStack(alignment: message.isOutgoing ? HorizontalAlignment.trailing : HorizontalAlignment.leading, spacing: 3) {
                bubble
                stateLine
            }
            if !message.isOutgoing { Spacer(minLength: 48) }
        }
        // Tin lỗi/media chạm mở được giữ nút riêng cho VoiceOver,
        // không gộp mất nút.
        .accessibilityElement(children: (message.isOutgoing && message.state == .failed) || hasTappableMedia ? AccessibilityChildBehavior.contain : AccessibilityChildBehavior.combine)
        .accessibilityLabel(accessibilityText)
        .confirmationDialog(
            "Mở liên kết khách gửi?",
            isPresented: Binding(
                get: { pendingLink != nil },
                set: { if !$0 { pendingLink = nil } }),
            titleVisibility: .visible
        ) {
            Button("Mở \(pendingLink?.urlHost ?? "liên kết")") {
                if let url = pendingLink?.url { openURL(url) }
                pendingLink = nil
            }
            Button("Huỷ", role: .cancel) { pendingLink = nil }
        } message: {
            Text("Liên kết sẽ mở ngoài app tại \(pendingLink?.urlHost ?? "trang đích"). Chỉ mở khi bạn tin người gửi.")
        }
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
                    .foregroundColor(message.isOutgoing ? Color.white : Color.primary)
            case .media(let label, let fileNames):
                Label(
                    fileNames.count > 1
                        ? "\(label) · \(fileNames.count) file"
                        : "\(label) · \(fileNames.first ?? "")",
                    systemImage: Self.mediaIcon(label: label)
                )
                .font(.subheadline.weight(.semibold))
                .foregroundColor(message.isOutgoing ? Color.white : Color.primary)
                .lineLimit(2)
                if fileNames.count > 1 {
                    Text(fileNames.joined(separator: ", "))
                        .font(.caption)
                        .foregroundColor(
                            message.isOutgoing ? Color.white.opacity(0.85) : Color.secondary)
                        .lineLimit(3)
                }
                if !message.text.isEmpty {
                    Text(message.text)
                        .font(.body)
                        .foregroundColor(message.isOutgoing ? Color.white : Color.primary)
                }
            case .incomingMedia(let attachments):
                ForEach(attachments) { attachment in
                    incomingAttachmentView(attachment)
                }
                if !message.text.isEmpty {
                    Text(message.text)
                        .font(.body)
                        .foregroundColor(message.isOutgoing ? Color.white : Color.primary)
                }
            case .unsupported(let label):
                Label(
                    "\(label) chưa hiển thị được trong app. Mở \(platformName) để xem.",
                    systemImage: "paperclip"
                )
                .font(.subheadline)
                .foregroundColor(message.isOutgoing ? Color.white : Color.secondary)
                if !message.text.isEmpty {
                    Text(message.text)
                        .font(.body)
                        .foregroundColor(message.isOutgoing ? Color.white : Color.primary)
                }
            }
            HStack(spacing: 3) {
                Spacer(minLength: 12)
                Text(Self.timeText(message.sentAt))
                    .font(.caption2)
                    .foregroundColor(message.isOutgoing ? Color.white.opacity(0.85) : Color.secondary)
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

    /// Một đính kèm đến: thumbnail (ảnh/video/GIF/nhãn dán/liên
    /// kết có thumb) + nhãn/tên/dung lượng; chạm mở URL https đã
    /// kiểm tra ở Core. Không có URL an toàn thì chỉ hiện nhãn,
    /// không có nút mở giả. File không tự tải về máy.
    @ViewBuilder
    private func incomingAttachmentView(
        _ attachment: SGIncomingMediaAttachment
    ) -> some View {
        let content = VStack(alignment: .leading, spacing: 4) {
            if attachment.kind.showsThumbnail,
               let thumbnailURL = attachment.thumbnailURL {
                incomingThumbnailView(attachment, thumbnailURL: thumbnailURL)
            }
            HStack(spacing: 6) {
                Image(systemName: attachment.kind.systemImage)
                VStack(alignment: .leading, spacing: 1) {
                    Text(attachment.kind.label)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let detail = attachment.detailText {
                        Text(detail)
                            .font(.caption)
                            .foregroundColor(
                                message.isOutgoing
                                    ? Color.white.opacity(0.85) : Color.secondary)
                            .lineLimit(2)
                    }
                    if attachment.url != nil,
                       attachment.kind == .link || attachment.kind == .file,
                       let host = attachment.urlHost {
                        Text(host)
                            .font(.caption2)
                            .foregroundColor(
                                message.isOutgoing
                                    ? Color.white.opacity(0.85) : Color.secondary)
                            .lineLimit(1)
                    }
                }
                if attachment.url != nil {
                    Image(systemName: "arrow.up.forward.square")
                        .font(.caption)
                        .accessibilityHidden(true)
                }
            }
            .foregroundColor(message.isOutgoing ? Color.white : Color.primary)
        }
        if let url = attachment.url {
            Button {
                // Liên kết khách gửi: xác nhận kèm host trước khi
                // mở ngoài app. Media CDN mở thẳng.
                if attachment.kind == .link {
                    pendingLink = attachment
                } else {
                    openURL(url)
                }
            } label: {
                content.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(attachmentOpenLabel(attachment))
        } else {
            content
        }
    }

    private func attachmentOpenLabel(
        _ attachment: SGIncomingMediaAttachment
    ) -> String {
        if let detail = attachment.detailText {
            return "Mở \(attachment.kind.label), \(detail)"
        }
        return "Mở \(attachment.kind.label)"
    }

    /// Thumbnail đính kèm đến. Tách khỏi incomingAttachmentView và bọc
    /// if/else trong Group trước khi gắn .frame/.clipped: gắn modifier
    /// thẳng sau khối if/else trong ViewBuilder khiến trình biên dịch
    /// không suy ra được kiểu cơ sở của `.frame` (Codemagic 16/12/2026).
    private func incomingThumbnailView(
        _ attachment: SGIncomingMediaAttachment,
        thumbnailURL: URL
    ) -> some View {
        ZStack {
            Group {
                if let image = thumbnailImageProvider?(thumbnailURL) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    // Chưa có provider theo nick hoặc cache trượt:
                    // placeholder, không tải thẳng CDN bằng IP thật.
                    incomingThumbnailPlaceholder(attachment)
                }
            }
            .frame(width: 220, height: 160)
            .clipped()
            .cornerRadius(12)
            if attachment.kind == .video {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 44))
                    .foregroundColor(.white)
                    .shadow(radius: 4)
            }
        }
        .accessibilityHidden(true)
    }

    private func incomingThumbnailPlaceholder(
        _ attachment: SGIncomingMediaAttachment
    ) -> some View {
        VStack(spacing: 4) {
            Image(systemName: attachment.kind.systemImage)
                .font(.title)
            Text(attachment.kind.label)
                .font(.caption.weight(.semibold))
        }
        .foregroundColor(.secondary)
        .frame(width: 220, height: 160)
        .background(Color.secondary.opacity(0.15))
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
                VStack(alignment: .trailing, spacing: 1) {
                    if let detail = message.stateDetail, !detail.isEmpty {
                        Text(detail)
                            .font(.caption2)
                            .foregroundColor(.red)
                            .multilineTextAlignment(.trailing)
                    }
                    Button {
                        onRetry?()
                    } label: {
                        Label("Chưa gửi được · Gửi lại", systemImage: "exclamationmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.red)
                            .frame(minHeight: 32)
                    }
                    .buttonStyle(.plain)
                }
            case .unknown:
                // Không có nút gửi lại: có thể đã tới khách, gửi nữa
                // sẽ trùng tin.
                Label(
                    message.stateDetail
                        ?? "Chưa rõ đã gửi hay chưa, kiểm tra trên \(platformName)",
                    systemImage: "questionmark.circle.fill")
                    .font(.caption2)
                    .foregroundColor(.orange)
                    .multilineTextAlignment(.trailing)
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
        case .media(let label, let fileNames):
            parts.append("\(label) \(fileNames.joined(separator: ", "))")
            if !message.text.isEmpty { parts.append(message.text) }
        case .incomingMedia(let attachments):
            for attachment in attachments {
                parts.append(attachment.detailText.map {
                    "\(attachment.kind.label), \($0)"
                } ?? attachment.kind.label)
            }
            if !message.text.isEmpty { parts.append(message.text) }
        case .unsupported(let label): parts.append("\(label) chưa hiển thị được")
        }
        if let detail = message.stateDetail, !detail.isEmpty,
           message.state == .failed || message.state == .unknown {
            parts.append(detail)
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

    static func mediaIcon(label: String) -> String {
        switch label {
        case "Ảnh", "GIF": return "photo.fill"
        case "Video": return "video.fill"
        default: return "doc.fill"
        }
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
