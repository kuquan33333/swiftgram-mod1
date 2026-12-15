# 04 — Dữ liệu, bảo mật và quyền riêng tư

## 1. Phân tách dữ liệu

- Telegram: giữ nguyên Postbox/cơ sở dữ liệu gốc.
- Business Suite: cơ sở dữ liệu riêng, không sửa schema Postbox.
- Zalo/Facebook: lưu tóm tắt hội thoại, tin gần đây cần cho CRM/automation, không sao chép vô hạn lịch sử.
- Media: cache có giới hạn, xoá theo dung lượng/thời gian, không nhân bản media Telegram.

## 2. Lưu trữ đề xuất

- SQLite hệ thống qua lớp mỏng tự viết, không thêm ORM nặng.
- Migration theo phiên bản, có fixture kiểm thử, sao lưu trước migration.
- Giao dịch ngắn, không giữ khoá khi gọi mạng.
- Chỉ mục cho hộp thư, CRM, tác vụ, nhật ký theo tài khoản/thời gian/trạng thái.
- File nhập/xuất xử lý theo dòng/lô, giới hạn kích thước, chống ZIP traversal/bomb và formula injection.

Bảng chính:

- accounts, proxies, conversations, messages_recent
- customers, customer_identities, tags, customer_tags
- notes, appointments, orders, products
- automation_rules, automation_events, ai_configs, knowledge_items
- campaigns, campaign_recipients, jobs, job_items
- consent, audit_log, sync_state

## 3. Bí mật

Lưu trong Keychain:

- Cookie/phiên Zalo, token Facebook, mật khẩu proxy, API key AI, token bot.
- Không lưu bí mật trong SQLite, UserDefaults, log, ảnh chụp lỗi hoặc báo cáo.
- Mỗi bí mật gắn theo tài khoản/nhà cung cấp, xoá khi đăng xuất/xoá nick.
- Không tự chuyển API key cũ sang mọi tài khoản.

## 4. Mã hoá và khoá app

- Dữ liệu nhạy cảm dùng file protection của iOS.
- Sao lưu xuất ra phải mã hoá bằng mật khẩu người dùng đặt.
- Tuỳ chọn Face ID/khoá app cho Business Suite, fail-closed khi xác thực lỗi.
- Khi app vào nền, che nội dung nhạy cảm ở app switcher nếu bật khoá.

## 5. Quyền riêng tư

- Chỉ thu thập dữ liệu cần cho CRM/automation.
- Không quét danh bạ/nhóm để thu thập người lạ ngoài phạm vi người dùng chọn.
- Không gửi dữ liệu khách cho AI khi chưa bật và chưa rõ nhà cung cấp.
- Có xoá khách, xoá nick, xoá toàn bộ Business Suite, xuất dữ liệu.
- Nhật ký không chứa nội dung tin đầy đủ mặc định; chỉ chứa mã, trạng thái, lỗi rút gọn.

## 6. Đồng ý và chống spam

- Chiến dịch chỉ gửi khách đã tương tác hoặc đồng ý theo mục đích.
- Opt-out có hiệu lực ngay, kiểm tra lại lúc gửi.
- Trần gửi cứng theo nick/ngày, giãn cách, khung giờ, dừng khi lỗi liên tiếp.
- Mời nhóm/quét nhóm phải cảnh báo rủi ro và xác nhận riêng.
- Không dùng nhiều nick/proxy để lách giới hạn nền tảng.

## 7. Sao lưu và khôi phục

- Sao lưu CRM, luật, mẫu tin, catalog, cấu hình tài khoản không kèm bí mật mặc định.
- Tuỳ chọn sao lưu phiên phải mã hoá mạnh và cảnh báo rủi ro.
- Khôi phục có xem trước, kiểm tra phiên bản, không ghi đè mù.
- Cài đè ESign khác chứng chỉ có thể mất Keychain/dữ liệu; app phải nhắc sao lưu trước khi đổi chứng chỉ.
