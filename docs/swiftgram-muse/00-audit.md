# 00 — Audit dự án trước khi lập kế hoạch

Ngày audit: 15/12/2026. Phạm vi: đọc cấu trúc và tài liệu tại `main`, đối chiếu nhánh `upgrade/business-suite` và ảnh giao diện thật của chủ dự án. Không chạy code dự án, không build, không chạy Actions trong lượt audit này.

## 1. Trạng thái repository

- Repository: `kuquan33333/swiftgram-mod1`.
- `main` tại `ba70f1b1fcca46cd8b0c4f5fbf0f6da923c0caca`.
- Nhánh mới `swiftgram-muse` đã tạo từ đúng commit trên.
- Nhánh `upgrade/business-suite` chứa Business Suite thử nghiệm trước đây, HEAD cục bộ đã biết `a54d7a1`, chưa build IPA/chưa test iPhone.
- Kế hoạch này bắt đầu sạch từ `main`, không tự gộp Business Suite cũ.

## 2. Bản chất dự án

- Fork của Swiftgram, gốc Telegram-iOS.
- App iOS native, Bazel, nhiều module trong `submodules/`, module Swiftgram riêng trong `Swiftgram/`, target app/extension trong `Telegram/`.
- `versions.json`: app 13.1.1, Xcode 27.1, Bazel 9.2.0, macOS 27.
- Build IPA bằng GitHub Actions thủ công hoặc tag `v*`, runner `xcode-27`, timeout 350 phút, cần secrets Telegram API, fake codesigning, bundle `app.swiftgram.mod`.
- README ghi build đầu khoảng 60–120 phút, IPA unsigned để sideload/ESign, extension có thể bị cắt khi ký lại.
- Giấy phép GPL; phân phối IPA phải cung cấp mã nguồn tương ứng.
- Một số mod hiện có chạm điều khoản API Telegram và tính năng Pro. Trước thương mại hoá phải rà soát pháp lý/điều khoản riêng, không mở rộng bypass.

## 3. Cấu trúc chính

### `Telegram/`

Chứa app và extension:

- `Telegram-iOS`
- `NotificationService`
- `NotificationContent`
- `Share`
- `BroadcastUpload`
- `SiriIntents`
- `WidgetKitWidget`
- `Watch`, `WatchApp`

Hệ quả: mọi module dùng chung với extension phải nhẹ và extension-safe. Không đưa CRM/AI/UI nặng vào Notification Service Extension.

### `submodules/`

Chứa phần lớn Telegram-iOS: TelegramCore, TelegramUI, ChatListUI, AccountContext, Display, Postbox, MtProtoKit và hàng trăm module UI/media/calls.

Hệ quả: không sửa sâu lõi Telegram nếu có thể bọc ở tầng adapter. Sửa càng ít file gốc, càng dễ cập nhật upstream và càng ít xung đột.

### `Swiftgram/`

Chứa module riêng của Swiftgram như:

- `SGSettingsUI`: màn hình cài đặt Swiftgram, file chính khoảng 59 KB.
- `SGSimpleSettings`: cài đặt và UserDefaults wrapper.
- `SGTelegramUIExtensions`: mở rộng giao diện chat/menu.
- `SGKeychainBackupManager`: sao lưu Keychain.
- `SGAppGroupIdentifier`, `SGDeviceToken`: App Group và token thiết bị.
- `SGStrings`: chuỗi giao diện.
- Nhiều module nhỏ theo tính năng.

Hệ quả: module mới nên đặt trong `Swiftgram/` theo cùng quy ước, mỗi module có `BUILD` riêng, phụ thuộc một chiều, không tạo vòng phụ thuộc.

### Build và phụ thuộc

- Bazel là hệ build chính, `MODULE.bazel` và lockfile lớn.
- Có Rust/wallet-engine, WebRTC/tgcalls, rlottie, FFmpeg, libvpx, dav1d và nhiều thành phần native nặng sẵn.
- Dung lượng app nền đã lớn do Telegram-iOS. Phần mới phải có ngân sách dung lượng riêng và đo chênh lệch IPA từng phase.
- Không thêm Go bridge, JavaScript runtime, SDK Facebook nặng hoặc thư viện biểu đồ/CRM lớn.

## 4. Giao diện hiện tại từ ảnh thật

Ảnh chủ dự án gửi cho thấy:

