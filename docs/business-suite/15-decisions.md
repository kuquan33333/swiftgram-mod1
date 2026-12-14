# 15 — Decisions (quyết định đã chốt, không mở lại nếu không có bằng chứng mới)

## Sản phẩm / phạm vi

- Local-first, tab Công cụ riêng, giữ nguyên Chats/Contacts/Calls/News/Settings và tùy chọn tab hiện có; feature flag mặc định tắt trước nghiệm thu.
- Chỉ tài khoản chính chủ/ủy quyền, dữ liệu được phép, người nhận đồng ý. Ngoài phạm vi: spam/cold DM, invite người không đồng ý, né flood/ban bằng proxy/account rotation, nuôi acc/tương tác giả, credential người khác, bỏ qua 2FA/khóa, phá nội dung bảo vệ.
- Session/TData: không có đường migration chính thức an toàn đã xác minh → Unsupported; cung cấp đăng nhập QR/phone chính thức và restore backup native Swiftgram. Không trích xuất khóa xác thực.
- Proxy: engine hiện dùng chung toàn app (AccountManager shared data), chưa có per-account đã xác minh → hiển thị rõ scope global, không giả lập riêng từng tài khoản, không cam kết chống khóa.
- Automation local không bảo đảm 24/7 trên iOS: foreground là mode chính; NSE best-effort experimental, tắt mặc định, không cản notification; Telegram Business native khi được hỗ trợ; Cloud Business Bot tùy chọn, tắt mặc định, không bắt buộc VPS, không tự deploy/phát sinh chi phí.
- AI mặc định chỉ tạo draft, người dùng duyệt; auto-send cần opt-in riêng theo phạm vi. API key không vào repo/log/DB thường.

## Kiến trúc / dữ liệu

- SGToolsCore Foundation-only (test Linux), UI/adapter native ở TelegramUI/TelegramCore; core không import UIKit/TelegramCore. Không tạo database/service trùng lặp; tận dụng native engine/Postbox/AccountContext.
- Storage hiện tại (ledger + CRM JSON account-scoped, atomic write, single-process lock, iOS complete file protection + backup exclusion cho CRM) là bước trung gian: không dùng làm DB đa process/NSE khi chưa có bảo vệ phù hợp; migration phải giữ dữ liệu cũ, fail closed khi corrupt/future version, không xóa để nâng cấp.
- Task: không auto-retry khi kết quả remote unknown; phải reconcile bằng receipt/bằng chứng. Trước side effect kiểm tra lại flag/account/capability/permission/consent/review/restriction.
- Import không tự tạo Telegram contact, không tự cấp consent; preview + xác nhận trước khi ghi; chống formula injection, traversal, ZIP bomb, file quá lớn.
- Chưa chốt: thư viện database/XLSX bên ngoài (ưu tiên khả năng sẵn có/pure core có test), chữ ký API native từng phase (audit tại HEAD trước khi gọi), nhà cung cấp cloud (chỉ khi người dùng quyết định).

## Quy trình

- Nhánh duy nhất `upgrade/business-suite`; main bất biến; không force push/tag/release/merge tự động.
- Không Actions giữa các phase; một lượt Actions tổng ở Phase 10 sau audit Phase 9; nếu fail, sửa trên nhánh và báo cáo, không tự chạy lượt hai.
- Checkpoint nhỏ: code + test thật + cập nhật 08/12/13/14/15 + commit/push. Không báo hoàn thành khi mới viết code.
- Repository là nguồn sự thật tiến độ; chat không phải nguồn sự thật.

## NSE automation (2026-12-14)
NotificationService hiện không phụ thuộc SGToolsCore và xử lý thông báo thật qua App Group/Postbox. Không chèn automation vào NSE khi chưa có App Group store dùng chung, khóa Postbox, giới hạn thời gian extension và QA trên iPhone thật. Foreground là mode chính; Telegram Business native và cloud webhook là đường 24/7 hợp lệ; cloud tắt mặc định và không deploy khi chưa được duyệt.

## Telegram Business native (2026-12-14)
Engine có `updateBusinessGreetingMessage/AwayMessage/Hours/Location/Intro` và màn hình native `AutomaticBusinessMessageSetupScreen` trong Settings components. Màn hình đó là component nội bộ, không có API public để mở từ SGBusinessToolsController mà không thêm dependency/module mới. Đường hợp lệ: dùng Settings > Telegram Business gốc cho greeting/away server-side; Business Suite không giả lập. Cloud Business Bot qua Bot API webhook đã nối ở Bot Manager, tắt mặc định, server do owner vận hành.
