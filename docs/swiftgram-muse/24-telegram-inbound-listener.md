# 24 — Listener tin Telegram đến cho automation

Ngày: 16/12/2026. Phạm vi: staging `swiftgram-muse-plan`, **không push,
không build IPA**. API gốc đọc trực tiếp trên nhánh `swiftgram-muse`
(repo `kuquan33333/swiftgram-mod1`) qua GitHub `get_file_contents`.

## Vấn đề trước đây

Sender Telegram đã thật (doc 17/20) và executor đã có route
`.telegram(isGroup:)` + chặn AI trong nhóm, nhưng **không có listener**:
tin khách Telegram không bao giờ vào AutomationExecutor, tin gửi tay
không ghi manual takeover, echo automation không được nhận diện.
Automation Telegram chỉ chạy nếu có sự kiện đẩy vào từ đường khác.

## Bằng chứng API trên nhánh đích (đã đọc trực tiếp)

- `submodules/TelegramUI/Sources/SharedAccountContext.swift`:
  `subscribeChatListData(context:location:)` =
  `chatListViewForLocation(location: .initial(count: 100, filter: nil),
  account: context.account)` phát `EngineChatList`.
  `ChatListControllerLocation.chatList(groupId: EngineChatList.Group)`
  (`.root`/`.archive`, AccountContext/ChatListController.swift).
- `submodules/TelegramCore/Sources/State/AccountStateManager.swift`:
  `notificationMessages` phát từ `addedIncomingMessageIds` qua
  `messagesForNotification(alwaysReturnMessage: false)` — hội thoại tắt
  thông báo trả rỗng, tin gửi tay không phát (chỉ tin scheduled của
  chính nick). **Không dùng làm nguồn automation**: khách mute không
  bao giờ được trả lời, takeover không ghi được.
- `submodules/Postbox/Sources/Message.swift`: `Message` có
  `id: MessageId(peerId/namespace/id)`, `timestamp: Int32`,
  `flags: MessageFlags` (`.Incoming`), `author: Peer?`, `text`,
  `media`, `threadId`. Namespace tin: cloud 0, local 1, scheduled 3
  (`SyncCore_Namespaces.swift`); namespace peer secret chat riêng.
  Thứ tự MessageIndex: timestamp -> namespace -> id.
- `EngineChatList.Item`: `id .chatList(peerId)`, `messages:
  [EngineMessage]`, `renderedPeer.chatMainPeer`, `readCounters`,
  `isMuted`; `EnginePeer` case user/legacyGroup/channel/community/
  secretChat, `TelegramUser.botInfo`, `EnginePeer.isService`
  (777000/mã xác minh/replies), `TelegramChannel.info`
  broadcast/group + cờ `isMonoforum`.
- `Account`: `id.int64`, `peerId`, `postbox`, `stateManager` public;
  `activeAccountContexts` phát `(primary, [(id, context, _)], _)`.

## Kiến trúc đã code (staging)

1. **Cổng lọc thuần logic** `SGUnifiedInbox/TelegramInboundGate.swift`
   (`SGTelegramMessageSnapshot` trung lập + `SGTelegramInboundGate`,
   một instance/nick, test Linux được, không import TelegramCore):
   - Baseline riêng root/lưu trữ ở lần phát đầu: chỉ đánh dấu đã thấy
     + watermark, không phát ứng viên → mở app/đổi nick/gắn lại
     listener không replay lịch sử. Lần phát đang loading (hole)
     chưa chốt baseline.
   - Dedupe peer+namespace+id (trần FIFO 4.000) + watermark
     MessageIndex/peer: phát lại, sửa tin, xoá tin đỉnh làm tin cũ
     nổi lên đều không xử lý lại. Tin tương lai lệch đồng hồ không
     đẩy watermark (test bắt được lỗi này trước khi sửa).
   - Chỉ tin chữ thuần mới (≤10 phút, tương lai ≤5 phút): bỏ media
     kể cả caption, tin hệ thống, secret chat, Tin đã lưu, kênh
     broadcast, chủ đề forum/monoforum/bot topic (sender chưa gắn
     thread), scheduled/quick-reply/ephemeral. Tin chữ chứa link
     (webpage preview) vẫn qua.
   - Tin chính nick phát dạng `selfText`; cặp local->cloud cùng nội
     dung gộp một lần (echo cloud không bị coi là gửi tay). Tin
     local không tham gia watermark để không chặn tin khách cùng giây.
   - Nhóm vẫn phát ứng viên; bot/dịch vụ mang cờ cho coordinator.
2. **Wiring tầng app** `SGBusinessApp/TelegramListener.swift`:
   `handleTelegramInbound` tạo bản ghi nick nếu thiếu (giữ paused/
   restricted, chỉ mở lại loggedOut), khách CRM 1-1 theo peerID đóng
   gói namespace (khớp đồng bộ danh bạ, nhóm/bot không tạo khách),
   tóm tắt giữ nhãn/khách/ghim, consent đã lưu, route
   `.telegram(isGroup: kind == .group)` vào AutomationExecutor.
   Không sao chép lịch sử tin Telegram vào DB Business.
