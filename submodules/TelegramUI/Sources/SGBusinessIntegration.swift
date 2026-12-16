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
// ChatListFilterPredicate là type của Postbox (Postbox/Sources/
// ChatListView.swift), TelegramCore không typealias/re-export nên
// thiếu import này là "not in scope" (Codemagic 16/12/2026). File đã
// khai trong submodules/Postbox/AllowedImporters.txt cho cổng
// PostboxImportCheck; dep //submodules/Postbox:Postbox đã có trong
// BUILD overlay và package_group clients của Postbox gồm TelegramUI.
import Postbox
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
            peerId: type(of: account.peerId).init(peerID),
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

/// Engine nhóm Telegram thật: bọc API `context.engine.peers` đã xác
/// minh trên nhánh đích `swiftgram-muse` (doc 23). Chỉ đọc khi quét
/// (link mời chỉ xem trước, không tham gia), mời đúng một người/lượt
/// để runner giãn cách/dừng được. Flood-wait/từ chối rõ ràng ->
/// `.rejected` (runner dừng), timeout -> `.ambiguous` (không mời lại).
final class SGTelegramNativeGroupEngine: SGTelegramGroupEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var contexts: [String: AccountContext] = [:]
    private var disposable: Disposable?

    init(context: AccountContext) {
        // Cùng bản đồ nick với sender: nick đăng xuất tự biến mất.
        self.disposable = (context.sharedContext.activeAccountContexts
            |> deliverOnMainQueue).start(next: { [weak self] primary, accounts, _ in
            guard let self else { return }
            var map: [String: AccountContext] = [:]
            for (_, accountContext, _) in accounts {
                map[String(accountContext.account.id.int64)] = accountContext
            }
            if let primary {
                map[String(primary.account.id.int64)] = primary
            }
            self.lock.lock()
            self.contexts = map
            self.lock.unlock()
        })
    }

    deinit {
        self.disposable?.dispose()
    }

    private func context(for accountID: String) throws -> AccountContext {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard let context = self.contexts[accountID] else {
            // Nick chưa sẵn sàng/đã đăng xuất: chắc chắn chưa chạy gì.
            throw SGGroupTransportError.notConnected
        }
        return context
    }

    // MARK: - Cầu nối Signal -> async

    /// Chờ giá trị đầu tiên của signal; quá hạn -> `.ambiguous`.
    /// `completedResult` dùng cho signal mời (engine có thể chỉ
    /// completed mà không phát giá trị, completed = đã xác nhận).
    private func awaitFirst<T>(
        _ signal: Signal<T, SGGroupTransportError>,
        timeout: TimeInterval = 30,
        completedResult: Result<T, SGGroupTransportError>? = nil
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let gate = NSLock()
            var finished = false
            var disposable: Disposable?
            func finish(_ result: Result<T, SGGroupTransportError>) {
                gate.lock()
                if finished {
                    gate.unlock()
                    return
                }
                finished = true
                gate.unlock()
                disposable?.dispose()
                continuation.resume(with: result)
            }
            disposable = (signal |> deliverOnMainQueue).start(
                next: { value in finish(.success(value)) },
                error: { error in finish(.failure(error)) },
                completed: {
                    finish(completedResult
                        ?? .failure(.ambiguous("engine-completed-without-value")))
                })
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                finish(.failure(.ambiguous("engine-timeout")))
            }
        }
    }

    /// Nâng `Signal<T, NoError>` lên kênh lỗi `SGGroupTransportError`.
    /// Không dùng `mapError`: `NoError` là enum rỗng (không có giá trị
    /// nào) nên thân closure mapError không bao giờ chạy được, Swift
    /// cảnh báo "will never be executed" và warnings-as-errors biến
    /// thành lỗi biên dịch (Codemagic 16/12/2026, dòng 215). Chỉ
    /// chuyển tiếp next/completed qua `Signal { subscriber in ... }`
    /// + `putNext`/`putCompletion` (API SwiftSignalKit đã dùng trong
    /// AppDelegate.swift của overlay này); kênh lỗi không có đường
    /// phát nào vì signal gốc không thể lỗi theo kiểu.
    private func noError<T>(
        _ signal: Signal<T, NoError>
    ) -> Signal<T, SGGroupTransportError> {
        Signal { subscriber in
            signal.start(
                next: { subscriber.putNext($0) },
                completed: { subscriber.putCompletion() })
        }
    }

    private func peer(
        context: AccountContext, peerID: Int64
    ) async throws -> EnginePeer? {
        try await self.awaitFirst(self.noError(context.engine.data.get(
            TelegramEngine.EngineData.Item.Peer.Peer(id: type(of: context.account.peerId).init(peerID)))))
    }

    // MARK: - Phân loại peer

    private static func isGroupPeer(_ peer: EnginePeer) -> Bool {
        switch peer {
        case .legacyGroup:
            return true
        case let .channel(channel):
            if case .group = channel.info { return true }
            return false
        case .user, .community, .secretChat:
            return false
        }
    }

    private static func isJoinedGroupPeer(_ peer: Any) -> Bool {
        if let group = peer as? TelegramGroup {
            return group.membership == .Member
        }
        if let channel = peer as? TelegramChannel,
           case .group = channel.info {
            return channel.participationStatus == .member
        }
        return false
    }

    private static func groupSnapshot(
        _ peer: EnginePeer, totalMember: Int?, hasMoreMember: Bool
    ) -> SGTelegramGroupSnapshot {
        SGTelegramGroupSnapshot(
            peerID: peer.id.toInt64(),
            name: peer.debugDisplayTitle,
            totalMember: totalMember,
            hasMoreMember: hasMoreMember)
    }

    private static func memberSnapshots(
        _ peers: [EnginePeer], limit: Int
    ) -> [SGTelegramGroupMemberSnapshot] {
        var seen = Set<Int64>()
        var result: [SGTelegramGroupMemberSnapshot] = []
        for peer in peers {
            guard case .user = peer else { continue }
            let peerID = peer.id.toInt64()
            guard peerID != 0, seen.insert(peerID).inserted else { continue }
            result.append(SGTelegramGroupMemberSnapshot(
                peerID: peerID, displayName: peer.debugDisplayTitle))
            if result.count >= limit { break }
        }
        return result
    }

    // MARK: - SGTelegramGroupEngine

    func joinedGroups(accountID: String, limit: Int) async throws
        -> [SGTelegramGroupSnapshot] {
        let context = try self.context(for: accountID)
        // Chỉ danh sách chat gốc (root): nhóm đã lưu trữ (archive)
        // không hiện ở đây, ghi rõ ở doc 23 thay vì hứa đủ.
        let predicate = ChatListFilterPredicate(
            includePeerIds: [],
            excludePeerIds: [],
            pinnedPeerIds: [],
            messageTagSummary: nil,
            includeAdditionalPeerGroupIds: [],
            include: { peer, _, _, _, _ in
                SGTelegramNativeGroupEngine.isJoinedGroupPeer(peer)
            })
        let peers = try await self.awaitFirst(self.noError(
            context.engine.peers.getChatListPeers(filterPredicate: predicate)))
        return peers.prefix(max(0, limit)).map { peer in
            let total: Int?
            if case let .legacyGroup(group) = peer {
                total = group.participantCount
            } else {
                total = nil
            }
            return Self.groupSnapshot(peer, totalMember: total, hasMoreMember: false)
        }
    }

    func groupMembers(accountID: String, peerID: Int64, limit: Int)
        async throws -> SGTelegramGroupScanSnapshot {
        let context = try self.context(for: accountID)
        guard let peer = try await self.peer(context: context, peerID: peerID)
        else {
            throw SGGroupTransportError.rejected("telegram-group-not-found")
        }
        return try await self.groupMembers(
            context: context, peer: peer, limit: limit)
    }

    private func groupMembers(
        context: AccountContext, peer: EnginePeer, limit: Int
    ) async throws -> SGTelegramGroupScanSnapshot {
        let cap = max(0, limit)
        switch peer {
        case let .legacyGroup(group):
            // Nhóm thường: engine chỉ có thành viên đã cache
            // (searchGroupMembers query rỗng), chưa cache thì rỗng.
            let peers = try await self.awaitFirst(self.noError(
                context.engine.peers.searchGroupMembers(
                    peerId: peer.id, query: "")))
            let members = Self.memberSnapshots(peers, limit: cap)
            return SGTelegramGroupScanSnapshot(
                group: Self.groupSnapshot(
                    peer, totalMember: group.participantCount,
                    hasMoreMember: members.count < group.participantCount),
                members: members)
        case let .channel(channel):
            guard case .group = channel.info else {
                throw SGGroupTransportError.rejected("telegram-not-a-group")
            }
            var collected: [EnginePeer] = []
            var seen = Set<Int64>()
            var offset: Int32 = 0
            var hasMore = false
            while collected.count < cap {
                let pageLimit = Int32(min(64, cap - collected.count))
                let page = try await self.awaitFirst(self.noError(
                    context.engine.peers.channelMembers(
                        peerId: peer.id, category: .recent(.all),
                        offset: offset, limit: pageLimit, hash: 0)))
                guard let page else {
                    // nil = engine không cho xem thành viên (quyền
                    // riêng tư/kênh broadcast không phải admin...).
                    if collected.isEmpty {
                        throw SGGroupTransportError.rejected(
                            "telegram-members-unavailable")
                    }
                    hasMore = true
                    break
                }
                for participant in page
                where seen.insert(participant.peer.id.toInt64()).inserted {
                    collected.append(participant.peer)
                }
                offset += Int32(page.count)
                if page.count < Int(pageLimit) { break }
                if collected.count >= cap { hasMore = true }
            }
            let members = Self.memberSnapshots(collected, limit: cap)
            // Tổng số thành viên từ cache; không có thì để nil,
            // không suy diễn từ số đã quét.
            let total = try? await self.awaitFirst(self.noError(
                context.engine.data.get(
                    TelegramEngine.EngineData.Item.Peer.ParticipantCount(
                        id: peer.id))))
            return SGTelegramGroupScanSnapshot(
                group: Self.groupSnapshot(
                    peer, totalMember: total ?? nil,
                    hasMoreMember: hasMore
                        || (total.flatMap { $0 } ?? 0) > members.count),
                members: members)
        case .user, .community, .secretChat:
            throw SGGroupTransportError.rejected("telegram-not-a-group")
        }
    }

    func groupByLink(accountID: String, link: SGTelegramGroupLink,
                     limit: Int) async throws -> SGTelegramGroupScanSnapshot {
        let context = try self.context(for: accountID)
        switch link {
        case let .username(name):
            let peer = try await self.resolvePeer(
                context: context, username: name)
            guard let peer else {
                throw SGGroupTransportError.rejected("telegram-group-not-found")
            }
            guard Self.isGroupPeer(peer) else {
                throw SGGroupTransportError.rejected("telegram-not-a-group")
            }
            return try await self.groupMembers(
                context: context, peer: peer, limit: limit)
        case let .inviteHash(hash):
            // Chỉ xem trước thông tin link mời, không tham gia nhóm.
            let state = try await self.awaitFirst(
                context.engine.peers.joinLinkInformation(hash)
                    |> mapError { (error: JoinLinkInfoError)
                        -> SGGroupTransportError in
                        switch error {
                        case .flood:
                            return .rejected("flood-wait")
                        case .generic:
                            return .ambiguous("join-link-info-failed")
                        }
                    })
            switch state {
            case .invalidHash:
                throw SGGroupTransportError.rejected("invalid-invite-link")
            case let .invite(info):
                guard !info.flags.isBroadcast else {
                    throw SGGroupTransportError.rejected("telegram-not-a-group")
                }
                let members = Self.memberSnapshots(
                    info.participants ?? [], limit: max(0, limit))
                let total = Int(info.participantsCount)
                return SGTelegramGroupScanSnapshot(
                    group: SGTelegramGroupSnapshot(
                        // Chưa tham gia nên không có peerID thật.
                        peerID: 0, name: info.title, totalMember: total,
                        hasMoreMember: total > members.count),
                    members: members)
            case let .alreadyJoined(peer), let .peek(peer, _):
                guard Self.isGroupPeer(peer) else {
                    throw SGGroupTransportError.rejected("telegram-not-a-group")
                }
                return try await self.groupMembers(
                    context: context, peer: peer, limit: limit)
            }
        }
    }

    /// resolvePeerByName phát `.progress` trước `.result`: chờ đúng
    /// kết quả cuối, quá hạn -> `.ambiguous`.
    private func resolvePeer(
        context: AccountContext, username: String
    ) async throws -> EnginePeer? {
        try await withCheckedThrowingContinuation { continuation in
            let gate = NSLock()
            var finished = false
            var disposable: Disposable?
            func finish(
                _ result: Result<EnginePeer?, SGGroupTransportError>
            ) {
                gate.lock()
                if finished {
                    gate.unlock()
                    return
                }
                finished = true
                gate.unlock()
                disposable?.dispose()
                continuation.resume(with: result)
            }
            disposable = (context.engine.peers.resolvePeerByName(
                name: username, referrer: nil) |> deliverOnMainQueue)
                .start(next: { result in
                    switch result {
                    case .progress:
                        break
                    case let .result(peer):
                        finish(.success(peer))
                    }
                }, completed: {
                    finish(.failure(.ambiguous("resolve-completed-without-result")))
                })
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
                finish(.failure(.ambiguous("resolve-timeout")))
            }
        }
    }

    func invite(accountID: String, targetPeerID: Int64,
                memberPeerID: Int64) async throws {
        let context = try self.context(for: accountID)
        guard let target = try await self.peer(
            context: context, peerID: targetPeerID) else {
            throw SGGroupTransportError.rejected("telegram-group-not-found")
        }
        switch target {
        case .legacyGroup:
            _ = try await self.awaitFirst(
                context.engine.peers.addGroupMember(
                    peerId: target.id, memberId: type(of: target.id).init(memberPeerID))
                    |> mapError { (error: AddGroupMemberError)
                        -> SGGroupTransportError in
                        switch error {
                        case .groupFull:
                            return .rejected("group-full")
                        case .privacy, .notMutualContact:
                            return .rejected("privacy-restricted")
                        case .tooManyChannels:
                            return .rejected("too-many-channels")
                        case .generic:
                            return .rejected("invite-rejected")
                        }
                    },
                completedResult: .success(()))
        case let .channel(channel):
            guard case .group = channel.info else {
                throw SGGroupTransportError.rejected("telegram-not-a-group")
            }
            _ = try await self.awaitFirst(
                context.engine.peers.addChannelMember(
                    peerId: target.id, memberId: type(of: target.id).init(memberPeerID))
                    |> map { _ in () }
                    |> mapError { (error: AddChannelMemberError)
                        -> SGGroupTransportError in
                        switch error {
                        case .restricted, .notMutualContact:
                            return .rejected("privacy-restricted")
                        case .limitExceeded:
                            return .rejected("invite-limit-exceeded")
                        case .tooMuchJoined:
                            return .rejected("too-many-channels")
                        case .kicked:
                            return .rejected("member-kicked")
                        case .bot, .botDoesntSupportGroups, .tooMuchBots:
                            return .rejected("bot-not-allowed")
                        case .generic:
                            return .rejected("invite-rejected")
                        }
                    },
                completedResult: .success(()))
        case .user, .community, .secretChat:
            throw SGGroupTransportError.rejected("telegram-not-a-group")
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
                        ForEach(model.items, id: \.key) { item in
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

/// Listener tin Telegram mới cho automation, mọi nick đang đăng nhập.
///
/// Nguồn: diff đỉnh chat list root + lưu trữ qua API gốc
/// `subscribeChatListData(context:location:)` (initial count 100;
/// tin mới luôn đẩy hội thoại lên đỉnh nên cửa sổ 100 không mất tin).
/// Không dùng `stateManager.notificationMessages`: đường đó loại
/// hội thoại đã tắt thông báo (`messagesForNotification` trả rỗng
/// khi notify tắt) và không phát tin gửi tay, nên khách mute không
/// được trả lời và manual takeover không ghi được.
///
/// Mỗi nick một `SGTelegramInboundGate`: lần phát đầu của root/lưu
/// trữ chỉ baseline (không replay lịch sử khi mở app/đổi nick), sau
/// đó chỉ tin chữ thuần mới qua, dedupe/watermark chống phát lại,
/// cặp echo local->cloud gộp một lần. Ứng viên đi vào
/// `SGBusinessApp.handleTelegramInbound` -> AutomationExecutor
/// (nhóm chặn AI, tin chính nick phân biệt echo/takeover).
/// Chỉ đọc Postbox/engine, không ghi, không chèn peer giả.
final class SGTelegramInboundListener {
    private let context: AccountContext
    private var accountsDisposable: Disposable?

    private final class AccountSubscription {
        var disposables: [Disposable] = []
        var gate = SGTelegramInboundGate()
    }

    /// Chỉ chạm trên main queue (mọi signal đều deliverOnMainQueue).
    private var subscriptions: [String: AccountSubscription] = [:]

    init(context: AccountContext) {
        self.context = context
        self.accountsDisposable = (context.sharedContext
            .activeAccountContexts
            |> deliverOnMainQueue).start(next: { [weak self] primary, accounts, _ in
                guard let self else { return }
                var contexts: [String: AccountContext] = [:]
                for (_, accountContext, _) in accounts {
                    contexts[String(accountContext.account.id.int64)] =
                        accountContext
                }
                if let primary {
                    contexts[String(primary.account.id.int64)] = primary
                }
                self.reconcile(contexts)
            })
    }

    deinit {
        self.accountsDisposable?.dispose()
        for subscription in self.subscriptions.values {
            subscription.disposables.forEach { $0.dispose() }
        }
    }

    /// Nick mới đăng nhập: gắn listener + baseline riêng. Nick đăng
    /// xuất: huỷ subscription ngay, không nghe nick đã rời máy.
    private func reconcile(_ contexts: [String: AccountContext]) {
        for accountID in Array(self.subscriptions.keys)
        where contexts[accountID] == nil {
            self.subscriptions[accountID]?.disposables
                .forEach { $0.dispose() }
            self.subscriptions[accountID] = nil
        }
        for (accountID, accountContext) in contexts
        where self.subscriptions[accountID] == nil {
            let subscription = AccountSubscription()
            self.subscriptions[accountID] = subscription
            subscription.disposables = [
                self.subscribe(
                    accountID: accountID,
                    accountContext: accountContext,
                    source: .root),
                self.subscribe(
                    accountID: accountID,
                    accountContext: accountContext,
                    source: .archive),
            ]
        }
    }

    private func subscribe(
        accountID: String,
        accountContext: AccountContext,
        source: SGTelegramChatListSource
    ) -> Disposable {
        let groupId: EngineChatList.Group =
            source == .root ? .root : .archive
        return (self.context.sharedContext.subscribeChatListData(
            context: accountContext,
            location: .chatList(groupId: groupId))
            |> distinctUntilChanged
            |> deliverOnMainQueue).start(next: { [weak self] chatList in
                guard let self,
                      let subscription = self.subscriptions[accountID]
                else { return }
                let snapshots = chatList.items.flatMap { item in
                    Self.messageSnapshots(
                        from: item,
                        accountID: accountID,
                        accountPeerId: accountContext.account.peerId.toInt64())
                }
                let candidates = subscription.gate.process(
                    source: source,
                    snapshots: snapshots,
                    isLoading: chatList.isLoading,
                    now: Date())
                if !candidates.isEmpty {
                    SGBusinessApp.shared.handleTelegramInbound(candidates)
                }
            })
    }

    /// Map tin đỉnh của một dòng chat list sang snapshot trung lập.
    /// Dòng topic forum (id `.forum`) bỏ qua; secret chat vẫn map kèm
    /// cờ để cổng lọc bỏ (không lưu nội dung chat bí mật vào Business).
    private static func messageSnapshots(
        from item: EngineChatList.Item,
        accountID: String,
        accountPeerId: Int64
    ) -> [SGTelegramMessageSnapshot] {
        guard case let .chatList(peerId) = item.id else { return [] }
        let peer = item.renderedPeer.chatMainPeer

        let kind: SGConversationKind
        var isMonoforum = false
        switch peer {
        case .legacyGroup, .community:
            kind = .group
        case let .channel(channel):
            isMonoforum = channel.flags.contains(.isMonoforum)
            if case .broadcast = channel.info {
                kind = .channel
            } else {
                kind = .group
            }
        case .user, .secretChat, nil:
            kind = .direct
        }

        let title = Self.displayName(peer)
        var unread = Int(item.readCounters?.count ?? 0)
        if item.readCounters?.markedUnread == true {
            unread = max(unread, 1)
        }
        let isMuted = item.isMuted || (item.readCounters?.isMuted ?? false)
        let isSecretChat = peerId.namespace == Namespaces.Peer.SecretChat

        return item.messages.map { message in
            let author = message.author
            let authorIsBot: Bool
            if let author, case let .user(user) = author {
                authorIsBot = user.botInfo != nil
            } else {
                authorIsBot = false
            }
            return SGTelegramMessageSnapshot(
                accountID: accountID,
                peerID: peerId.toInt64(),
                kind: kind,
                title: title,
                isMuted: isMuted,
                unreadCount: unread,
                messageNamespace: message.id.namespace,
                messageID: message.id.id,
                timestamp: message.timestamp,
                text: message.text,
                isIncoming: message.flags.contains(.Incoming),
                authorPeerID: author?.id.toInt64(),
                authorName: Self.displayName(author),
                authorIsBot: authorIsBot,
                authorIsService: (author?.isService ?? false)
                    || (peer?.isService ?? false),
                authorIsSelf: author?.id.toInt64() == accountPeerId,
                hasServiceMedia: message.media.contains {
                    $0 as? TelegramMediaAction != nil
                },
                // Thẻ xem trước link không phải media nội dung: tin
                // chữ chứa URL vẫn là tin chữ.
                hasContentMedia: message.media.contains {
                    $0 as? TelegramMediaWebpage == nil
                        && $0 as? TelegramMediaAction == nil
                },
                // Monoforum không có thread rõ ràng vẫn phải bỏ qua:
                // trả lời không gắn chủ đề khách sẽ rơi sai chỗ.
                threadID: message.threadId ?? (isMonoforum ? -1 : nil),
                isSecretChat: isSecretChat,
                isSavedMessages: peerId.toInt64() == accountPeerId)
        }
    }

    private static func displayName(_ peer: EnginePeer?) -> String {
        switch peer?.indexName {
        case let .title(value, _):
            return value
        case let .personName(first, last, _, _):
            return [first, last].filter { !$0.isEmpty }
                .joined(separator: " ")
        case nil:
            return ""
        }
    }
}

/// Chủ sở hữu lớp gắn Business vào một root controller (một nick active).
/// Root giữ mạnh đối tượng này; huỷ root thì sender được huỷ đăng ký.
final class SGBusinessIntegration {
    private let context: AccountContext
    private weak var chatListController: ChatListController?
    private let sender: SGTelegramNativeSender
    private let groupEngine: SGTelegramNativeGroupEngine
    /// Listener tin đến cho automation (mọi nick đang đăng nhập);
    /// huỷ root là huỷ mọi subscription, gắn lại thì baseline lại
    /// nên không replay lịch sử.
    private let inboundListener: SGTelegramInboundListener
    private let model = SGChatTabOverlayModel()
    private var hostingController: UIHostingController<SGChatTabOverlayView>?
    // Foundation.Timer: SwiftSignalKit cũng có public class Timer nên
    // tên trần "Timer" ambiguous khi import cả hai (Codemagic
    // 16/12/2026); tiền lệ AppDelegate dùng Foundation.Timer.
    private var refreshTimer: Foundation.Timer?
    private var syncDisposable: Disposable?
    private var chatListDisposable: Disposable?
    /// Baseline diff chat list của nick này (chỉ chạm trên main queue).
    /// Seed từ store bền vững ở lần subscribe đầu tiên.
    private var chatListSyncState: SGTelegramChatListSyncState?
    /// Badge gốc lần đọc gần nhất (số nguyên parse được); badge gốc dạng
    /// rút gọn ("1K") parse không được thì giữ nil để adapter dùng store.
    private var lastNativeBadge: Int?
    private var lastAppliedBadge: String?
    private var hasAppliedBadge = false
    private var overlayTopConstraint: NSLayoutConstraint?
    private var overlayHeightConstraint: NSLayoutConstraint?
    /// Cổng chống push đúp controller khi chạm nhanh (dòng hội thoại
    /// hoặc thông báo): cùng một cổng cho cả hai đường mở.
    private let openGate = SGConversationOpenGate()
    /// Controller chat ngoài Telegram đang mở + khoá của nó, để bấm
    /// thông báo của chính hội thoại đang xem không push thêm bản nữa.
    private weak var openExternalController: ViewController?
    private var openExternalKey: SGConversationKey?
    /// Token sở hữu callback mở hội thoại từ thông báo.
    private var notificationHandlerToken: UUID?

    init(context: AccountContext, chatListController: ChatListController) {
        self.context = context
        self.chatListController = chatListController
        self.sender = SGTelegramNativeSender(context: context)
        self.groupEngine = SGTelegramNativeGroupEngine(context: context)
        self.inboundListener = SGTelegramInboundListener(context: context)

        SGBusinessApp.shared.telegramAccountSwitched(
            to: String(context.account.id.int64))
        SGBusinessApp.shared.registerTelegramSender(self.sender)
        SGBusinessApp.shared.registerTelegramGroupEngine(self.groupEngine)
        self.syncOwnAccountAndContacts()
        self.subscribeChatList()
        self.attachOverlay(to: chatListController)
        self.refresh()
        self.installNotificationRouteHandler()

        // Badge gốc do ChatListUI tự ghi (badgeDisposable trong
        // ChatListControllerImpl) nên lớp phủ không ghi một lần rồi thôi:
        // nhịp 1 giây đọc lại badge gốc, cộng chưa đọc ngoài Telegram
        // qua adapter (không cộng trùng) và làm mới chip/danh sách.
        // Chỉ ghi khi giá trị đổi để không đánh nhau với luồng gốc.
        self.refreshTimer = Foundation.Timer.scheduledTimer(
            withTimeInterval: 1.0, repeats: true
        ) { [weak self] _ in
            self?.refresh()
        }
    }

    deinit {
        self.refreshTimer?.invalidate()
        self.syncDisposable?.dispose()
        self.chatListDisposable?.dispose()
        if let notificationHandlerToken = self.notificationHandlerToken {
            SGBusinessApp.shared.pushNotifications
                .removeOnOpenConversation(token: notificationHandlerToken)
        }
        // Chỉ huỷ đăng ký của chính root này: khi chuyển nick, root
        // mới có thể đã đăng ký sender/engine trước khi root cũ deinit.
        SGBusinessApp.shared.unregisterTelegramSender(ifCurrent: self.sender)
        SGBusinessApp.shared.unregisterTelegramGroupEngine(ifCurrent: self.groupEngine)
    }

    // MARK: - Route thông báo đẩy/local

    /// Gắn đường mở hội thoại khi bấm thông báo Fanpage/handoff.
    /// Trước đây callback không được gắn ở đâu và pending route không
    /// ai tiêu thụ nên bấm thông báo không mở gì. Route đến trước khi
    /// root sẵn sàng (mở lạnh từ thông báo) nằm ở pending bền vững,
    /// tiêu thụ ngay sau khi gắn nếu còn tươi; quá hạn thì bỏ.
    private func installNotificationRouteHandler() {
        self.notificationHandlerToken = SGBusinessApp.shared.pushNotifications
            .installOnOpenConversation { [weak self] route in
                DispatchQueue.main.async {
                    self?.openNotificationRoute(route, allowRetry: true)
                }
            }
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  let pending = SGBusinessApp.shared.pushNotifications
                    .pendingRoute() else { return }
            guard pending.isFresh() else {
                _ = SGBusinessApp.shared.pushNotifications
                    .consumePendingRoute(matching: pending)
                return
            }
            self.openNotificationRoute(pending, allowRetry: true)
        }
    }

    private func openNotificationRoute(
        _ route: SGNotificationRoute, allowRetry: Bool
    ) {
        guard let summary = SGBusinessApp.shared
            .summaryForNotificationRoute(route) else {
            // Route cũ/sai tài khoản/Page đã đổi: bỏ pending, không
            // mở nhầm nick và không treo route cho lần mở app sau.
            _ = SGBusinessApp.shared.pushNotifications
                .consumePendingRoute(matching: route)
            return
        }
        // Đang xem đúng hội thoại đó thì thôi, không push bản thứ hai
        // và không pop người dùng ra khỏi màn đang đọc/soạn.
        if self.isExternalChatVisible(for: summary.key) {
            _ = SGBusinessApp.shared.pushNotifications
                .consumePendingRoute(matching: route)
            return
        }
        switch self.openGate.claim(summary.key) {
        case .open:
            _ = SGBusinessApp.shared.pushNotifications
                .consumePendingRoute(matching: route)
            // Về tab Chat trước khi push: đang ở Cài đặt/tab khác mà
            // push lên ngăn xếp tab Chat thì màn chat nằm khuất, bấm
            // thông báo trông như không có gì xảy ra. openChats pop
            // về gốc + chọn tab Chat nên cũng không chồng controller.
            (self.chatListController?.navigationController
                as? TelegramRootController)?.openChats()
            self.pushChat(for: summary)
        case .duplicateSameConversation:
            // Lần mở trước (chạm nhanh/response đúp/pending+callback)
            // đã xử lý đúng hội thoại này.
            _ = SGBusinessApp.shared.pushNotifications
                .consumePendingRoute(matching: route)
        case let .busy(retryAfter):
            // Đang chuyển cảnh của lần mở khác: giữ pending, thử lại
            // một lần sau cửa sổ thay vì push chồng hai controller.
            guard allowRetry else {
                _ = SGBusinessApp.shared.pushNotifications
                    .consumePendingRoute(matching: route)
                return
            }
            DispatchQueue.main.asyncAfter(
                deadline: .now() + retryAfter + 0.05
            ) { [weak self] in
                self?.openNotificationRoute(route, allowRetry: false)
            }
        }
    }

    private func isExternalChatVisible(for key: SGConversationKey) -> Bool {
        guard self.openExternalKey == key,
              let controller = self.openExternalController else {
            return false
        }
        return controller.viewIfLoaded?.window != nil
    }

    /// Push/navigate đúng một controller cho tóm tắt đã qua cổng.
    /// Dùng chung cho chạm dòng và route thông báo.
    private func pushChat(for item: SGConversationSummary) {
        switch item.key.account.platform {
        case .telegram:
            guard let peerID = Int64(item.key.remoteConversationID),
                  peerID != 0,
                  let rawAccountID = Int64(item.key.account.localAccountID)
            else { return }
            // Mở chat gốc đúng nick/peer; navigateToChat tự chuyển
            // nick khi cần (cùng đường OpenUrl localpeer của gốc).
            self.context.sharedContext.navigateToChat(
                accountId: AccountRecordId(rawValue: rawAccountID),
                peerId: type(of: self.context.account.peerId).init(peerID),
                messageId: nil)
        case .zalo, .facebookPage, .facebookPersonal:
            // Hội thoại ngoài Telegram mở thẳng màn chat của đúng hội
            // thoại đó, không qua trang chủ Business Suite/Hộp thư
            // chung và không giả lập peer Telegram. Push lên ngăn xếp
            // tab Chat nên quay lại một cấp là về thẳng tab Chat.
            let controller = sgExternalChatController(
                summary: item,
                data: SGBusinessApp.shared.homeData(),
                actions: SGBusinessApp.shared.uiActions(),
                presentationData: self.context.sharedContext
                    .currentPresentationData.with { $0 })
            self.openExternalController = controller
            self.openExternalKey = item.key
            self.chatListController?.push(controller)
        }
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
        // Route kiểm tra dòng còn đúng nick/hội thoại trong store;
        // dòng cũ (đổi/đăng xuất nick, đã xoá) thì chỉ reload trang.
        guard SGBusinessApp.shared.chatTabRoute(for: item) != nil else {
            self.refresh()
            return
        }
        if self.isExternalChatVisible(for: item.key) { return }
        // Chạm nhanh hai lần vào cùng một dòng (hoặc hai dòng liên
        // tiếp trong lúc push đang chuyển cảnh) chỉ mở một controller.
        guard self.openGate.claim(item.key) == .open else { return }
        self.pushChat(for: item)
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

    // MARK: - Đồng bộ danh sách chat Telegram vào hộp thư chung

    /// Nghe chat list root của nick đang active qua API gốc
    /// `subscribeChatListData(context:location:)` (SharedAccountContext,
    /// initial count 100) và map sang snapshot trung lập. Chỉ đọc:
    /// không ghi Postbox, không chèn peer giả, không đụng badge gốc —
    /// badge tab vẫn là badge gốc + chưa đọc ngoài Telegram (adapter
    /// `tabBadge` không cộng lại phần Telegram trong store).
    /// Đổi nick thì root/integration mới được tạo và disposable cũ bị
    /// huỷ ở deinit; nick không active giữ tóm tắt lần cuối, không bị
    /// xoá oan.
    private func subscribeChatList() {
        let accountID = String(self.context.account.id.int64)
        self.chatListDisposable = (self.context.sharedContext
            .subscribeChatListData(
                context: self.context,
                location: .chatList(groupId: .root))
            |> distinctUntilChanged
            |> deliverOnMainQueue).start(next: { [weak self] chatList in
                guard let self else { return }
                if self.chatListSyncState == nil {
                    self.chatListSyncState = SGBusinessApp.shared
                        .telegramChatListSyncState(accountID: accountID)
                }
                guard var state = self.chatListSyncState else { return }
                let snapshots = chatList.items.compactMap {
                    Self.snapshot(from: $0, accountID: accountID)
                }
                // Cửa sổ 100 item chưa phải toàn bộ root: chỉ khi không
                // còn earlier/later và hết loading mới coi vắng mặt là
                // đã xoá/lưu trữ (xem SGTelegramChatListSyncState).
                let isComplete = !chatList.hasEarlier
                    && !chatList.hasLater
                    && !chatList.isLoading
                let changes = state.changes(
                    accountID: accountID,
                    current: snapshots,
                    isComplete: isComplete)
                self.chatListSyncState = state
                // Lô rỗng (phát lại không đổi) là no-op trong
                // applyTelegramChatListChanges: không ghi DB, không
                // reload, không vòng lặp với refresh/badge.
                if !changes.isEmpty {
                    SGBusinessApp.shared.applyTelegramChatListChanges(changes)
                    self.refresh()
                }
            })
    }

    /// Map một `EngineChatList.Item` sang snapshot trung lập.
    /// Bỏ qua: dòng topic forum (id `.forum`, không phải hội thoại peer),
    /// secret chat (không lưu preview của chat bí mật vào DB Business).
    /// `groupItems` (dòng Lưu trữ) và `additionalItems` (promo) không
    /// nằm trong `items` nên tự nhiên không vào hộp thư chung.
    private static func snapshot(
        from item: EngineChatList.Item,
        accountID: String
    ) -> SGTelegramConversationSnapshot? {
        guard case let .chatList(peerId) = item.id else { return nil }
        let peer = item.renderedPeer.chatMainPeer
        if let peer, case .secretChat = peer { return nil }

        let kind: SGConversationKind
        switch peer {
        case .legacyGroup, .community:
            kind = .group
        case let .channel(channel):
            // Kênh broadcast không cần trả lời; supergroup là nhóm.
            if case .broadcast = channel.info {
                kind = .channel
            } else {
                kind = .group
            }
        case .user, .secretChat, nil:
            kind = .direct
        }

        let title: String
        switch peer?.indexName {
        case let .title(value, _):
            title = value
        case let .personName(first, last, _, _):
            title = [first, last].filter { !$0.isEmpty }.joined(separator: " ")
        case nil:
            title = ""
        }

        let topMessage = item.messages.max { $0.timestamp < $1.timestamp }
        var preview = topMessage?.text ?? ""
        if let draft = item.draft, !draft.text.isEmpty {
            preview = "Nháp: " + draft.text
        } else if preview.isEmpty, let topMessage, !topMessage.media.isEmpty {
            preview = "[Tệp đính kèm]"
        }
        let timestamp: Int32
        if let topMessage {
            timestamp = topMessage.timestamp
        } else if case let .chatList(index) = item.index {
            timestamp = index.messageIndex.timestamp
        } else {
            timestamp = 0
        }

        let readCounters = item.readCounters
        var unread = Int(readCounters?.count ?? 0)
        if readCounters?.markedUnread == true {
            unread = max(unread, 1)
        }
        let isPinned: Bool
        if case let .chatList(index) = item.index {
            isPinned = index.pinningIndex != nil
        } else {
            isPinned = false
        }

        return SGTelegramConversationSnapshot(
            accountID: accountID,
            peerID: peerId.toInt64(),
            kind: kind,
            title: title,
            lastMessagePreview: preview,
            lastMessageAt: Date(timeIntervalSince1970: TimeInterval(timestamp)),
            unreadCount: unread,
            isPinned: isPinned,
            // Item.isMuted của engine là isRemovedFromTotalUnreadCount;
            // gộp thêm cờ mute trong readCounters cho chắc.
            isMuted: item.isMuted || (readCounters?.isMuted ?? false))
    }
}
