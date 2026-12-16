# 15 — Tab CRM tuỳ chọn ở thanh dưới

- Mặc định tắt: giữ nguyên Danh bạ · Cuộc gọi · Chat · Cài đặt.
- Bật trong Business Suite → Hiển thị → "Hiện tab CRM ở thanh dưới".
- Lựa chọn lưu bền vững trong `SGFeatureFlags.crmBottomTab` (UserDefaults
  `sg.business.flags.v1`, dữ liệu cũ thiếu khoá đọc mặc định tắt).
- Bật: thêm tab CRM icon `person.2.fill`, chữ "CRM", badge số khách cần chăm.
- Tắt: chỉ ẩn tab, không xoá dữ liệu CRM/tài khoản/chiến dịch.
- Kill switch hoặc tắt module CRM thì tab tự ẩn.

## Giới hạn gắn tab gốc

Staging chưa có `TelegramRootController` của nhánh đích nên chưa patch mảng
tab gốc. Đã sẵn `sgCRMTabController(...)`, `SGCRMTabDescriptor.shouldShow`
và thông báo `sgCRMTabPreferenceChanged`. Khi gắn thật: root chỉ thêm/bỏ
controller CRM theo lựa chọn, giữ nguyên identity các tab gốc (đặc biệt
ChatListController), không dựng lại toàn bộ tab, test chuyển tài khoản,
khoá app, badge, dark mode, chữ lớn trên iPhone.
