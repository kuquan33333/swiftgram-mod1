import Foundation
import SGBusinessCore

/// Ảnh chụp một tin nhắn Telegram ở đỉnh một dòng chat list, do tầng
/// TelegramUI trích từ `EngineChatList.Item.messages` rồi đưa sang.
/// Module này không import TelegramCore/Postbox: mọi cờ cần cho quyết
/// định automation (incoming/self/bot/service/media/thread) đã được
/// tầng gốc rút thành Bool trung lập, nên cổng lọc test được trên Linux.
///
/// Quy ước định danh (khớp sender/đồng bộ nick):
/// - `accountID` = `String(account.id.int64)`.
/// - `peerID` = `peer.id.toInt64()` (đã đóng gói namespace).
/// - Tin định danh bằng `messageNamespace` + `messageID` của
///   `MessageId` gốc (namespace 0 = cloud, 1 = local chưa gửi).
public struct SGTelegramMessageSnapshot: Equatable, Sendable {
    public var accountID: String
    public var peerID: Int64
    public var kind: SGConversationKind
    public var title: String
    public var isMuted: Bool
    public var unreadCount: Int
    public var messageNamespace: Int32
    public var messageID: Int32
    /// Unix seconds của tin (`Message.timestamp`).
    public var timestamp: Int32
    public var text: String
    /// Cờ `MessageFlags.Incoming` của engine gốc.
    public var isIncoming: Bool
    public var authorPeerID: Int64?
    public var authorName: String
    public var authorIsBot: Bool
    /// Tài khoản dịch vụ Telegram (777000, mã xác minh, replies...).
    public var authorIsService: Bool
    public var authorIsSelf: Bool
    /// Có media hành động hệ thống (vào/rời nhóm, ghim, đổi tên...).
    public var hasServiceMedia: Bool
    /// Có media nội dung thật (ảnh/file/sticker/poll...), không tính
    /// thẻ xem trước link (`TelegramMediaWebpage`) của tin chữ chứa URL.
    public var hasContentMedia: Bool
    /// Chủ đề forum/monoforum/bot topic; nil hoặc 1 là luồng chính.
    public var threadID: Int64?
    public var isSecretChat: Bool
    /// Hội thoại Tin đã lưu của chính nick.
    public var isSavedMessages: Bool

    public init(
        accountID: String,
        peerID: Int64,
        kind: SGConversationKind = .direct,
        title: String = "",
        isMuted: Bool = false,
        unreadCount: Int = 0,
        messageNamespace: Int32 = 0,
        messageID: Int32,
        timestamp: Int32,
        text: String,
        isIncoming: Bool = true,
        authorPeerID: Int64? = nil,
        authorName: String = "",
        authorIsBot: Bool = false,
        authorIsService: Bool = false,
        authorIsSelf: Bool = false,
        hasServiceMedia: Bool = false,
        hasContentMedia: Bool = false,
        threadID: Int64? = nil,
        isSecretChat: Bool = false,
        isSavedMessages: Bool = false
    ) {
        self.accountID = accountID
        self.peerID = peerID
        self.kind = kind
        self.title = title
        self.isMuted = isMuted
        self.unreadCount = max(0, unreadCount)
        self.messageNamespace = messageNamespace
        self.messageID = messageID
        self.timestamp = timestamp
        self.text = text
        self.isIncoming = isIncoming
        self.authorPeerID = authorPeerID
        self.authorName = authorName
        self.authorIsBot = authorIsBot
        self.authorIsService = authorIsService
        self.authorIsSelf = authorIsSelf
        self.hasServiceMedia = hasServiceMedia
        self.hasContentMedia = hasContentMedia
        self.threadID = threadID
        self.isSecretChat = isSecretChat
        self.isSavedMessages = isSavedMessages
    }

    /// Khoá tin bền vững trong hội thoại: namespace + id gốc.
    public var remoteMessageID: String {
        "\(messageNamespace)_\(messageID)"
    }

