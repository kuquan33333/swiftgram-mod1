# 17 — Lane A: hộp thư chung tab Chat + sender Telegram (automation/campaign)

Ngày: 16/12/2026. Phạm vi: staging `swiftgram-muse-plan`, không push, không
build IPA. Code gốc đối chiếu: clone `~/workspace/swiftgram-business-suite/repo`
nhánh cũ `upgrade/business-suite` (`a54d7a1`) — **không phải** nhánh đích
`swiftgram-muse`, nên không patch trực tiếp `submodules/TelegramUI`; mọi API
dưới đây phải đọc lại trên nhánh đích trước khi patch, đúng điều kiện dừng
ở tài liệu 11/16.

## Kết luận khả thi

1. **Hộp thư chung tab Chat: khả thi ở tầng adapter/container/filter/badge/
   mở chat** và nay đã có chủ sở hữu duy nhất ở tầng app
   (`SGBusinessApp.chatTabAttachment` + API `ChatTabWiring.swift`). Phần còn
   thiếu duy nhất là lớp vỏ TelegramUI (hàng lọc + ẩn/hiện danh sách chung)
   vì staging không có `TelegramRootController`/ChatListUI/BUILD của nhánh
   đích để gắn layout mà không đoán.
2. **Telegram automation/campaign sender: khả thi qua engine gốc.**
   Điểm nối đã xác minh trong code gốc:
   `enqueueMessages(account:peerId:messages:)` với
   `EnqueueMessage.message(text:attributes:inlineStickers:mediaReference:threadId:replyToMessageId:replyToStoryId:localGroupingKey:correlationId:bubbleUpEmojiOrStickersets:)`
   (AppDelegate trả lời nhanh từ thông báo; SGBusinessToolsController
   campaign cũ). Route `.unsupported` cho Telegram đã được bỏ, thay bằng
   `.telegram(isGroup:)`; Facebook cá nhân vẫn `.unsupported` fail-closed.

## Đã sửa ở vòng này (staging)

### Hộp thư chung

- `SGBusinessApp` giữ một `SGChatTabAttachment` duy nhất; mọi tóm tắt
  Telegram/Zalo/Facebook đi qua `applyInboxChanges` cập nhật đồng thời
  store gương `inboxStore` và adapter (trước đây hai nơi có thể lệch, và
  không có đường remove nên hội thoại đã xoá sống mãi).
- Khởi động nạp tóm tắt đã lưu trong SQLite vào hộp thư (không rỗng chờ
  listener). `hasExternalAccounts` suy từ sổ tài khoản (nick ngoài
  Telegram chưa đăng xuất), đồng bộ lại trước mỗi lần đọc state.
- API cho lớp vỏ: `chatTabState()` (chip+badge nền tảng, nội dung
  native/unified, `tabBadgeValue` không cộng trùng), `selectChatTabFilter`,
  `setChatTabSearchText`, `setChatTabNativeTelegramBadge`,
  `chatTabPage(offset:limit:)`, `chatTabRoute(for:)` (kiểm tra lại store,
  dòng cũ sau đổi nick trả nil), `telegramAccountSwitched(to:)`,
  `telegramAccountLoggedOut(accountID:)` (xoá cả hai store).
- `SGChatTabAttachment.page/route(for:)` bổ sung ở tầng module + test.

### Sender Telegram

- `SGAutomationRoute.telegram(isGroup:)`, `defaultRoute` Telegram không còn
  `.unsupported`; AI trong nhóm Telegram bị chặn như nhóm Zalo (trước đây
  chỉ Zalo — lỗ an toàn nếu nối Telegram mà không sửa).
- `TelegramSender.swift`: protocol `SGTelegramMessageSender`, outcome
  enqueued/transient/permanent/ambiguous, `SGTelegramJobDrainer` claim
  nguyên tử theo kênh `telegramMessage`, một job/nick tại một thời điểm,
  cổng kill-switch/cờ nền tảng/tài khoản active kiểm tra trước claim,
  payload hỏng/peer 0 → `failed` rõ ràng không gọi sender.
- Automation: xếp job bền vững + trần nguyên tử scope
  `telegram-automation`, idempotency trùng trả job cũ không đốt suất.
  Chưa đăng ký sender thì job queued chờ, không handoff oan, không báo
  đã gửi; đăng ký sender là drain ngay mọi nick Telegram.
- Campaign: tạo/chạy tiếp campaign Telegram nay drain ngay (trước đây job
  `telegramMessage` xếp xong không ai drain, nằm queued vĩnh viễn). Job
  giãn cách tương lai vẫn chờ `notBefore`.
- **Claim theo kênh** (`SGJobStore.claimNextJob(account:channels:...)`,
  bản RAM + SQLite quét lô trong giao dịch): worker Zalo/Facebook/Telegram
  không còn claim rồi đánh `unknown` job kênh khác cùng tài khoản.
- Ngữ nghĩa `enqueued`: Postbox/engine gốc đã nhận vào hàng đợi gửi của
  Telegram, chưa khẳng định máy chủ đã nhận (metadata `nativeEnqueued=1`).
  App chết sau khi engine nhận nhưng trước khi ghi job → lease hết hạn →
  `unknown`, không gửi lại trùng.

### Quy ước định danh bắt buộc

- `localAccountID` Telegram = `String(context.account.id.int64)`
  (`account.id.int64` đã thấy trong SGBusinessToolsController).
- `peerID` = `peer.id.toInt64()` (đã đóng gói namespace), khôi phục
  `PeerId(peerID)`. Đồng bộ danh bạ/hội thoại/campaign identity phải dùng
  đúng dạng này; id user thô sẽ gửi/mở nhầm nhóm/kênh.

