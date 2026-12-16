# 20 — Gắn TelegramUI thật: hàng lọc tab Chat, tab CRM, Business Suite ở Cài đặt chính, sender Telegram

Ngày: 16/12/2026. Phạm vi: staging `swiftgram-muse-plan`, **không push,
không build IPA**. Code nhánh đích `swiftgram-muse`
(repo `kuquan33333/swiftgram-mod1`) đọc qua GitHub
`get_file_contents` (ref `refs/heads/swiftgram-muse`); `search_code`
trả rỗng/incomplete nên không dùng làm bằng chứng. Clone cũ
`~/workspace/swiftgram-business-suite/repo` chỉ đối chiếu phụ.

## Bằng chứng API trên nhánh đích (đã đọc trực tiếp)

- `submodules/TelegramUI/Sources/TelegramRootController.swift`
  (SHA `ffd73f48…`): `addRootControllers` tạo chat list qua
  `makeChatListController`, đưa nguyên controller vào mảng tab,
  `openChatsController` tìm tab bằng `controller is ChatListController`,
  `updateRootControllers` dựng lại mảng vẫn dùng `chatListController!`.
  → Giữ nguyên `ChatListController` trong mảng tab, chỉ gắn lớp phủ.
- `submodules/AccountContext/Sources/ChatListController.swift`:
  protocol `ChatListController: ViewController` (activateSearch/
  activateCompose/…). Không có API header/layout công khai để chừa
  khoảng ở đỉnh; chat list tự vẽ header (search/stories) nên hàng lọc
  **không** đặt ở đỉnh.
- `submodules/ChatListUI/Sources/ChatListController.swift`:
  `badgeDisposable` tự ghi `tabBarItem.badgeValue` từ
  `renderedTotalUnreadCount` (dạng rút gọn `compactNumericCountString`)
  → lớp phủ phải đọc lại badge gốc định kỳ rồi cộng chưa đọc ngoài
  Telegram qua adapter, không ghi một lần.
- `submodules/TelegramUI/Sources/SharedAccountContext.swift`
  (SHA `2626abaf…`): `activeAccountContexts` phát
  `(primary, [(AccountRecordId, AccountContext, Int32)], currentAuth)`;
  `switchToAccount` quét tab theo `is ChatListController`;
  `navigateToChat(accountId:peerId:messageId:)`; `makeChatListController`
  trả `ChatListControllerImpl`.
- `submodules/TelegramUI/Sources/AppDelegate.swift` (SHA `bec3ddcd…`):
  `enqueueMessages(account:peerId:messages:)` với
  `EnqueueMessage.message(text:attributes:inlineStickers:mediaReference:
  threadId:replyToMessageId:replyToStoryId:localGroupingKey:
  correlationId:bubbleUpEmojiOrStickersets:)`, signal phát `[MessageId?]`.
- Cài đặt chính là `PeerInfoScreen`
  (`submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen`):
  `PeerInfoSettingsItems.swift` nạp section `.swiftgram` bằng
  `sgPeerInfoSettingsItems(...)` từ filegroup `SGPeerInfoRows` (sgsrcs
  trong BUILD của PeerInfoScreen); dòng Swiftgram Pro (id 0) + Swiftgram
  (id 1) nằm ở đó. `PeerInfoInteraction` có `getController: () ->
  ViewController?` và `ViewController.push(_:)` đã dùng khắp
  PeerInfoScreenSettingsActions → thêm dòng Business Suite (id 2) ngay
  dưới, icon `PresentationResourcesSettings.business` (đã dùng cho dòng
  Business gốc), không cần thêm case enum/route mới.
- `submodules/TelegramUI/BUILD` (SHA `a3aff41a…`): `srcs = glob(
  ["Sources/**/*.swift"]) + sgsrcs`, `deps = sgdeps + [...]` → file mới
  trong Sources tự vào target; dep Business thêm vào `sgdeps`.
- Định danh: `account.id.int64` (SGBusinessToolsController clone cũ),
  `AccountRecordId(rawValue: Int64)` + `EnginePeer.Id(peerIdValue)`
  (OpenUrl localpeer), `peer.id.toInt64()`/`PeerId(peerID)`.