    public var receivedAt: Date {
        Date(timeIntervalSince1970: TimeInterval(timestamp))
    }

    /// Tin của chính nick: engine không đánh dấu incoming, hoặc tác giả
    /// là chính nick (kênh/Tin đã lưu vẫn có thể mang cờ incoming).
    public var isFromSelf: Bool {
        !isIncoming || authorIsSelf
    }
}

/// Nguồn chat list của một nick. Root và Lưu trữ baseline riêng: hội
/// thoại lưu trữ không được replay khi listener mới gắn, và tin mới
/// trong hội thoại đã lưu trữ (mute) vẫn phải tới được automation.
public enum SGTelegramChatListSource: String, Sendable, Equatable {
    case root
    case archive
}

public enum SGTelegramInboundClassification: String, Sendable, Equatable {
    /// Tin chữ mới của khách/người khác: đưa vào AutomationExecutor.
    case incomingText
    /// Tin chữ của chính nick: executor phân biệt echo automation với
    /// người thật gửi tay (manual takeover).
    case selfText
}

public struct SGTelegramInboundCandidate: Equatable, Sendable {
    public var snapshot: SGTelegramMessageSnapshot
    public var classification: SGTelegramInboundClassification

    public init(
        snapshot: SGTelegramMessageSnapshot,
        classification: SGTelegramInboundClassification
    ) {
        self.snapshot = snapshot
        self.classification = classification
    }
}

/// Cổng lọc tin Telegram mới cho automation, một instance cho một nick.
///
/// Nguồn sự kiện là diff đỉnh chat list (root + lưu trữ), KHÔNG phải
/// `notificationMessages` của engine: đường thông báo loại hẳn hội
/// thoại đã tắt thông báo và không phát tin gửi tay, nên khách mute
/// không bao giờ được trả lời và manual takeover không ghi được.
///
/// Bảo đảm:
/// - Lần phát đầu tiên của mỗi nguồn chỉ làm baseline (đánh dấu đã
///   thấy + watermark), không phát ứng viên: mở app/đổi nick/gắn
///   listener lại không replay lịch sử. Lần phát đang loading (hole)
///   chưa chốt baseline, tránh chốt trên danh sách rỗng rồi replay
///   ở lần phát đầy đủ kế tiếp.
/// - Dedupe theo peer+namespace+id và watermark MessageIndex theo
///   peer: phát lại, sửa tin, xoá tin đỉnh làm tin cũ nổi lên đều
///   không xử lý lại. Coordinator còn dedupe bền vững theo cùng khoá
///   tin nên restart/đổi nick vẫn không trả lời trùng.
/// - Chỉ tin chữ thuần mới: bỏ media (kể cả caption), tin hệ thống,
///   secret chat, Tin đã lưu, kênh broadcast (trả lời vào kênh là
///   đăng bài), tin trong chủ đề forum/monoforum (sender chưa gắn
///   thread, trả lời sẽ rơi sai chủ đề), tin cũ/tương lai lệch đồng hồ.
/// - Tin của chính nick đi qua để ghi takeover/nhận diện echo; cặp
///   local (chưa gửi) -> cloud (đã gửi) cùng nội dung chỉ phát một
///   lần, nếu không echo cloud sẽ bị coi là người thật gửi tay.
/// - Nhóm vẫn phát ứng viên: executor chặn AI trong nhóm
///   (`group-ai-disabled` -> handoff), keyword vẫn chạy có trần.
///
/// Giới hạn thật của nguồn đỉnh chat list: nhiều tin cùng hội thoại
/// tới trong một giao dịch đồng bộ (difference sau offline) chỉ thấy
/// tin đỉnh; tin trước đó không được xử lý riêng. Coordinator cũng
/// bỏ tin cũ hơn 10 phút nên lô đồng bộ cũ không gây trả lời muộn.
public struct SGTelegramInboundGate: Sendable {
    /// Tuổi tối đa của tin còn được automation xử lý; khớp
    /// `maxEventAge` mặc định của coordinator.
    public var maxEventAge: TimeInterval
    /// Lệch đồng hồ tương lai cho phép; khớp cổng `future-event`.
    public var maxFutureSkew: TimeInterval
    /// Trần khoá dedupe giữ trong bộ nhớ (FIFO).
    public var seenLimit: Int
    /// Cửa sổ gộp cặp echo local->cloud của cùng một tin gửi đi.
    public var selfEchoWindow: TimeInterval

