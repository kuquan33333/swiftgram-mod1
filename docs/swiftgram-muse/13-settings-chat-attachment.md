# 13 — Điểm gắn Business Suite vào Cài đặt chính và hàng lọc tab Chat

Ngày nghiên cứu: 15/12/2026. Phạm vi: staging `swiftgram-muse`, clone cũ sparse (chỉ có `submodules/TelegramUI` và `Swiftgram/`), tài liệu 02/11. Không push, không build IPA, chưa patch TelegramUI.

## Thiết kế đã chốt

- Giữ tab gốc Danh bạ · Cuộc gọi · Chat · Cài đặt + tìm kiếm nổi.
- Tab Chat: hàng lọc Tất cả/Telegram/Zalo/Facebook trên danh sách; dòng hội thoại avatar lớn, huy hiệu nền tảng, hai dòng preview, giờ, pill chưa đọc.
- Tab Cài đặt chính: nhóm **Business Suite** nằm dưới Swiftgram Pro/Swiftgram, mở CRM · Zalo · Facebook · AI. Không bắt người dùng đi Cài đặt → Swiftgram → Business Suite như hiện tại.

## Bằng chứng hiện có

### Cài đặt

- Staging: `SGSettingsUI/Sources/SGSettingsController.swift` là trang con "Swiftgram" (title `.text("Swiftgram")`), đã có section `.business`, disclosure `.businessSuite` mở `sgBusinessSuiteController(data:actions:presentationData:)` với theme thật. Đây là điểm gắn tạm đúng logic, sai vị trí thiết kế.
- Clone cũ: `Swiftgram/SGTelegramUIExtensions/Sources/SGTelegramUIExtensions.swift` mở trang con qua URL route `"settings"` → `sgSettingsController(context:)` và `"pro"` → `makeSGProController`. Tức Swiftgram/Pro là các dòng điều hướng từ màn hình chính, không phải tab riêng.
- Clone cũ sparse **không có** module chứa màn hình Cài đặt chính (`SettingsController` chỉ xuất hiện dạng protocol ở `SharedAccountContext.swift:263,1814-1838` cho chuyển tài khoản). Không thấy khai báo entries của Cài đặt chính, không thấy chỗ chèn section/dòng Swiftgram Pro, không thấy BUILD của module đó.

Kết luận: chưa đủ bằng chứng để patch Cài đặt chính. Đoán tên file/entry/section sẽ lặp lỗi build Codemagic cũ. Điểm gắn đúng khi có code nhánh đích:

1. Đọc module Cài đặt chính trên `swiftgram-muse`: tìm entries chứa dòng Swiftgram Pro/Swiftgram, section của chúng, kiểu entry disclosure và handler chọn dòng.
2. Thêm một disclosure "Business Suite — CRM · Zalo · Facebook · AI" ngay dưới hai dòng đó, cùng icon vuông bo góc/màu như dòng Cài đặt gốc.
3. Handler gọi đúng `sgBusinessSuiteController(data: SGBusinessApp.shared.homeData(), actions: SGBusinessApp.shared.uiActions(), presentationData:)` như điểm tạm hiện tại; giữ điểm tạm hoặc bỏ sau khi điểm chính chạy, tránh hai lối vào lệch dữ liệu.
4. BUILD của module Cài đặt chính thêm dep `//Swiftgram/SGBusinessUI:SGBusinessUI` và `//Swiftgram/SGBusinessApp:SGBusinessApp` theo mẫu `SGSettingsUI/BUILD`; kiểm tra dependency vòng trước build dài.
5. Build một bước riêng, test iPhone: vị trí nhóm, back, dark mode, chữ lớn, chuyển tài khoản Telegram không mất trạng thái Business.

### Tab Chat

Bằng chứng và kế hoạch giữ nguyên ở tài liệu 11: không thay `ChatListController` trong mảng tab, lọc Telegram/Tất cả chưa có nick ngoài dùng danh sách gốc, chỉ hiện danh sách chung khi container quyết định `unifiedSummary`. Clone cũ xác nhận lại `TelegramRootController` giữ `chatListController`, `SharedAccountContext.makeChatListController` trả controller gốc, chuyển tài khoản quét tab theo identity. Vẫn chưa có khai báo ChatListUI/layout header trên nhánh đích nên chưa patch TelegramUI.

## Đã viết ở tầng module vòng này

`Swiftgram/SGBusinessUI/Sources/UnifiedInboxViews.swift` (BUILD thêm dep `SGUnifiedInbox`):

- `SGUnifiedInboxView`: hàng lọc + tìm kiếm + danh sách chung + kéo làm mới + phân trang khi cuộn tới cuối. Refresh giữ lọc/tìm kiếm đang xem, chỉ thay dữ liệu; callback nil thì không giả vờ đã làm mới.
- `SGInboxFilterBar`: chip Tất cả/Telegram/Zalo/Facebook, badge chưa đọc từng lọc, chạm tối thiểu 44pt, trạng thái chọn cho VoiceOver.
- `SGConversationRow`: avatar 56pt, tên, preview hai dòng, giờ kiểu Chat gốc (giờ/Hôm qua/thứ/ngày), pill chưa đọc xám khi muted, ghim/tắt thông báo/cần trả lời/nhãn CRM.
- `SGConversationAvatar` + `SGPlatformBadge`: avatar chữ cái màu ổn định theo tên, huy hiệu Telegram/Zalo/Facebook ở góc, viền nền hệ thống cho sáng/tối. Chưa có ảnh thật vì `avatarCacheKey` là khoá đệm nội bộ, không phải URL; không sao chép logo ảnh của hãng.
- `SGInboxEmptyState`: rỗng theo lọc và rỗng do tìm kiếm, hướng dẫn kết nối tài khoản.
- Bấm dòng trả `SGUnifiedInboxRoute` để tầng tích hợp mở đúng nền tảng/nick; route lỗi định danh Telegram thì không mở bừa.

Đồng điệu gốc: màu/font hệ thống, danh sách plain như Chat, không đổi tab bar, không large title. Chưa ăn theme tuỳ chỉnh Telegram (accent/nền) và chưa refresh tự động khi quay lại màn — tầng tích hợp phải gọi refresh/đẩy container mới.

## Điều kiện patch TelegramUI/Cài đặt chính

Chỉ patch khi đủ cả bốn: (1) đọc đúng file trên nhánh `swiftgram-muse`, (2) thấy khai báo entry/layout cần chạm, (3) dep không vòng theo BUILD thật, (4) build bước nhỏ riêng để lỗi quy được về patch. Thiếu một điều kiện thì giữ UI module + điểm gắn tạm, không đoán API.