- Tab Chat: header Sửa, Chat, nút +, nút soạn tin; danh sách avatar lớn, tên, tin cuối, giờ, chưa đọc, ghim, tắt thông báo.
- Thanh dưới nổi: Danh bạ, Cuộc gọi, Chat, Cài đặt và nút tìm kiếm tròn riêng.
- Cài đặt: hồ sơ ở giữa, Thêm tài khoản, Trang cá nhân, Swiftgram Pro, Swiftgram, Tin nhắn đã lưu, Cuộc gọi gần đây.
- Nhãn SWIFTGRAM ở vùng Dynamic Island.

Kết luận: không đổi thanh tab. Hộp thư chung phải nằm trong tab Chat. Quản trị Business Suite phải nằm trong Cài đặt.

## 5. Điểm tích hợp kỹ thuật đã biết

- Root navigation nằm ở TelegramUI, tab được quản lý theo identity, không giả định chỉ số tab.
- Chat list gốc gắn với AccountContext/Postbox/TelegramCore. Không thể nhét hội thoại Zalo/Facebook giả vào cơ sở dữ liệu Telegram mà không gây rủi ro đồng bộ, chưa đọc, tìm kiếm, sao lưu và cập nhật upstream.
- Cách an toàn: bọc tab Chat bằng container có bộ lọc nền tảng; Telegram dùng danh sách gốc, Tất cả dùng lớp tóm tắt hội thoại chung, Zalo/Facebook dùng danh sách riêng cùng phong cách.
- Cài đặt Swiftgram có điểm mở rộng qua `SGSettingsUI`, nhưng file chính lớn; cần tách module Business Suite riêng, chỉ thêm một dòng/nhóm điều hướng vào màn hình gốc.
- NotificationService dùng TelegramCore/Postbox, không có AccountContext đầy đủ, có giới hạn thời gian và khoá dữ liệu. Chỉ dùng cho thông báo, không làm worker AI.
- Proxy Telegram hiện thiên về phạm vi toàn app; proxy từng nick Telegram cần audit riêng. Zalo/Facebook có thể gắn proxy từng nick ngay từ đầu.
- Keychain/App Group phụ thuộc chứng chỉ ký lại. Push, extension và dữ liệu dùng chung phải test trên IPA ký thật.

## 6. Business Suite cũ: tái sử dụng có chọn lọc

Nhánh `upgrade/business-suite` đã có khung:

- `SGToolsCore`: CRM, Inbox, Automation, Campaign, AI, Worker, Lifecycle.
- Tài liệu kiến trúc, automation, audit và checklist.
- 60/60 test Linux ở checkpoint đã báo, UI parse OK.
- Chưa typecheck/build iOS, chưa IPA, chưa test iPhone.
- Automation Telegram chủ yếu foreground, coordinator toàn app còn pending.
- Inbox cũ lưu theo account/peer kiểu Telegram, chưa có nền tảng, avatar, tin cuối, chưa đọc cho Zalo/Facebook.

Quyết định: chỉ tái sử dụng ý tưởng, mô hình dữ liệu và test sau khi audit từng file. Không cherry-pick toàn bộ nhánh cũ vào `swiftgram-muse`.

## 7. Rủi ro chính

1. Build rất nặng và lâu; mỗi vòng kiểm chứng iOS tốn thời gian.
2. Sửa sâu TelegramUI/TelegramCore dễ vỡ khi cập nhật upstream.
3. Zalo Web và Facebook cá nhân là giao thức không chính thức, có thể đổi và gây khoá nick.
4. iOS không cho app tự chạy nền 24/7 sau khi vuốt xoá; push Zalo/Facebook cá nhân không có đường chính thức.
5. Ký ESign có thể làm mất extension, App Group, APNs hoặc Keychain sharing.
6. GPL và điều khoản Telegram/Meta/Zalo ảnh hưởng cách phân phối/thương mại.
7. Nhiều nick cùng nghe tin có thể tốn pin, RAM và làm app chậm nếu không giới hạn.

## 8. Kết luận audit

Dự án đủ nền để tích hợp, nhưng phải đi theo hướng module hoá nhẹ:

- Giữ Telegram gốc càng nguyên càng tốt.
- Thêm module Swift thuần cho CRM/automation/Zalo/Facebook.
- Hộp thư chung ở tầng tóm tắt và giao diện, không trộn cơ sở dữ liệu.
- Quản trị trong Cài đặt.
- Đo dung lượng, RAM, pin và độ mượt từ phase đầu.
- Build/test iPhone thật sớm, trước khi mở rộng đa nick và chiến dịch.