## Công thức patch TelegramUI khi có code nhánh đích (chưa thực hiện)

Điều kiện tiên quyết: đọc trên đúng `swiftgram-muse`:
`TelegramRootController.swift`, `SharedAccountContext.swift`, khai báo
`ChatListController` (ChatListUI), `submodules/TelegramUI/BUILD`, và xác
nhận `enqueueMessages`/`EnqueueMessage.message` còn nguyên chữ ký.

1. **BUILD**: thêm vào `sgdeps` của TelegramUI:
   `"//Swiftgram/SGBusinessApp:SGBusinessApp"` (kéo theo SGUnifiedInbox/
   SGBusinessUI qua deps của nó). Kiểm tra không vòng dep trên BUILD thật;
   SGBusinessApp staging không dep TelegramUI.
2. **Sender** (file mới trong `submodules/TelegramUI/Sources/`, tự vào glob):
   một class giữ `[String: Account]` theo `String(account.id.int64)` cập
   nhật từ `activeAccountContexts`, implement `SGTelegramMessageSender`:
   không tìm thấy account → `.transientFailure("account-not-ready")`;
   có account → bọc signal vào continuation, giữ `Disposable` tới khi
   signal phát/completed, timeout thì `.ambiguous` (không tự retry):

   ```swift
   let signal = enqueueMessages(
       account: account, peerId: PeerId(peerID),
       messages: [EnqueueMessage.message(
           text: text, attributes: [], inlineStickers: [:],
           mediaReference: nil, threadId: nil, replyToMessageId: nil,
           replyToStoryId: nil, localGroupingKey: nil,
           correlationId: nil, bubbleUpEmojiOrStickersets: [])])
   // start(next:) nhận [MessageId?]: phần tử đầu khác nil ->
   // .enqueued(messageID:), rỗng/nil -> .ambiguous (engine có thể
   // đã nhận mà không trả id; không được gửi lại).
   ```

   Đăng ký `SGBusinessApp.shared.registerTelegramSender(sender)` khi root
   controller sẵn sàng, `registerTelegramSender(nil)` khi huỷ context.
3. **Đồng bộ nick/hội thoại**: `syncTelegramAccount(accountID:displayName:contacts:)`
   với peerID dạng `toInt64()`; tóm tắt hội thoại map từ
   `subscribeChatListData`/`EngineChatList` sang
   `SGTelegramConversationSnapshot` sau khi đọc khai báo thật, diff bằng
   `SGTelegramInboxAdapter.diffChanges`, gộp 100–250 ms, đẩy
   `syncTelegramConversations`/`applyInboxChanges`. Không chèn peer giả
   vào Postbox. Tin đến Telegram cho automation: chuẩn hoá thành
   `SGInboundEvent` + summary rồi gọi executor (route mặc định đã là
   `.telegram`); echo tin automation bị executor nhận diện qua vân tay.
4. **Lớp vỏ tab Chat**: giữ nguyên `ChatListController` trong mảng tab;
   gắn hàng lọc (`SGInboxFilterBar` với `chatTabState().chips`) vào điểm
   layout đã xác minh không che tìm kiếm/stories/tab bar nổi;
   `content == .nativeChatList` hiện danh sách gốc, `.unifiedSummary`
   hiện `SGUnifiedInboxView` với `chatTabPage()`; gán
   `chatListController.tabBarItem.badgeValue = state.tabBadgeValue` sau
   khi đọc code badge nội bộ ChatListUI để không bị ghi đè ngược; chạm
   dòng → `chatTabRoute(for:)`, `.telegram` mở chat gốc
   (`openChatWithPeerId`/`switchToAccount` theo accountID), Zalo/Facebook
   mở màn hình module riêng. Đổi nick gọi `telegramAccountSwitched(to:)`
   + báo badge gốc mới qua `setChatTabNativeTelegramBadge`.
5. **Thứ tự build/test**: bước nhỏ 1 chỉ hàng lọc + badge (mọi lọc vẫn
   danh sách gốc) → Codemagic → iPhone; bước 2 bật unifiedSummary +
   sender với một nick thật, campaign nhóm nhỏ có consent, kiểm tra
   không gửi trùng khi giết app giữa chừng.

## Kiểm chứng đã chạy

- Preflight: **OK, 78 file Swift/10 module**; `--self-test` **8/8 PASS**.
- Máy này không có `swift`/`swiftc`: test mới (`TelegramSenderTests` 5 ca,
  bổ sung `ChatTabAttachmentTests`) **chưa chạy**, chỉ parse/preflight +
  audit thủ công switch exhaustive/import-dep/init. Không báo pass test.
- Không push, không build IPA, không sửa `submodules/TelegramUI`.

## Còn thiếu cần build/iPhone

- Patch lớp vỏ TelegramUI + sender thật theo công thức trên (cần code
  nhánh đích), typecheck Bazel/Codemagic, đo IPA.
- iPhone thật: hàng lọc không che stories/tìm kiếm, badge không cộng
  trùng/không bị ghi đè, đổi nick, mở đúng chat từng nền tảng, automation
  Telegram trả lời thật + echo không kích hoạt takeover, campaign
  Telegram gửi đúng giãn cách/không trùng, giết app giữa gửi → unknown.
- Cờ `platformEnabled(.telegram)` hiện gắn với `unifiedInbox`: tắt hộp
  thư chung cũng tắt automation/campaign Telegram (fail-closed, ghi rõ
  để quyết định tách cờ riêng ở vòng UI nếu muốn).
