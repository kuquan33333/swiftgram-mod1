# 16 — Audit điểm gắn hộp thư chung vào tab Chat (Giai đoạn 2)

Ngày: 16/12/2026. Phạm vi: staging `swiftgram-muse-plan`, clone
`~/workspace/swiftgram-business-suite/repo`. Không push, không build.

## Kết luận: chưa đủ chắc chắn để patch TelegramUI — đã viết adapter + công thức nối

Điểm gắn an toàn về **kiến trúc** đã rõ (giữ `ChatListController` gốc, hàng lọc
là lớp vỏ, danh sách chung chỉ hiện khi adapter quyết định). Nhưng patch thật
vào `submodules/TelegramUI` lúc này phải đoán API ở ba chỗ, nên **không patch**,
theo đúng điều kiện dừng ở tài liệu 11/13:

1. **Clone không phải nhánh đích.** Clone đang ở `upgrade/business-suite`
   (`a54d7a1`), không phải `swiftgram-muse`. `TelegramRootController.swift` ở
   clone còn chứa tab Business Tools riêng của nhánh cũ — chép file này sang
   staging để sửa sẽ kéo theo hành vi nhánh cũ và lệch nhánh đích.
2. **Không có khai báo ChatListUI.** Clone sparse chỉ có `submodules/TelegramUI`
   (kiểm chứng: `ls submodules` chỉ ra `TelegramUI`). `ChatListController`,
   `ChatListControllerImpl` được `import ChatListUI` nhưng khai báo protocol/class,
   API layout/header, cách chừa khoảng cho hàng lọc (additionalSafeAreaInsets?
   header node? overlay?) đều không đọc được. Gắn overlay phủ đỉnh màn hình sẽ
   che tìm kiếm/stories — không xác minh được thì không gắn.
3. **Staging không có BUILD/TelegramRootController của TelegramUI** (chỉ có
   `submodules/TelegramUI/Sources/AppDelegate.swift` dạng overlay). Thêm file
   Swift vào đó mà import `SGUnifiedInbox` sẽ vỡ build vì `sgdeps` trong BUILD
   thật chưa có dep này; sửa BUILD thật thuộc repo đích, không thuộc staging.

## Bằng chứng từ code gốc (clone, nhánh cũ — phải đọc lại trên nhánh đích)

`submodules/TelegramUI/Sources/TelegramRootController.swift`:

- `:84` giữ `public var chatListController: ChatListController?`; `:162`
  `getChatsController()` trả thẳng controller này.
- `:206-208` tạo qua `context.sharedContext.makeChatListController(...)`,
  gán `tabBarItem.badgeValue` từ `switchingData.chatListBadge`.
- `:229` đưa vào mảng tab; `:261/:267` chọn tab theo identity `===`;
  `:286/:302` `updateRootControllers` dựng lại mảng vẫn dùng `chatListController!`.
- `:316/:645/:841` tìm tab Chat bằng `controller is ChatListController`;
  `:321` `activateSearch`, `:326` `activateCompose` gọi thẳng controller gốc.
- `:694-737` stories/camera ép kiểu `as? ChatListControllerImpl`.

`submodules/TelegramUI/Sources/SharedAccountContext.swift`:

- `:2401-2402` `makeChatListController(...) -> ChatListController` trả
  `ChatListControllerImpl(...)`.
- `:1814-1838` chuyển tài khoản: quét tab lấy badge (`as? ChatListController`),
  thay controller tại vị trí `is ChatListController`, lưu vào `switchingData`.
- `:2346` `subscribeChatListData(...) -> Signal<EngineChatList, NoError>` —
  ứng viên nguồn tóm tắt Telegram, nhưng kiểu `EngineChatList` thuộc
  ChatListUI/TelegramCore không có trong clone sparse, chưa map được sang
  `SGTelegramConversationSnapshot` mà không đoán trường dữ liệu.

Hệ quả: thay controller trong mảng tab, hoặc bọc nó trong container lạ, sẽ làm
hỏng im lặng tìm kiếm/soạn tin/stories/badge/chuyển nick. Chỉ được thêm lớp vỏ
quanh controller gốc.

`submodules/TelegramUI/BUILD` (clone): `srcs = glob(["Sources/**/*.swift"]) + sgsrcs`,
`deps = sgdeps + [...]`, `sgdeps` là danh sách module Swiftgram
(`SGSettingsUI`, `SGSimpleSettings`, `SGProUI`, …) — **chưa có**
`SGUnifiedInbox`/`SGBusinessUI`/`SGBusinessApp`. File mới trong
`Sources/` tự vào target nhờ glob; dep mới phải thêm vào `sgdeps`.

## Đã viết ở vòng này (staging, tầng module — không chạm TelegramUI)

- `Swiftgram/SGUnifiedInbox/Sources/ChatTabAttachment.swift`
  - `SGChatTabAttachment`: bọc `SGUnifiedInboxContainer` + `hasExternalAccounts`
    + badge Telegram gốc; mọi thao tác (`select`, `apply`,
    `setHasExternalAccounts`, `setNativeTelegramBadge`, `setSearchText`,
    `telegramAccountSwitched(to:)`, `telegramAccountLoggedOut(accountID:)`)
    trả về một `SGChatTabAttachmentState` duy nhất để lớp vỏ render một lần.
  - `SGChatTabContent.nativeChatList / .unifiedSummary`: lọc Telegram luôn
    native; Tất cả khi chưa có nick ngoài cũng native; chỉ hiện danh sách
    chung khi container quyết định. Adapter không bao giờ yêu cầu thay
    controller trong mảng tab.
  - `tabBadgeValue: String?` đúng quy ước `UITabBarItem.badgeValue`
    (nil khi 0), không cộng trùng Telegram.
  - Chuyển/đăng xuất nick Telegram: xoá tóm tắt của nick cũ, giữ
    Zalo/Facebook và bộ lọc; xoá tìm kiếm phụ thuộc ngữ cảnh nick cũ.