## Đã patch vào staging (overlay đúng đường dẫn repo)

1. `submodules/TelegramUI/Sources/SGBusinessIntegration.swift` (mới)
   - `SGTelegramNativeSender: SGTelegramMessageSender`: bản đồ nick từ
     `activeAccountContexts` theo `String(account.id.int64)`; bọc
     `enqueueMessages`, giữ Disposable, timeout 30s → `.ambiguous`
     (không gửi lại), nick chưa sẵn sàng → `.transientFailure`,
     peer/text hỏng → `.permanentFailure`. `enqueued` chỉ là engine đã
     nhận vào hàng đợi gửi, không khẳng định máy chủ đã nhận.
   - Lớp phủ tab Chat: `UIHostingController` con của chính
     `ChatListController`. Chế độ gốc: chỉ hàng lọc nổi cao 76pt ở đáy
     (trên safe area/tab bar), không che header/search/stories, không
     chặn cuộn danh sách gốc. Chế độ `.unifiedSummary`: mở full vùng an
     toàn, hàng lọc + tìm kiếm phụ + danh sách chung
     (`SGConversationRow`), chạm dòng Telegram mở chat gốc qua
     `navigateToChat`, Zalo/Facebook mở thẳng màn chat của hội thoại đó.
   - Badge: nhịp 1 giây đọc badge gốc (parse số nguyên; dạng rút gọn
     "1K" parse không được thì adapter dùng tổng store), ghi
     `state.tabBadgeValue` chỉ khi đổi — không cộng trùng Telegram.
   - Khởi tạo: `telegramAccountSwitched(to: String(account.id.int64))`,
     `registerTelegramSender`, đồng bộ nick + danh bạ Telegram vào CRM
     (peerID `user.id.toInt64()`); huỷ root → huỷ đăng ký sender.
2. `submodules/TelegramUI/Sources/TelegramRootController.swift`
   (bản nhánh đích + patch tối thiểu, diff chỉ gồm phần Muse):
   giữ `SGBusinessIntegration`, tab CRM tuỳ chọn
   (`SGCRMTabDescriptor.shouldShow(flags:)`, controller tạo một lần dùng
   lại, badge khách cần chăm) chèn ngay trước Cài đặt trong cả
   `addRootControllers`/`updateRootControllers`, quan sát
   `.sgCRMTabPreferenceChanged` để thêm/ẩn tab mà không dựng lại tab gốc.
   Mặc định tắt → mảng tab gốc không đổi.
3. `submodules/TelegramUI/BUILD`: `sgdeps` thêm `SGBusinessCore`,
   `SGBusinessApp`, `SGBusinessUI`, `SGUnifiedInbox`.
4. `Swiftgram/SGPeerInfoRows/Sources/SGPeerInfoRows.swift`: dòng
   "Business Suite — CRM · Zalo · Facebook · AI" (id 2) dưới Swiftgram
   Pro/Swiftgram, push `sgBusinessSuiteController(homeData/uiActions/
   presentationData)`.
5. `submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/BUILD`:
   `sgdeps` thêm `SGBusinessApp`, `SGBusinessUI`.
6. `Swiftgram/SGSettingsUI/Sources/SGSettingsController.swift`: sửa định
   danh đồng bộ nick từ `String(accountPeerId.toInt64())` sang
   `String(context.account.id.int64)` cho khớp sender/adapter (trước
   đây hai đường dùng hai id khác nhau cho cùng một nick).
7. `scripts/swiftgram-muse-preflight.py`: thêm `LocalAuthentication`
   vào module hệ thống (file PrivacyApp của lane song song), kiểm tra
   overlay TelegramUI/PeerInfoScreen import Business phải có dep trong
   BUILD overlay, self-test copy cả `submodules/`.

## Dependency vòng

