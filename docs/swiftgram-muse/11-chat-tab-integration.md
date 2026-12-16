# 11 — Điểm bọc tab Chat và kế hoạch patch tối thiểu

Ngày nghiên cứu: 15/12/2026. Phạm vi: staging `swiftgram-muse`, tài liệu hiện có và code TelegramUI đọc dạng văn bản trong clone cũ. Chưa sửa TelegramUI, chưa build IPA.

## Kết luận

Điểm gắn an toàn nhất **không phải** thay `ChatListController` trong mảng tab bằng container lạ. Cách an toàn là:

1. Giữ nguyên `ChatListController` gốc làm controller của tab Chat.
2. Thêm hàng lọc nền tảng như một lớp vỏ mỏng quanh danh sách gốc, hoặc gắn vào header/overlay của chính chat list nếu API layout cho phép.
3. Lọc Telegram và lọc Tất cả khi chưa có nick ngoài Telegram: hiện danh sách gốc.
4. Lọc Tất cả khi đã có Zalo/Facebook, lọc Zalo, lọc Facebook: hiện danh sách tóm tắt chung từ `SGUnifiedInboxContainer`.
5. Bấm dòng Telegram mở chat gốc bằng account/peer id; Zalo/Facebook mở màn hình module riêng. Tuyệt đối không chèn peer giả vào Postbox/chat DB.

Lý do: nhiều nơi trong TelegramUI nhận diện tab Chat bằng kiểu/identity của `ChatListController`, dùng trực tiếp `chatListController` cho tìm kiếm, soạn tin, camera, stories, khoá app, badge và chuyển tài khoản. Thay controller dễ làm các luồng này im lặng hỏng dù giao diện nhìn vẫn ổn.

## Bằng chứng từ code hiện có

Trong clone cũ, `submodules/TelegramUI/Sources/TelegramRootController.swift`:

- `addRootControllers(...)` tạo chat list qua `context.sharedContext.makeChatListController(...)`, gán badge, đưa controller vào mảng tab và lưu `self.chatListController`.
- `updateRootControllers(...)` dựng lại mảng tab và vẫn dùng `self.chatListController!`.
- `openChatsController(...)`, `openRootCompose()` và các luồng liên quan tìm tab bằng `controller is ChatListController` hoặc gọi thẳng `chatListController`.
- `getChatsController()` trả thẳng `chatListController`.

Trong `SharedAccountContext.swift`:

- `makeChatListController(...)` trả `ChatListControllerImpl`.
- Chuyển tài khoản quét tab để lấy badge và thay controller tại vị trí `controller is ChatListController`.

Lưu ý: clone cũ là nhánh Business Suite trước, không phải bằng chứng tuyệt đối cho `main`/`swiftgram-muse`. Trước patch thật phải đọc lại đúng file trên nhánh đích và xác nhận các điểm trên còn nguyên. Không suy diễn API ChatListUI khi chưa thấy khai báo của nó.

## Đã viết ở tầng module, chưa chạm TelegramUI

Trong `Swiftgram/SGUnifiedInbox/Sources/`:

- `TelegramInboxAdapter.swift`
  - `SGTelegramConversationSnapshot`: ảnh chụp trung lập của một dòng Telegram.
  - Map sang `SGConversationSummary`, giữ account/peer identity, giới hạn preview, bỏ snapshot lỗi định danh.
  - Diff hai ảnh chụp để chỉ phát thay đổi thật.
- `UnifiedInboxContainer.swift`
  - Giữ store, lọc đang chọn, tìm kiếm/lọc phụ.
  - Quyết định `nativeTelegram` hay `unifiedSummary`.
  - Chip lọc kèm badge, badge tab không cộng trùng Telegram.
  - Route mở đúng nền tảng/tài khoản.

Test Linux Swift 6.2.1, warnings-as-errors: module hộp thư **15/15 pass**, gồm 7 test mới cho adapter/container.

Điểm còn thiếu ở tầng app: `SGBusinessApp.inboxStore` hiện là `let` struct nên không cập nhật được từ ngoài. Khi nối thật nên thay bằng `SGUnifiedInboxContainer` có chủ sở hữu rõ ràng và đồng bộ luồng chính, hoặc bọc container trong class coordinator. Chưa sửa trong vòng nghiên cứu này để tránh chạm dây nối app khi chưa có patch TelegramUI đi kèm.

