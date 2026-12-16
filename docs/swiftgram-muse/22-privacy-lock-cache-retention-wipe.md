# 22 — Quyền riêng tư: khoá Face ID, che đa nhiệm, trần cache, retention, xoá toàn bộ

Bổ sung ở staging, chưa push/build IPA, chưa test iPhone.

## Tính năng

1. **Khoá Business Suite bằng Face ID/Touch ID/mật mã máy**
   (`SGBusinessPrivacyManager`, LocalAuthentication guard `canImport`).
   Cổng khoá ở `SGBusinessSuiteRootView` nên cả lối vào từ Cài đặt lẫn
   tab CRM đều phải xác thực. Bật/tắt khoá đều phải xác thực trước;
   máy chưa đặt mật mã thì không cho bật. Khoá lại sau khi rời app:
   ngay lập tức / 1 / 5 / 15 phút. Dùng `deviceOwnerAuthentication`
   (sinh trắc trước, mật mã máy dự phòng), không tự chế mã PIN.
   Quyết định khoá thuần logic ở `SGPrivacyPolicy` (Core, test Linux),
   gồm cả trường hợp đồng hồ máy bị chỉnh lùi.
2. **Che màn hình đa nhiệm**: lớp phủ UIKit trên cửa sổ chính ngay khi
   `willResignActive` (trước lúc iOS chụp ảnh app switcher) + lớp che
   SwiftUI theo `scenePhase` trong Business Suite. Mặc định bật, tắt
   được trong Quyền riêng tư & dữ liệu; đang bật khoá thì luôn che.
3. **Cache avatar/media trần 100–200MB** (`SGMediaCacheStore`, thư mục
   Caches `sg-business-media`): tên tệp SHA-256 của khoá (không lộ URL),
   LRU theo thời gian dùng gần nhất, tệp đơn lẻ vượt trần bị từ chối,
   đổi trần dọn ngay, mở app dọn về trần. Avatar hộp thư chung đi qua
   provider cache của tầng app; khi đã có provider, giao diện không
   tải thẳng bằng AsyncImage/URLCache không trần nữa.
4. **Retention lịch sử 30/90 ngày** (mặc định giữ tất cả): chỉ xoá tóm
   tắt hội thoại không ghim, nội dung/người nhận/lỗi của tác vụ đã kết
   thúc (succeeded/failed/cancelled — giữ hàng + khoá chống gửi trùng
   để lập lại campaign không gửi lại cho khách cũ) và nhật ký vận
   hành quá hạn. Không xoá hồ sơ khách, đơn
   hàng, lịch hẹn, đồng ý nhận tin, tài khoản, proxy; tác vụ
   unknown/deadLetter giữ lại chờ xử lý tay. Chạy khi mở app, khi đổi
   lựa chọn và khi bấm Dọn lịch sử ngay (báo đúng số đã xoá).
5. **Xoá toàn bộ dữ liệu Business**: phải gõ `XOA DU LIEU`. Dừng
   listener Zalo + kill switch, gỡ/xoá proxy trong bộ nhớ, xoá mọi bảng
   SQLite Business (secure_delete + checkpoint + VACUUM + xoá bản sao
   lưu migration `.pre-v2.bak`), mọi khoá UserDefaults `sg.business.*`,
   mọi bí mật Keychain service Business (cookie/khoá Zalo, token
   Fanpage, khoá relay, mật khẩu proxy, API key AI), cache ảnh và
   trạng thái trong bộ nhớ (hộp thư, cờ, luật, cài đặt quyền riêng tư
   về mặc định). Không xoá Telegram gốc, dữ liệu trên Zalo/Facebook/
   relay/AI và tệp sao lưu người dùng tự giữ nơi khác.

## Kiến trúc

- `SGBusinessCore/Sources/Privacy.swift` — cài đặt, chính sách
  khoá/che, chính sách LRU, retention, kế hoạch xoá: thuần Foundation,
  test Linux (`PrivacyTests`).
- `SGBusinessStorage/Sources/MediaCache.swift` — cache tệp + SHA-256
  thuần Swift; `BusinessStorage.swift` thêm `pruneHistory`,
  `wipeAllBusinessData`, `SGBusinessKeychain.deleteAll`
  (`PrivacyStorageTests`).
- `SGBusinessApp/Sources/PrivacyApp.swift` — manager xác thực/che
  (UIKit + LocalAuthentication guard availability), nối cache/
  retention/xoá vào `SGBusinessApp`, khởi động dọn cache + lịch sử
  (`PrivacyAppTests`).
- `SGBusinessUI/Sources/PrivacyScreens.swift` — màn hình Quyền riêng
  tư & dữ liệu + xác nhận xoá; cổng khoá/lớp che ở
  `SGBusinessSuiteRootView`; mục vào ở trang chủ Business Suite.

## Cần kiểm chứng khi build/iPhone

- `NSFaceIDUsageDescription`: staging không có Info.plist overlay của
  app gốc, nên `scripts/inject-alternate-icons.py` (hậu xử lý IPA trong
  codemagic, trước slim) bổ sung khoá này vào Info.plist app chính khi
  thiếu/rỗng, giữ nguyên giá trị gốc nếu Telegram đã có, verify read-back
  và fail build nếu vẫn thiếu. Preflight chặn việc gỡ script/bước này.
  Vẫn phải kiểm chứng prompt Face ID thật trên iPhone ở bản build thật.
- Face ID/mật mã, lớp che đa nhiệm và cổng khoá chỉ chứng minh được
  trên iPhone thật; Linux chỉ chứng minh logic quyết định + lưu trữ.
- Lớp vỏ tab Chat (TelegramUI) muốn avatar dùng cache có trần thì cấp
  `avatarImageProvider` từ `SGBusinessApp.cachedAvatarImage(key:)`
  (đổi Data thành UIImage); hộp thư trong Business Suite đã nối sẵn.
- Xoá toàn bộ trong lúc automation đang chạy dở: kill switch + dừng
  listener chặn lượt mới, nhưng một lượt đang chạy có thể ghi nhật ký
  sau khi xoá; chưa có API huỷ chain trong executor.
