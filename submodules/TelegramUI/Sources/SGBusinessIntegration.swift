// MARK: Swiftgram Muse — gắn Business Suite vào TelegramUI thật.
// Công thức + bằng chứng API: docs/swiftgram-muse/20-telegramui-attachment.md
//
// Nguyên tắc không phá gốc:
// - Giữ nguyên ChatListController trong mảng tab (identity, tìm kiếm,
//   stories, soạn tin, chuyển nick đều qua controller gốc).
// - Hàng lọc là lớp phủ mỏng; danh sách chung chỉ đè lên khi adapter
//   quyết định .unifiedSummary, lọc Telegram/Tất cả chưa có nick ngoài
//   vẫn là danh sách gốc.
// - Không chèn peer giả vào Postbox. Định danh Telegram:
//   localAccountID = String(account.id.int64), peerID = peer.id.toInt64().

import Foundation
import UIKit
import SwiftUI
import Display
import SwiftSignalKit
import TelegramCore
import AccountContext
import SGBusinessCore
import SGBusinessApp
import SGBusinessUI
import SGUnifiedInbox

/// Sender Telegram thật: bọc `enqueueMessages(account:peerId:messages:)`
/// của engine gốc (chữ ký xác minh ở AppDelegate trả lời nhanh thông báo
/// trên nhánh swiftgram-muse). `enqueued` chỉ nghĩa là Postbox/engine đã
/// nhận vào hàng đợi gửi của Telegram, chưa khẳng định máy chủ đã nhận.
final class SGTelegramNativeSender: SGTelegramMessageSender, @unchecked Sendable {
    private let lock = NSLock()
    private var accounts: [String: Account] = [:]
    private var disposable: Disposable?

    init(context: AccountContext) {
        // Giữ bản đồ nick đang đăng nhập theo String(account.id.int64);
        // nick đăng xuất tự biến mất khỏi bản đồ ở lần phát kế tiếp.
        self.disposable = (context.sharedContext.activeAccountContexts
            |> deliverOnMainQueue).start(next: { [weak self] primary, accounts, _ in
            guard let self else { return }
            var map: [String: Account] = [:]
            for (_, accountContext, _) in accounts {
                map[String(accountContext.account.id.int64)] = accountContext.account
            }
            if let primary {
                map[String(primary.account.id.int64)] = primary.account
            }
            self.lock.lock()
            self.accounts = map
            self.lock.unlock()
        })
    }

    deinit {
        self.disposable?.dispose()
    }

    func account(for accountID: String) -> Account? {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.accounts[accountID]
    }

    func sendTelegramText(
        accountID: String,
        peerID: Int64,
        text: String,
        idempotencyKey: String
    ) async -> SGTelegramSendOutcome {
        guard peerID != 0,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .permanentFailure(reason: "invalid-peer-or-text")
        }
        guard let account = self.account(for: accountID) else {
            // Nick chưa sẵn sàng/đã đăng xuất: chắc chắn chưa vào engine.
            return .transientFailure(reason: "account-not-ready")
        }
        let signal = enqueueMessages(
            account: account,
            peerId: PeerId(peerID),
            messages: [EnqueueMessage.message(
                text: text,
                attributes: [],
                inlineStickers: [:],
                mediaReference: nil,
                threadId: nil,
                replyToMessageId: nil,
                replyToStoryId: nil,
                localGroupingKey: nil,
                correlationId: nil,
                bubbleUpEmojiOrStickersets: [])])
        // Giữ Disposable tới khi signal phát/completed; quá hạn thì
        // ambiguous (engine có thể đã nhận) — không tự gửi lại.
        return await withCheckedContinuation { continuation in
            let gate = NSLock()
            var finished = false
            var disposable: Disposable?
            func finish(_ outcome: SGTelegramSendOutcome) {
                gate.lock()
                if finished {
                    gate.unlock()
                    return
                }
                finished = true
                gate.unlock()
                disposable?.dispose()
                continuation.resume(returning: outcome)
            }
            disposable = (signal |> deliverOnMainQueue).start(next: { messageIds in
                if let messageId = messageIds.first ?? nil {
                    finish(.enqueued(messageID: "\(messageId.peerId.toInt64()):\(messageId.id)"))
                } else {
                    finish(.ambiguous(reason: "enqueue-returned-no-message-id"))
                }
            }, completed: {
                finish(.ambiguous(reason: "enqueue-completed-without-message-id"))
            })
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
                finish(.ambiguous(reason: "enqueue-timeout"))
            }
        }
    }
}

/// Trạng thái render của lớp phủ tab Chat (hàng lọc + danh sách chung).
final class SGChatTabOverlayModel: ObservableObject {
    @Published var state: SGChatTabAttachmentState = SGBusinessApp.shared.chatTabState()
    @Published var items: [SGConversationSummary] = []
    @Published var searchText: String = ""
    var onSelectFilter: ((SGInboxPlatformFilter) -> Void)?
    var onSelectItem: ((SGConversationSummary) -> Void)?
    var onSearchChanged: ((String) -> Void)?
}

