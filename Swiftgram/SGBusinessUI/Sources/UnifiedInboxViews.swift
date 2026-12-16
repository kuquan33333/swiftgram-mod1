import SwiftUI
import UIKit
import SGBusinessCore
import SGUnifiedInbox

/// Hàng lọc nền tảng + danh sách hội thoại chung cho tab Chat.
///
/// Đây là lớp giao diện trong module, chưa tự gắn vào TelegramUI: tầng tích hợp
/// quyết định khi nào hiện danh sách này thay cho ChatListController gốc theo
/// `SGUnifiedInboxContainer.presentation(hasExternalAccounts:)`. Lọc Telegram
/// vẫn phải hiện danh sách gốc để không phá tìm kiếm/stories/soạn tin.
public struct SGUnifiedInboxView: View {
    @State private var container: SGUnifiedInboxContainer
    @State private var visibleLimit: Int
    @State private var isRefreshing = false
    @State private var chatSummary: SGConversationSummary?

    private let pageSize: Int
    private let onSelect: (SGUnifiedInboxRoute) -> Void
    private let onFilterChanged: ((SGInboxPlatformFilter) -> Void)?
    /// Kéo để làm mới: tầng app nạp lại tóm tắt rồi trả container mới.
    /// Trả nil nghĩa là giữ nguyên dữ liệu hiện tại (ví dụ lỗi mạng đã báo riêng).
    private let onRefresh: (() async -> SGUnifiedInboxContainer?)?
    private let avatarImageProvider: ((String) -> UIImage?)?
    /// Có action chat thì bấm hội thoại Zalo/Facebook mở màn chat trong
    /// module (sheet, Đóng lùi đúng một cấp) và không gọi `onSelect` cho
    /// hội thoại đó. Để nil giữ nguyên hành vi cũ: mọi lựa chọn đều qua
    /// `onSelect` để tầng tích hợp tự điều hướng. Telegram luôn qua
    /// `onSelect` để mở chat gốc.
    private let chatActions: SGChatActions?
    private let chatQuickReplies: [SGChatQuickReply]
    private let chatAccountNameProvider: ((SGAccountKey) -> String?)?
    private let chatSendBlockedReasonProvider: ((SGConversationSummary) -> String?)?

    public init(
        container: SGUnifiedInboxContainer,
        pageSize: Int = 50,
        onSelect: @escaping (SGUnifiedInboxRoute) -> Void,
        onFilterChanged: ((SGInboxPlatformFilter) -> Void)? = nil,
        onRefresh: (() async -> SGUnifiedInboxContainer?)? = nil,
        avatarImageProvider: ((String) -> UIImage?)? = nil,
        chatActions: SGChatActions? = nil,
        chatQuickReplies: [SGChatQuickReply] = [],
        chatAccountNameProvider: ((SGAccountKey) -> String?)? = nil,
        chatSendBlockedReasonProvider: ((SGConversationSummary) -> String?)? = nil
    ) {
        _container = State(initialValue: container)
        _visibleLimit = State(initialValue: max(1, pageSize))
        self.pageSize = max(1, pageSize)
        self.onSelect = onSelect
        self.onFilterChanged = onFilterChanged
        self.onRefresh = onRefresh
        self.avatarImageProvider = avatarImageProvider
        self.chatActions = chatActions
        self.chatQuickReplies = chatQuickReplies
        self.chatAccountNameProvider = chatAccountNameProvider
        self.chatSendBlockedReasonProvider = chatSendBlockedReasonProvider
    }

    private var page: SGInboxPage {
        container.page(offset: 0, limit: visibleLimit)
    }