    private var baselinedSources: Set<SGTelegramChatListSource> = []
    private var seenOrder: [String] = []
    private var seen: Set<String> = []
    private var watermark: [Int64: MessageIndexKey] = [:]
    private var recentSelf: [(peerID: Int64, hash: String, at: Date)] = []

    /// Thứ tự MessageIndex gốc: timestamp -> namespace -> id.
    private struct MessageIndexKey: Comparable, Sendable {
        var timestamp: Int32
        var namespace: Int32
        var id: Int32

        static func < (lhs: MessageIndexKey, rhs: MessageIndexKey) -> Bool {
            if lhs.timestamp != rhs.timestamp { return lhs.timestamp < rhs.timestamp }
            if lhs.namespace != rhs.namespace { return lhs.namespace < rhs.namespace }
            return lhs.id < rhs.id
        }
    }

    public init(
        maxEventAge: TimeInterval = 10 * 60,
        maxFutureSkew: TimeInterval = 5 * 60,
        seenLimit: Int = 4_000,
        selfEchoWindow: TimeInterval = 10 * 60
    ) {
        self.maxEventAge = max(0, maxEventAge)
        self.maxFutureSkew = max(0, maxFutureSkew)
        self.seenLimit = max(100, seenLimit)
        self.selfEchoWindow = max(0, selfEchoWindow)
    }

    public var isBaselined: Bool {
        baselinedSources.contains(.root)
    }

    /// Nạp một lần phát chat list của một nguồn, trả ứng viên tin mới
    /// theo thứ tự thời gian tăng dần. `isLoading` là cờ hole của
    /// EngineChatList: chưa đầy đủ thì chưa chốt baseline.
    public mutating func process(
        source: SGTelegramChatListSource,
        snapshots: [SGTelegramMessageSnapshot],
        isLoading: Bool = false,
        now: Date = Date()
    ) -> [SGTelegramInboundCandidate] {
        let ordered = snapshots.sorted {
            MessageIndexKey(
                timestamp: $0.timestamp,
                namespace: $0.messageNamespace,
                id: $0.messageID)
                < MessageIndexKey(
                    timestamp: $1.timestamp,
                    namespace: $1.messageNamespace,
                    id: $1.messageID)
        }

        guard baselinedSources.contains(source) else {
            for snapshot in ordered {
                markSeen(snapshot)
                advanceWatermark(snapshot, now: now)
            }
            if !isLoading {
                baselinedSources.insert(source)
            }
            return []
        }

        var candidates: [SGTelegramInboundCandidate] = []
        for snapshot in ordered {
            let key = seenKey(snapshot)
            if seen.contains(key) { continue }
            markSeen(snapshot)

            // Tin local chưa gửi không tham gia watermark: namespace
            // local lớn hơn cloud nên bản cloud của chính nó (và tin
            // khách cùng giây) sẽ bị watermark chặn oan.
            if snapshot.messageNamespace == 0 {
                let index = MessageIndexKey(
                    timestamp: snapshot.timestamp,
                    namespace: snapshot.messageNamespace,
                    id: snapshot.messageID)
                if let current = watermark[snapshot.peerID], index <= current {
                    continue
                }
                // Tin tương lai lệch đồng hồ không được đẩy watermark:
                // một tin sai giờ sẽ chặn mọi tin thật phía sau nó.
                if snapshot.receivedAt.timeIntervalSince(now) <= maxFutureSkew {
                    watermark[snapshot.peerID] = index
                }
            }

            guard let classification = classify(snapshot, now: now) else {
                continue
            }
            if classification == .selfText {
                // Cặp local -> cloud của cùng một lần gửi chỉ phát một
                // lần; lần phát đầu đã đủ để executor nhận diện echo
                // automation hoặc ghi manual takeover.
                let hash = Self.fingerprint(snapshot.text)
                recentSelf.removeAll {
                    now.timeIntervalSince($0.at) >= selfEchoWindow
                }
                if recentSelf.contains(where: {
                    $0.peerID == snapshot.peerID && $0.hash == hash
                }) {
                    continue
                }
                recentSelf.append((snapshot.peerID, hash, now))
                if recentSelf.count > 200 {
                    recentSelf.removeFirst(recentSelf.count - 200)
                }
            }
            candidates.append(SGTelegramInboundCandidate(
                snapshot: snapshot, classification: classification))
        }
        return candidates
    }