`SGBusinessApp/SGBusinessUI/SGBusinessCore/SGUnifiedInbox` và các module
Business còn lại không dep `TelegramUI`/`PeerInfoScreen`/`ChatListUI`
(grep BUILD staging: rỗng). `SGBusinessUI` dep `Display/LegacyUI/
TelegramPresentationData/SGSwiftUI`; `SGSwiftUI` (BUILD nhánh đích) dep
`LegacyUI/Display/TelegramPresentationData`. TelegramUI và
PeerInfoScreen dep thêm Business không tạo vòng. Lưu ý
`SGSettingsUI` đã dep `SGBusinessApp/SGBusinessUI` từ trước và cả hai
module gốc đã dep `SGSettingsUI`, nên đây không phải cạnh mới về mặt
link, chỉ là dep trực tiếp cho import.

## Kiểm chứng đã chạy

- `python3 scripts/swiftgram-muse-preflight.py`: **PREFLIGHT OK**
  (96 file Swift/10 module tại thời điểm chạy; staging đang có lane
  song song sửa nên số file có thể đổi).
- `python3 scripts/swiftgram-muse-preflight.py --self-test`: **8/8 PASS**.
- Diff overlay so với bản nhánh đích: TelegramRootController/BUILD/
  PeerInfoScreen BUILD/SGPeerInfoRows chỉ khác đúng phần Muse nêu trên.
- Cân bằng ngoặc 3 file Swift đã chạm: khớp. Máy này không có
  `swift/swiftc` → **chưa typecheck**, không báo pass build.

## Chưa gắn được / giới hạn thật

- **Tóm tắt hội thoại Telegram vào hộp thư chung**: đã map
  `subscribeChatListData(context:location: .chatList(groupId: .root))`
  (`EngineChatList.Item` → `SGTelegramConversationSnapshot`, khai báo
  đọc trên nhánh đích) trong `SGBusinessIntegration.subscribeChatList`.
  Diff qua `SGTelegramChatListSyncState`: cửa sổ đầu 100 item chỉ
  upsert, chỉ danh sách đầy đủ (không earlier/later/loading) mới xoá
  dòng đã lưu trữ/xoá; seed baseline từ store bền vững; secret chat và
  dòng topic forum bị bỏ qua; badge tab vẫn badge gốc + ngoài Telegram
  (không cộng trùng). Giới hạn: chỉ nick active được đồng bộ liên tục,
  chip Telegram đếm chưa đọc trong cửa sổ/store nên có thể lệch badge
  gốc khi >100 hội thoại; chưa build/test iPhone cho đường này.
- **Tin đến Telegram cho automation**: chưa nối listener; sender đã
  thật nhưng automation Telegram chỉ chạy khi có sự kiện đẩy vào
  executor từ đường khác.
- **Chạm dòng Zalo/Facebook** mở thẳng màn chat của đúng hội thoại đó
  từ tab Chat (`sgExternalChatController(summary:data:actions:
  presentationData:)` push lên ngăn xếp tab Chat, quay lại một cấp về
  tab Chat, không qua trang chủ Business Suite/Hộp thư chung; vẫn qua
  cổng khoá Face ID/mật mã nếu đang bật, đang khoá thì chưa nạp lịch
  sử/chưa đánh dấu đã đọc). Chưa build/test iPhone: cần kiểm nút quay
  lại của wrapper không đè header avatar/tên + menu của màn chat,
  vuốt quay lại, và huỷ xác thực khoá thì quay lại được tab Chat.
- **Hàng lọc nổi ở đáy** có thể che dòng cuối/compose trên iPhone thật
  và badge dạng rút gọn ("1K") làm badge tab dùng tổng store thay vì
  badge gốc — cần test iPhone: mở lạnh, đổi nick, dark mode, chữ lớn,
  bật/tắt tab CRM, badge không cộng trùng/không nhấp nháy, hàng lọc
  không che tab bar nổi/nút tìm kiếm, sender gửi thật một nick +
  giết app giữa gửi → unknown không trùng.
- Build Codemagic bước nhỏ riêng cho patch này trước khi bật thêm
  tính năng: lỗi typecheck (nếu có) sẽ nằm ở
  SGBusinessIntegration/TelegramRootController/SGPeerInfoRows.