    public var body: some View {
        VStack(spacing: 0) {
            SGInboxFilterBar(
                chips: container.filterChips(),
                onSelect: { filter in
                    container.select(filter)
                    visibleLimit = pageSize
                    onFilterChanged?(filter)
                }
            )
            Divider()
            content
        }
        .searchable(text: Binding(get: { container.searchText }, set: { container.searchText = $0 }), prompt: "Tìm hội thoại")
        .onChange(of: container.searchText) { _ in visibleLimit = pageSize }
        .sheet(isPresented: Binding(
            get: { chatSummary != nil },
            set: { if !$0 { chatSummary = nil } }
        )) {
            if let chatSummary, let chatActions {
                NavigationView {
                    SGExternalChatView(
                        summary: chatSummary,
                        accountName: chatAccountNameProvider?(chatSummary.key.account),
                        actions: chatActions,
                        quickReplies: chatQuickReplies,
                        sendBlockedReason: chatSendBlockedReasonProvider?(chatSummary),
                        avatarImageProvider: avatarImageProvider,
                        onCancel: { self.chatSummary = nil }
                    )
                }
                .navigationViewStyle(.stack)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if page.items.isEmpty {
            List {
                SGInboxEmptyState(filter: container.selectedFilter, isSearching: !container.searchText.isEmpty)
                    .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .refreshable { await refresh() }
        } else {
            List {
                ForEach(page.items, id: \.key.description) { item in
                    Button {
                        if chatActions != nil, item.key.account.platform != .telegram {
                            chatSummary = item
                        } else if let route = SGUnifiedInboxContainer.route(for: item) {
                            onSelect(route)
                        }
                    } label: {
                        SGConversationRow(item: item, avatarImageProvider: avatarImageProvider)
                    }
                    .buttonStyle(.plain)
                    .onAppear {
                        if item.key == page.items.last?.key, page.hasMore {
                            visibleLimit += pageSize
                        }
                    }
                }
                if page.hasMore {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .refreshable { await refresh() }
        }
    }

    private func refresh() async {
        guard let onRefresh, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        if let updated = await onRefresh() {
            // Giữ lọc/tìm kiếm người dùng đang xem, chỉ thay dữ liệu.
            var next = updated
            next.select(container.selectedFilter)
            next.searchText = container.searchText
            next.onlyUnread = container.onlyUnread
            next.onlyNeedsReply = container.onlyNeedsReply
            container = next
        }
    }
}

/// Hàng chip Tất cả/Telegram/Zalo/Facebook, cuộn ngang, badge chưa đọc từng lọc.
/// Kích thước chạm tối thiểu 44pt, màu hệ thống để đúng dark mode và gần theme gốc.
public struct SGInboxFilterBar: View {
    public let chips: [SGInboxFilterChip]
    public let onSelect: (SGInboxPlatformFilter) -> Void

    public init(chips: [SGInboxFilterChip], onSelect: @escaping (SGInboxPlatformFilter) -> Void) {
        self.chips = chips
        self.onSelect = onSelect
    }

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(chips) { chip in
                    Button {
                        onSelect(chip.filter)
                    } label: {
                        HStack(spacing: 6) {
                            Text(chip.title)
                                .font(.subheadline.weight(chip.isSelected ? .semibold : .regular))
                                .lineLimit(1)
                            if chip.unreadBadge > 0 {
                                Text(chip.unreadBadge > 99 ? "99+" : "\(chip.unreadBadge)")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(chip.isSelected ? Color.white.opacity(0.25) : Color.secondary.opacity(0.2))
                                    .clipShape(Capsule())
                            }
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .foregroundColor(chip.isSelected ? .white : .primary)
                        .background(chip.isSelected ? Color.accentColor : Color.secondary.opacity(0.12))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(chip.unreadBadge > 0 ? "\(chip.title), \(chip.unreadBadge) chưa đọc" : chip.title)
                    .accessibilityAddTraits(chip.isSelected ? [.isSelected] : [])
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }
}

/// Một dòng hội thoại kiểu danh sách Chat gốc: avatar lớn, hai dòng chữ,
/// giờ bên phải, pill chưa đọc, biểu tượng ghim/tắt thông báo/cần trả lời.
public struct SGConversationRow: View {
    public let item: SGConversationSummary
    public var avatarImageProvider: ((String) -> UIImage?)?

    public init(item: SGConversationSummary, avatarImageProvider: ((String) -> UIImage?)? = nil) {
        self.item = item
        self.avatarImageProvider = avatarImageProvider
    }

    public var body: some View {
        HStack(spacing: 12) {
            SGConversationAvatar(title: item.title, platform: item.key.account.platform, avatarCacheKey: item.avatarCacheKey, imageProvider: avatarImageProvider)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.title.isEmpty ? item.key.remoteConversationID : item.title)
                        .font(.body.weight(item.unreadCount > 0 ? .semibold : .regular))
                        .lineLimit(2)
                    if item.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    if item.isMuted {
                        Image(systemName: "bell.slash.fill")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    Spacer(minLength: 8)
                    Text(Self.timeText(item.lastMessageAt))
                        .font(.caption)
                        .foregroundColor(item.unreadCount > 0 && !item.isMuted ? .accentColor : .secondary)
                        .lineLimit(1)
                }
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.lastMessagePreview.isEmpty ? "Chưa có tin nhắn" : item.lastMessagePreview)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                        if item.needsReply || !item.tags.isEmpty {
                            HStack(spacing: 6) {
                                if item.needsReply {
                                    Text("Cần trả lời")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundColor(.orange)
                                }
                                ForEach(item.tags.prefix(2), id: \.self) { tag in
                                    Text(tag)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    Spacer(minLength: 8)
                    if item.unreadCount > 0 {
                        Text(item.unreadCount > 99 ? "99+" : "\(item.unreadCount)")
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(item.isMuted ? Color.secondary : Color.accentColor)
                            .clipShape(Capsule())
                    }
                }
            }
        }
        .padding(.vertical, 6)
        .frame(minHeight: 64)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var parts = [item.title, SGPlatformBadge.name(item.key.account.platform), item.lastMessagePreview]
        if item.unreadCount > 0 { parts.append("\(item.unreadCount) tin chưa đọc") }
        if item.needsReply { parts.append("cần trả lời") }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    static func timeText(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if calendar.isDateInYesterday(date) {
            return "Hôm qua"
        }
        if let days = calendar.dateComponents([.day], from: date, to: now).day, days < 7 {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "vi_VN")
            formatter.dateFormat = "EEE"
            return formatter.string(from: date)
        }
        return date.formatted(date: .numeric, time: .omitted)
    }
}

/// Avatar chữ cái đầu với màu ổn định theo tên + huy hiệu nền tảng ở góc.
/// Ảnh thật qua provider của tầng tích hợp, URL https hoặc file local; thiếu ảnh thì chữ cái.
public struct SGConversationAvatar: View {
    public let title: String
    public let platform: SGPlatform
    public var size: CGFloat = 56
    public var avatarCacheKey: String?
    public var imageProvider: ((String) -> UIImage?)?

    public init(title: String, platform: SGPlatform, size: CGFloat = 56, avatarCacheKey: String? = nil, imageProvider: ((String) -> UIImage?)? = nil) {
        self.title = title
        self.platform = platform
        self.size = size
        self.avatarCacheKey = avatarCacheKey
        self.imageProvider = imageProvider
    }

    private var resolvedImage: UIImage? {
        guard let key = avatarCacheKey, !key.isEmpty else { return nil }
        if let image = imageProvider?(key) { return image }
        if key.hasPrefix("/") { return UIImage(contentsOfFile: key) }
        return nil
    }
    private var remoteURL: URL? {
        // Tầng app đã cấp provider cache có trần dung lượng thì không
        // tải thẳng bằng AsyncImage/URLCache không trần nữa: ảnh trượt
        // cache hiện chữ cái đầu, provider tải nền và cất vào cache.
        guard imageProvider == nil,
              let key = avatarCacheKey, let url = URL(string: key), url.scheme == "https" else { return nil }
        return url
    }

    public var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let image = resolvedImage {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if let url = remoteURL {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            Circle().fill(Self.color(for: title))
                                .overlay(Text(Self.initials(title)).font(.system(size: size * 0.36, weight: .semibold)).foregroundColor(.white))
                        }
                    }
                } else {
                    Circle().fill(Self.color(for: title))
                        .overlay(Text(Self.initials(title)).font(.system(size: size * 0.36, weight: .semibold)).foregroundColor(.white))
                }
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            SGPlatformBadge(platform: platform)
                .offset(x: 2, y: 2)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    static func initials(_ title: String) -> String {
        let words = title.split(separator: " ").filter { !$0.isEmpty }
        guard let first = words.first?.first else { return "?" }
        if words.count > 1, let last = words.last?.first {
            return "\(first)\(last)".uppercased()
        }
        return "\(first)".uppercased()
    }

    static func color(for title: String) -> Color {
        let palette: [Color] = [.blue, .purple, .orange, .green, .pink, .teal, .indigo, .red]
        let hash = title.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return palette[abs(hash) % palette.count]
    }
}

/// Huy hiệu nền tảng: biểu tượng/chữ cái trên nền màu hãng, viền nền hệ thống
/// để tách khỏi avatar ở cả sáng/tối. Không dùng logo ảnh sao chép.
public struct SGPlatformBadge: View {
    public let platform: SGPlatform

    public init(platform: SGPlatform) {
        self.platform = platform
    }

    public var body: some View {
        ZStack {
            Circle().fill(Self.color(platform))
            if platform == .telegram {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(.white)
                    .offset(x: -0.5, y: 0.5)
            } else {
                Text(Self.letter(platform))
                    .font(.system(size: 10, weight: .heavy))
                    .foregroundColor(.white)
            }
        }
        .frame(width: 20, height: 20)
        .overlay(Circle().stroke(Color(UIColor.systemBackground), lineWidth: 2))
    }

    static func letter(_ platform: SGPlatform) -> String {
        switch platform {
        case .telegram: return "T"
        case .zalo: return "Z"
        case .facebookPage, .facebookPersonal: return "f"
        }
    }

    static func color(_ platform: SGPlatform) -> Color {
        switch platform {
        case .telegram: return Color(red: 0.16, green: 0.65, blue: 0.92)
        case .zalo: return Color(red: 0, green: 0.42, blue: 1)
        case .facebookPage, .facebookPersonal: return Color(red: 0.09, green: 0.47, blue: 0.95)
        }
    }

    static func name(_ platform: SGPlatform) -> String {
        switch platform {
        case .telegram: return "Telegram"
        case .zalo: return "Zalo"
        case .facebookPage: return "Facebook Fanpage"
        case .facebookPersonal: return "Facebook"
        }
    }
}

public struct SGInboxEmptyState: View {
    public let filter: SGInboxPlatformFilter
    public var isSearching: Bool = false

    public init(filter: SGInboxPlatformFilter, isSearching: Bool = false) {
        self.filter = filter
        self.isSearching = isSearching
    }

    public var body: some View {
        VStack(spacing: 10) {
            Image(systemName: isSearching ? "magnifyingglass" : "bubble.left.and.bubble.right")
                .font(.largeTitle)
                .foregroundColor(.secondary)
            Text(isSearching ? "Không tìm thấy hội thoại" : "Chưa có hội thoại \(filter == .all ? "" : filter.title)")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(isSearching
                 ? "Thử từ khoá khác hoặc xoá bộ lọc."
                 : "Kết nối tài khoản trong Cài đặt → Business Suite, hội thoại mới sẽ hiện tại đây.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .accessibilityElement(children: .combine)
    }
}