- `Swiftgram/SGUnifiedInbox/Tests/ChatTabAttachmentTests.swift`: 5 test —
  native khi chưa có nick ngoài, unified khi có, badge không cộng trùng/nil
  khi 0, apply upsert/remove đổi nội dung+badge, chuyển/đăng xuất nick chỉ
  xoá tóm tắt Telegram của nick đó.

## Công thức patch TelegramUI khi có code nhánh đích (chưa thực hiện)

Điều kiện tiên quyết: đọc trên đúng `swiftgram-muse` các file
`TelegramRootController.swift`, `SharedAccountContext.swift`, khai báo
`ChatListController` trong ChatListUI và `submodules/TelegramUI/BUILD`;
xác nhận các điểm bằng chứng ở trên còn nguyên và tìm được điểm chừa layout
cho hàng lọc mà không che tìm kiếm/stories/tab bar nổi.

1. **BUILD**: thêm `"//Swiftgram/SGUnifiedInbox:SGUnifiedInbox"` vào `sgdeps`.
   Chỉ thêm `SGBusinessUI` (danh sách SwiftUI `SGUnifiedInboxView`) và
   `SGBusinessApp` (nguồn dữ liệu/route) sau khi kiểm tra không vòng dep:
   `SGBusinessUI` hiện dep `Display/LegacyUI/TelegramPresentationData` (không
   dep TelegramUI) và `SGBusinessApp` dep `SGBusinessUI` — theo BUILD staging
   thì không vòng, nhưng phải đối chiếu BUILD thật trên nhánh đích.
2. **Lớp vỏ mỏng** (file mới trong `submodules/TelegramUI/Sources/`, tự vào
   glob): giữ một `SGChatTabAttachment`, gắn hàng lọc
   (`SGInboxFilterBar`) vào điểm layout đã xác minh, hiện/ẩn
   `SGUnifiedInboxView` theo `state.content`, gán
   `chatListController.tabBarItem.badgeValue = state.tabBadgeValue`.
   Không sửa identity/vị trí của `chatListController` trong mảng tab.
3. **Nguồn tóm tắt Telegram**: map `subscribeChatListData`/`EngineChatList`
   sang `SGTelegramConversationSnapshot` sau khi đọc khai báo thật; diff bằng
   `SGTelegramInboxAdapter.diffChanges`, gộp 100–250 ms, đẩy vào
   `attachment.apply(...)`. Không chèn peer giả vào Postbox.
4. **Route**: bấm dòng → `SGUnifiedInboxContainer.route(for:)`; Telegram mở
   chat gốc theo account/peer id, Zalo/Facebook mở màn hình module riêng.
5. **Chuyển nick**: gọi `telegramAccountSwitched(to:)` tại điểm
   `switchToAccount`/khởi tạo root controller mới; badge gốc đọc lại từ
   `switchingData.chatListBadge` rồi `setNativeTelegramBadge`.
6. Build một bước nhỏ riêng (chỉ hàng lọc + badge, mọi lọc vẫn hiện danh sách
   gốc) → test iPhone → mới bật `unifiedSummary`.

## Audit rủi ro compile

- Adapter mới chỉ import `Foundation` + `SGBusinessCore` (dep đã có trong
  `SGUnifiedInbox/BUILD`), dùng API đã tồn tại trong module
  (`SGUnifiedInboxContainer.presentation/tabBadge/filterChips/select/apply`,
  `store.allItems`, `SGInboxChange.remove`). Không API iOS mới, không UIKit.
- Tên khai báo mới (`SGChatTabAttachment`, `SGChatTabAttachmentState`,
  `SGChatTabContent`) không trùng trong staging (đã grep).
- `container` là `private(set)`: test/tầng ngoài không gán trực tiếp được;
  đã thêm `setSearchText` thay vì mở setter.
- Chưa typecheck bằng Swift compiler: máy này không có `swift`/`swiftc`
  (kiểm chứng `which swift swiftc` rỗng) nên 5 test mới **chưa chạy** —
  chỉ parse/preflight. Không báo là đã pass test.
- Rủi ro còn lại khi patch thật: vòng dep nếu `SGBusinessApp` trên nhánh đích
  đã dep ngược TelegramUI; layout hàng lọc che stories/tìm kiếm; badge gốc bị
  ghi đè bởi luồng cập nhật badge nội bộ của ChatListUI (cần đọc code badge
  trong ChatListUI trước khi gán `badgeValue` từ lớp vỏ).

## Kiểm chứng đã chạy

- `python3 scripts/swiftgram-muse-preflight.py`: **PREFLIGHT OK** — 69 file
  Swift (tăng 2 so với trước vòng này), không trùng khai báo, import đều có
  dep, glob bao phủ đủ.
- `python3 scripts/swiftgram-muse-preflight.py --self-test`: **8/8 PASS**.
- Cân bằng ngoặc hai file mới: khớp. Grep trùng tên khai báo: không trùng.
- Không push, không build, không sửa `submodules/TelegramUI` trong staging.
