# 05 — Hiệu năng, dung lượng và build

## 1. Mục tiêu

App nền Swiftgram/Telegram-iOS đã nặng. Phần mới phải nhẹ, không làm chậm mở app, cuộn Chat, mở hội thoại hoặc tăng dung lượng IPA quá mức.

Ngân sách đề xuất, đo trên IPA release arm64:

- Phần code/assets mới tăng tối đa **8–12 MB** dung lượng IPA nén ở bản đầy đủ đầu tiên.
- Không thêm framework động lớn; ưu tiên static library/module Swift nhỏ.
- Không thêm Go, Node, JavaScript runtime, SDK Facebook, thư viện biểu đồ/CRM/ORM nặng.
- Mở app tới danh sách Chat không chậm hơn nền quá 300 ms trên cùng iPhone.
- Cuộn hộp thư 1.000 hội thoại không giật rõ, cập nhật tin mới không tải lại toàn bộ danh sách.
- RAM tăng thêm khi 3 nick Zalo + 1 Fanpage đang nghe: mục tiêu dưới 80 MB so với nền.
- Cache avatar/media Business Suite có trần rõ, mặc định 100–200 MB và tự dọn.

Ngân sách là cổng kiểm tra, không phải lời hứa trước khi đo baseline.

## 2. Đo baseline trước khi code tính năng

Phase đầu phải ghi:

- Dung lượng IPA, dung lượng app sau cài, từng extension.
- Thời gian mở lạnh/mở ấm tới tab Chat.
- RAM khi mở Chat, mở hội thoại, cuộn danh sách dài.
- Pin khi để app nền 1 giờ với số nick mẫu.
- Thời gian build và kích thước cache Bazel.

Mỗi phase báo chênh lệch so với baseline. Vượt ngân sách phải giải trình và tối ưu trước khi đi tiếp.

## 3. Giảm dung lượng

- Dùng SF Symbols, icon vector native, không đóng gói ảnh lớn.
- Không thêm font; dùng font hệ thống.
- Chuỗi giao diện chỉ thêm tiếng Việt/Anh cần thiết, không nhân bản toàn bộ bản dịch.
- Không đóng gói dữ liệu mẫu, catalog, ảnh demo vào app.
- Tách module nhỏ để Bazel chỉ link phần dùng thật; tránh kéo TelegramUI vào core.
- Không đưa Business UI/AI vào NotificationService, Share, Widget, Watch.
- Kiểm tra dead code, asset trùng, localization trùng, thư viện native trùng.
- Release build strip symbol theo quy trình hiện có, giữ dSYM riêng ngoài IPA.
- Chỉ build arm64 cho IPA thật; simulator/debug tách riêng.

## 4. Tối ưu giao diện

- Danh sách hộp thư/CRM dùng cell tái sử dụng, chiều cao ổn định, phân trang.
- Avatar tải bất đồng bộ, cache bộ nhớ/đĩa có trần, huỷ tải khi cell tái sử dụng.
- Không blur/kính mờ nặng trên từng dòng.
- Gộp cập nhật danh sách theo lô, debounce tìm kiếm, không reload toàn bộ khi một tin đến.
- Tìm kiếm dùng chỉ mục, không quét toàn bộ tin nhắn trên main thread.
- Màn hình CRM/báo cáo tải lười, biểu đồ vẽ native đơn giản.

## 5. Tối ưu mạng và listener

- Chỉ khởi động listener cho nick đang bật.
- Giới hạn số kết nối đồng thời; nick ít hoạt động giảm tần suất kiểm tra.
- WebSocket có heartbeat hợp lý, backoff khi lỗi, không reconnect dồn dập.
- Proxy kiểm tra thưa, cache kết quả, không kiểm tra mọi lần mở app.
- Tải lịch sử theo trang, ưu tiên tóm tắt và tin gần đây.
- Media chỉ tải khi mở hội thoại hoặc người dùng yêu cầu, có giới hạn kích thước.

## 6. Tối ưu dữ liệu

- SQLite chỉ mục đúng truy vấn hộp thư/CRM/tác vụ.
- Không lưu toàn bộ lịch sử Zalo/Facebook vô hạn; chính sách giữ tin gần đây cấu hình được.
- Nhật ký automation có trần và tự dọn.
- Ghi dữ liệu theo lô, giao dịch ngắn, không ghi đĩa mỗi sự kiện nhỏ nếu có thể gộp.
- Sao lưu/xuất file chạy nền có tiến độ và huỷ được.

## 7. Build

- Giữ Bazel và workflow hiện có; không đổi pin Xcode/Bazel giữa phase.
- Cache Bazel theo `versions.json` và mã nguồn module.
- Test core Linux nhanh trước, build iOS theo mốc phase, không build IPA sau mỗi sửa nhỏ.
- Mỗi lần build ghi: commit, cấu hình, thời gian, dung lượng IPA, lỗi/cảnh báo.
- Không chạy Actions khi chưa được duyệt. Khi chạy, chạy đúng nhánh `swiftgram-muse`.
- Kiểm tra IPA sau ký ESign: extension còn đủ, push/App Group/Keychain có hoạt động không.