private struct SGChatTabOverlayView: View {
    @ObservedObject var model: SGChatTabOverlayModel

    var body: some View {
        if model.state.content == .unifiedSummary {
            VStack(spacing: 0) {
                SGInboxFilterBar(chips: model.state.chips) { filter in
                    model.onSelectFilter?(filter)
                }
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)
                    TextField("Tìm hội thoại", text: Binding(
                        get: { model.searchText },
                        set: { model.searchText = $0; model.onSearchChanged?($0) }))
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(Color.secondary.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                Divider()
                if model.items.isEmpty {
                    SGInboxEmptyState(
                        filter: model.state.selectedFilter,
                        isSearching: !model.searchText.isEmpty)
                    Spacer()
                } else {
                    List {
                        ForEach(model.items, id: \.key.description) { item in
                            Button {
                                model.onSelectItem?(item)
                            } label: {
                                SGConversationRow(item: item)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .background(Color(.systemBackground))
        } else {
            // Danh sách gốc: chỉ hàng lọc nổi ở đáy, không che tiêu đề/
            // tìm kiếm/stories ở đỉnh và không đổi layout của ChatListUI.
            VStack {
                Spacer()
                SGInboxFilterBar(chips: model.state.chips) { filter in
                    model.onSelectFilter?(filter)
                }
                .background(.ultraThinMaterial)
                .clipShape(Capsule())
                .shadow(color: Color.black.opacity(0.15), radius: 8, y: 2)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
        }
    }
}

/// Chủ sở hữu lớp gắn Business vào một root controller (một nick active).
/// Root giữ mạnh đối tượng này; huỷ root thì sender được huỷ đăng ký.
final class SGBusinessIntegration {
    private let context: AccountContext
    private weak var chatListController: ChatListController?
    private let sender: SGTelegramNativeSender
    private let model = SGChatTabOverlayModel()
    private var hostingController: UIHostingController<SGChatTabOverlayView>?
    private var refreshTimer: Timer?
    private var syncDisposable: Disposable?
    /// Badge gốc lần đọc gần nhất (số nguyên parse được); badge gốc dạng
    /// rút gọn ("1K") parse không được thì giữ nil để adapter dùng store.
    private var lastNativeBadge: Int?
    private var lastAppliedBadge: String?
    private var hasAppliedBadge = false
    private var overlayTopConstraint: NSLayoutConstraint?
    private var overlayHeightConstraint: NSLayoutConstraint?

    init(context: AccountContext, chatListController: ChatListController) {
        self.context = context
        self.chatListController = chatListController
        self.sender = SGTelegramNativeSender(context: context)

        SGBusinessApp.shared.telegramAccountSwitched(
            to: String(context.account.id.int64))
        SGBusinessApp.shared.registerTelegramSender(self.sender)
        self.syncOwnAccountAndContacts()
        self.attachOverlay(to: chatListController)
        self.refresh()

        // Badge gốc do ChatListUI tự ghi (badgeDisposable trong
        // ChatListControllerImpl) nên lớp phủ không ghi một lần rồi thôi:
        // nhịp 1 giây đọc lại badge gốc, cộng chưa đọc ngoài Telegram
        // qua adapter (không cộng trùng) và làm mới chip/danh sách.
        // Chỉ ghi khi giá trị đổi để không đánh nhau với luồng gốc.
        self.refreshTimer = Timer.scheduledTimer(
            withTimeInterval: 1.0, repeats: true
        ) { [weak self] _ in
            self?.refresh()
        }
    }

    deinit {
        self.refreshTimer?.invalidate()
        self.syncDisposable?.dispose()
        SGBusinessApp.shared.registerTelegramSender(nil)
    }

    // MARK: - Lớp phủ tab Chat

    private func attachOverlay(to chatListController: ChatListController) {
        self.model.onSelectFilter = { [weak self] filter in
            guard let self else { return }
            _ = SGBusinessApp.shared.selectChatTabFilter(filter)
            self.refresh()
        }
        self.model.onSearchChanged = { [weak self] text in
            guard let self else { return }
            _ = SGBusinessApp.shared.setChatTabSearchText(text)
            self.refresh()
        }
        self.model.onSelectItem = { [weak self] item in
            self?.open(item)
        }
        let hosting = UIHostingController(
            rootView: SGChatTabOverlayView(model: self.model))
        hosting.view.backgroundColor = .clear
        chatListController.addChild(hosting)
        chatListController.view.addSubview(hosting.view)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        // Mặc định (danh sách gốc) lớp phủ chỉ cao bằng hàng lọc ở đáy
        // nên không chặn chạm/cuộn của danh sách gốc; khi hiện danh
        // sách chung mới mở full vùng an toàn (đổi constraint ở refresh).
        let topConstraint = hosting.view.topAnchor.constraint(
            equalTo: chatListController.view.safeAreaLayoutGuide.topAnchor)
        let heightConstraint = hosting.view.heightAnchor.constraint(
            equalToConstant: 76)
        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(
                equalTo: chatListController.view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(
                equalTo: chatListController.view.trailingAnchor),
            hosting.view.bottomAnchor.constraint(
                equalTo: chatListController.view.safeAreaLayoutGuide.bottomAnchor),
            heightConstraint
        ])
        self.overlayTopConstraint = topConstraint
        self.overlayHeightConstraint = heightConstraint
        hosting.didMove(toParent: chatListController)
        self.hostingController = hosting
    }

    private func refresh() {
        guard let chatListController = self.chatListController else { return }
        // Đọc badge gốc trước khi ghi đè: nếu giá trị hiện tại không phải
        // giá trị lớp phủ vừa ghi thì đó là badge Telegram gốc mới.
        let currentBadge = chatListController.tabBarItem.badgeValue
        if !self.hasAppliedBadge || currentBadge != self.lastAppliedBadge {
            self.lastNativeBadge = currentBadge.flatMap { Int($0) }
            _ = SGBusinessApp.shared.setChatTabNativeTelegramBadge(
                self.lastNativeBadge)
        }
        let state = SGBusinessApp.shared.chatTabState()
        if state.tabBadgeValue != currentBadge {
            chatListController.tabBarItem.badgeValue = state.tabBadgeValue
        }
        self.lastAppliedBadge = state.tabBadgeValue
        self.hasAppliedBadge = true

        let unified = state.content == .unifiedSummary
        if unified {
            self.overlayHeightConstraint?.isActive = false
            self.overlayTopConstraint?.isActive = true
        } else {
            self.overlayTopConstraint?.isActive = false
            self.overlayHeightConstraint?.isActive = true
        }
        if self.model.state != state {
            self.model.state = state
        }
        if unified {
            let page = SGBusinessApp.shared.chatTabPage(offset: 0, limit: 100)
            if self.model.items != page.items {
                self.model.items = page.items
            }
        } else if !self.model.items.isEmpty {
            self.model.items = []
        }
    }

    private func open(_ item: SGConversationSummary) {
        guard let route = SGBusinessApp.shared.chatTabRoute(for: item) else {
            self.refresh()
            return
        }
        switch route {
        case let .telegram(accountID, peerID):
            // Mở chat gốc đúng nick/peer; navigateToChat tự chuyển nick
            // khi cần (cùng đường OpenUrl localpeer của gốc).
            guard let rawAccountID = Int64(accountID) else { return }
            self.context.sharedContext.navigateToChat(
                accountId: AccountRecordId(rawValue: rawAccountID),
                peerId: PeerId(peerID),
                messageId: nil)
        case .zalo, .facebookPage, .facebookPersonal:
            // Hội thoại ngoài Telegram mở trong Business Suite (module
            // riêng), không giả lập peer Telegram.
            let controller = sgBusinessSuiteController(
                data: SGBusinessApp.shared.homeData(),
                actions: SGBusinessApp.shared.uiActions(),
                presentationData: self.context.sharedContext
                    .currentPresentationData.with { $0 })
            self.chatListController?.push(controller)
        }
    }

    // MARK: - Đồng bộ nick + danh bạ Telegram vào CRM

    private func syncOwnAccountAndContacts() {
        let context = self.context
        let accountPeerId = context.account.peerId
        let accountID = String(context.account.id.int64)
        self.syncDisposable = (combineLatest(
            context.engine.data.get(
                TelegramEngine.EngineData.Item.Peer.Peer(id: accountPeerId)),
            context.engine.data.get(
                TelegramEngine.EngineData.Item.Contacts.List(
                    includePresences: false))
        ) |> take(1) |> deliverOnMainQueue).start(
            next: { ownPeer, contactList in
                var ownName = "Telegram"
                if let ownPeer, case let .user(user) = ownPeer {
                    ownName = [user.firstName, user.lastName]
                        .compactMap { $0 }.joined(separator: " ")
                }
                let contacts: [SGTelegramContactSnapshot] =
                    contactList.peers.compactMap { peer in
                        guard case let .user(user) = peer else { return nil }
                        let name = [user.firstName, user.lastName]
                            .compactMap { $0 }.joined(separator: " ")
                        return SGTelegramContactSnapshot(
                            peerID: user.id.toInt64(),
                            displayName: name,
                            phone: user.phone,
                            username: user.username)
                    }
                SGBusinessApp.shared.syncTelegramAccount(
                    accountID: accountID,
                    displayName: ownName,
                    contacts: contacts)
            })
    }
}