## Kế hoạch patch tối thiểu khi build xanh

### Bước 0 — Xác minh nhánh đích

- Đọc `TelegramRootController.swift`, `SharedAccountContext.swift`, khai báo `ChatListController` và BUILD của TelegramUI trên đúng `swiftgram-muse`.
- Xác nhận cách lấy danh sách peer/tin cuối/unread/pin/mute từ Postbox/engine mà không sao chép lịch sử.
- Xác nhận điểm gắn hàng lọc không phá safe area, stories, tìm kiếm, nút soạn tin, tab bar nổi và master-detail iPad.

### Bước 1 — Chỉ thêm dependency và hàng lọc, chưa đổi danh sách

- Thêm `//Swiftgram/SGUnifiedInbox:SGUnifiedInbox` và adapter app vào deps TelegramUI theo mẫu module Swiftgram hiện có.
- Gắn hàng lọc Tất cả/Telegram/Zalo/Facebook.
- Mọi lựa chọn vẫn hiện chat list gốc; chỉ ghi trạng thái lọc. Build Codemagic và test iPhone bước này trước.

### Bước 2 — Đổ tóm tắt Telegram

- Tầng TelegramUI trích snapshot tối thiểu và gọi `SGTelegramInboxAdapter.diffChanges`.
- Gộp cập nhật 100–250 ms, không reload toàn bộ mỗi sự kiện.
- Chuyển tài khoản Telegram phải tách store theo account id; đăng xuất xoá tóm tắt của nick đó.

### Bước 3 — Hiện danh sách chung có kiểm soát

- Chỉ hiện `unifiedSummary` theo quyết định của container.
- Dòng hội thoại dùng avatar/logo nền tảng/nhãn CRM; cuộn phân trang, cell tái sử dụng.
- Bấm Telegram mở chat gốc; Zalo/Facebook mở module riêng.
- Vuốt/nhấn giữ chỉ bật khi hành động thật đã nối; không hiện nút giả.

### Bước 4 — Badge và điều hướng sâu

- Badge tab = badge Telegram gốc + chưa đọc ngoài Telegram, bỏ muted theo chính sách.
- Tìm kiếm, soạn tin, camera, stories, thông báo bấm vào, chuyển tài khoản và khoá app phải quay đúng tab Chat gốc.
- Kiểm tra iPhone thật: mở lạnh, đổi nick, dark mode, chữ lớn, xoay ngang, iPad master-detail nếu hỗ trợ.

## Rủi ro build và cách giảm

- **Dependency vòng:** TelegramUI đã phụ thuộc nhiều module Swiftgram; module hộp thư chỉ phụ thuộc Business Core nên nguy cơ thấp, nhưng adapter app kéo nhiều module có thể tạo vòng. Ưu tiên TelegramUI chỉ phụ thuộc `SGUnifiedInbox` và một giao diện hẹp, không kéo toàn bộ Business App nếu không cần.
- **API nội bộ đổi theo upstream:** không gọi API ChatListUI chưa xác minh; patch nhỏ, đọc đúng nhánh đích trước khi sửa.
- **Layout:** hàng lọc có thể che stories/tìm kiếm hoặc lệch safe area. Làm bước 1 riêng và build/test trước khi hiện danh sách chung.
- **Identity tab:** không thay controller trong mảng tab; giữ `is ChatListController` và `chatListController` nguyên vẹn.
- **Hiệu năng:** diff + batch + phân trang; không quét/sắp xếp toàn bộ ở mỗi tin nếu danh sách lớn, cần đo 1.000–10.000 hội thoại.
- **Dữ liệu:** preview tóm tắt là dữ liệu khách; lưu trữ/xoá theo nick và chính sách riêng tư phải đi cùng tính năng.
- **Badge cộng trùng:** dùng `tabBadge(nativeTelegramBadge:)`; không cộng cả badge gốc lẫn tóm tắt Telegram.

## Điều kiện dừng

Dừng patch TelegramUI và quay lại nghiên cứu nếu một trong các điều sau xảy ra: phải thay `ChatListController` trong mảng tab, phải chèn peer giả vào Postbox, dependency tạo vòng, hàng lọc phá tìm kiếm/stories/tab bar, hoặc build lỗi ở module không liên quan mà chưa rõ nguyên nhân. Khi đó giữ logic module đã test và chờ log/build xanh để đi bước nhỏ tiếp theo.
