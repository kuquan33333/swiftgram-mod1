# 08 — Trạng thái triển khai

Cập nhật: 15/12/2026. Nhánh `swiftgram-muse`. Chủ dự án đã duyệt kế hoạch và giao toàn quyền làm liên tục qua các phase.

## Đã xong ở mức code + test Linux

- Phase 1 Business Core: định danh nền tảng/tài khoản/hội thoại/khách, feature flags, kill switch, consent, manual takeover, rate limit, giờ làm việc, hàng đợi tác vụ, chống trùng, automation decision, schema SQLite, store bộ nhớ.
- Storage: SQLite migration và Keychain wrapper.
- Hộp thư chung: lọc Tất cả/Telegram/Zalo/Facebook, tìm kiếm tiếng Việt không dấu, badge, phân trang, gộp cập nhật.
- CRM/chiến dịch: đơn hàng, VietQR tại máy, chấm điểm khách, lập kế hoạch chiến dịch có consent/trần/giãn cách/chống trùng, coordinator trung tâm.
- Giao diện Business Suite: CRM, Tự động hoá & AI, Tài khoản, Proxy, Chiến dịch & Báo cáo; cầu nối mở từ Cài đặt Swiftgram.
- Proxy manager: gắn theo nick, fail-closed, không fallback IP thật, không xoay IP.
- Zalo Web: máy trạng thái QR, chuẩn hoá tin, hàng đợi gửi, giới hạn, unknown không tự retry. Transport giao thức thật là điểm nối riêng.
- Facebook Fanpage: cửa sổ 24 giờ, chuẩn hoá webhook, private reply, chặn gửi ngoài cửa sổ. Relay/OAuth/Graph API là điểm nối riêng.
- AI engine: cấu hình nhà cung cấp, catalog/giá/tồn kho, kho kiến thức, prompt tối thiểu, kiểm tra giá bịa. Gọi API thật là điểm nối riêng.

Kiểm chứng: **54/54 XCTest Linux Swift 6.2.1, warnings-as-errors**, gồm transport AI/proxy/Facebook và nhập/xuất CSV/vCard. Giao diện SwiftUI và cầu nối điều hướng parse OK.

## Chưa chứng minh, không được báo là đã xong

- Chưa build Bazel/iOS, chưa có IPA, chưa test iPhone thật.
- Chưa nối giao thức Zalo Web thật và relay/webhook Facebook thật. Transport AI HTTP, probe proxy URLSession và Facebook Graph đã code, cần test thiết bị/mạng thật.
- Tab Chat gốc chưa bọc bộ lọc nền tảng trong TelegramUI; logic hộp thư chung đã có, điểm nối giao diện chat list cần build iOS để kiểm chứng an toàn.
- Push/APNs/App Group/Keychain sau ký ESign chưa kiểm chứng.
- Dung lượng IPA/RAM/pin chưa đo baseline.

## Việc tiếp theo theo thứ tự

1. Chủ dự án tự build Codemagic bằng `codemagic.yaml`, sửa lỗi typecheck/link theo log build, đo dung lượng IPA.
2. Cài iPhone thật, kiểm tra Cài đặt → Business Suite và không phá tab cũ.
3. Nối Zalo Web transport thật một nick + proxy, test với nick của chủ dự án.
4. Bọc tab Chat bằng bộ lọc nền tảng sau khi build xanh.
5. Nối AI API thật, Facebook Fanpage relay, chiến dịch nhóm nhỏ.
6. Tối ưu dung lượng/hiệu năng và nghiệm thu hằng ngày.
