# 15 — Tab CRM tuỳ chọn ở thanh dưới

Quyết định hiện tại: tab CRM ở thanh dưới là **tuỳ chọn, mặc định tắt** — không phải tab mặc định và không thay lối vào CRM từ Business Suite trong Cài đặt.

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
khoá app, badge, dark mode, chữ lớn trên iPhone. Build Codemagic xanh `82a98ef` (slim 78,03 MB / gốc 79,00 MB) không tự chứng minh tab CRM gốc đã gắn đúng hay đã nghiệm thu iPhone; không hứa hoàn thành phần này.