    private func classify(
        _ snapshot: SGTelegramMessageSnapshot, now: Date
    ) -> SGTelegramInboundClassification? {
        guard snapshot.peerID != 0,
              !snapshot.accountID
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !snapshot.isSecretChat,
              !snapshot.isSavedMessages,
              snapshot.kind != .channel,
              !snapshot.hasServiceMedia,
              !snapshot.hasContentMedia,
              !snapshot.text
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        // Chủ đề forum/monoforum/bot topic: sender gửi không gắn
        // thread nên trả lời sẽ rơi vào luồng chính sai ngữ cảnh.
        if let threadID = snapshot.threadID, threadID != 1 {
            return nil
        }
        let age = now.timeIntervalSince(snapshot.receivedAt)
        guard age <= maxEventAge, age >= -maxFutureSkew else { return nil }

        if snapshot.isFromSelf {
            // Chỉ bản cloud và bản local đang gửi; scheduled/quick
            // reply/ephemeral không phải tin vừa gửi trong hội thoại.
            guard snapshot.messageNamespace == 0
                || snapshot.messageNamespace == 1 else { return nil }
            return .selfText
        }
        guard snapshot.isIncoming, snapshot.messageNamespace == 0 else {
            return nil
        }
        return .incomingText
    }

    private func seenKey(_ snapshot: SGTelegramMessageSnapshot) -> String {
        "\(snapshot.peerID):\(snapshot.remoteMessageID)"
    }

    private mutating func markSeen(_ snapshot: SGTelegramMessageSnapshot) {
        let key = seenKey(snapshot)
        guard seen.insert(key).inserted else { return }
        seenOrder.append(key)
        if seenOrder.count > seenLimit {
            let overflow = seenOrder.count - seenLimit
            for old in seenOrder.prefix(overflow) {
                seen.remove(old)
            }
            seenOrder.removeFirst(overflow)
        }
    }

    private mutating func advanceWatermark(
        _ snapshot: SGTelegramMessageSnapshot, now: Date
    ) {
        guard snapshot.messageNamespace == 0,
              snapshot.receivedAt.timeIntervalSince(now) <= maxFutureSkew
        else { return }
        let index = MessageIndexKey(
            timestamp: snapshot.timestamp,
            namespace: snapshot.messageNamespace,
            id: snapshot.messageID)
        if let current = watermark[snapshot.peerID], current >= index {
            return
        }
        watermark[snapshot.peerID] = index
    }

    /// Vân tay nội dung không lưu nguyên văn: FNV-1a 64-bit trên bản
    /// chuẩn hoá bỏ dấu, cùng cách executor nhận diện echo.
    static func fingerprint(_ text: String) -> String {
        let normalized = SGKeywordRule.normalize(text)
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in normalized.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}