3. **Listener gốc** `SGTelegramInboundListener` trong
   `submodules/TelegramUI/Sources/SGBusinessIntegration.swift`:
   theo `activeAccountContexts` nghe root + lưu trữ của **mọi nick
   đang đăng nhập** (không chỉ nick active), nick đăng xuất huỷ
   subscription ngay, map `EngineChatList.Item.messages` sang
   snapshot trung lập trên main queue. Chỉ đọc engine/Postbox.

Hệ quả qua executor sẵn có: 1-1 keyword/AI xếp job
`telegramMessage` + drain sender gốc; **AI nhóm bị chặn**
(`group-ai-disabled` -> handoff + thông báo), keyword nhóm chạy có
cooldown/chống lặp/trần; echo automation nhận diện vân tay không
takeover; người thật gửi tay (kể cả từ máy khác) ghi manual takeover
bền vững; bot/dịch vụ bị coordinator bỏ qua `self-bot-system`;
dedupe bền vững theo `namespace_id` + idempotency job chống trả lời
trùng qua restart.

## Giới hạn thật

- Nguồn đỉnh chat list: nhiều tin cùng hội thoại trong một giao dịch
  đồng bộ (difference sau offline) chỉ thấy tin đỉnh; tin trước
  không xử lý riêng. Tin cũ hơn 10 phút bị bỏ nên không trả lời muộn
  cho tin lúc app bị giết — automation chỉ chạy khi app còn sống,
  muốn 24/7 vẫn cần relay như các doc trước.
- Cửa sổ chat list 100 dòng: tin mới luôn đẩy hội thoại lên đỉnh nên
  không mất tin mới; baseline chỉ gồm 100 hội thoại gần nhất, hội
  thoại ngoài cửa sổ xuất hiện lại với tin đỉnh cũ hơn 10 phút bị
  lọc tuổi, tin mới thật vẫn qua.
- Chủ đề forum/monoforum: chưa tự trả lời (sender chưa gắn thread);
  keyword/AI trong chủ đề không chạy, tránh trả lời sai chỗ.
- Caption ảnh/file không kích hoạt automation (chỉ tin chữ thuần).
- Cờ `platformEnabled(.telegram)` vẫn gắn `unifiedInbox`: tắt hộp
  thư chung cũng tắt automation Telegram (fail-closed, doc 17).
- Listener gắn theo root controller: huỷ root/đổi nick gắn lại thì
  baseline lại, tin tới đúng khoảng trống chuyển nick có thể bị
  baseline nuốt (không replay, không trả lời trùng).

## Kiểm chứng đã chạy (Linux, Swift 6.2.1)

- `TelegramInboundGateTests` **9/9** + `TelegramInboxAdapterTests`
  12/12 (package tạm ghép Core + SGUnifiedInbox thật, bỏ
  EncryptedBackup vì CryptoKit không có trên Linux).
- End-to-end logic gate -> executor **3/3**: keyword 1-1 xếp job
  telegram + echo local không takeover + gửi tay ghi takeover chặn
  tin sau; AI nhóm bị chặn không gọi AI + keyword nhóm xếp job;
  AI 1-1 + phát lại trùng bị dedupe.
- `TelegramListenerTests` **3/3** (mapping event/summary/route nhóm)
  chạy trong package ghép; `TelegramListener.swift` typecheck
  `-warnings-as-errors` với stub `SGBusinessApp` tối thiểu.
- Parse 5 file Swift đã chạm OK; preflight **OK 116 file/10 module**
  (1 cảnh báo heuristic cũ ở Zalo tests, không liên quan).
- Chưa typecheck Bazel/iOS SDK cho `SGBusinessIntegration.swift`
  (listener gốc), chưa build Codemagic, chưa test iPhone thật.

## Cần test iPhone thật

1. Bật automation + keyword/AI, nick phụ nhắn tin chữ 1-1 → trả lời
   đúng nick/peer, không trùng khi giết app giữa chừng.
2. Mở app lại/đổi nick: không trả lời lại tin cũ; tin trong hội
   thoại mute/lưu trữ vẫn được trả lời.
3. Gửi tay từ app và từ máy khác → automation dừng cooldown; echo
   của automation không tự kích hoạt takeover (tin khách tiếp theo
   vẫn được trả lời).
4. Nhóm: câu hỏi thường → handoff + thông báo, không AI; keyword →
   trả lời có trần. Kênh broadcast/secret/Tin đã lưu/chủ đề forum:
   không tự trả lời.
5. Đa nick: tin tới nick không active vẫn được trả lời đúng nick;
   đăng xuất nick thì dừng nghe nick đó.
