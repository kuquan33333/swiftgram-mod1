# Swiftgram Muse — Kế hoạch xây dựng

Tài liệu này là kế hoạch chi tiết để tích hợp **Zalo Web + Facebook + CRM + tự động hoá AI + proxy đa tài khoản** vào Swiftgram, giữ nguyên trải nghiệm Swiftgram hiện tại. Kế hoạch gốc lập trước khi code; code staging đã triển khai theo các phase, trạng thái thật xem `08-status.md` và bảng còn thiếu ở `18-group-transport-and-gap-table.md`. Chưa gọi là hoàn thiện trước build Codemagic xanh + nghiệm thu iPhone.

## Thông tin nhánh

- Repository: `kuquan33333/swiftgram-mod1`
- Nhánh làm việc: `swiftgram-muse`
- Tạo từ: `main` tại `ba70f1b1fcca46cd8b0c4f5fbf0f6da923c0caca`
- `main` giữ nguyên, không sửa trực tiếp.
- Không merge, không force push, không tag, không release, không chạy GitHub Actions khi chưa được chủ dự án duyệt.
- Nhánh cũ `upgrade/business-suite` là tài liệu/tham khảo kỹ thuật, không tự động gộp vào nhánh này. Mọi phần tái sử dụng phải được audit lại theo từng module.

## Mục tiêu sản phẩm

Một app iPhone duy nhất, nhẹ và mượt, trong đó người dùng:

1. Nhắn tin Telegram, Zalo và Facebook trong cùng tab **Chat** hiện có của Swiftgram.
2. Quản lý nhiều tài khoản, mỗi tài khoản có phiên, proxy, giới hạn gửi và trạng thái sức khoẻ riêng.
3. Dùng CRM chung: khách hàng, nhãn, ghi chú, lịch hẹn, đơn hàng, lịch sử chăm sóc.
4. Bật tự động hoá/AI trả lời theo sản phẩm, giá, tồn kho và kịch bản của shop.
5. Gửi chiến dịch có kiểm soát, xem báo cáo theo từng tài khoản/nền tảng.
6. Vào quản trị từ tab **Cài đặt** hiện có, không phải học lại giao diện.

## Nguyên tắc không đổi

- Giữ nguyên thanh tab mặc định: **Danh bạ · Cuộc gọi · Chat · Cài đặt** và nút tìm kiếm nổi. Tab CRM ở thanh dưới chỉ là tuỳ chọn mặc định tắt (doc 15).
- Tab **Chat** là hộp thư chung.
- Tab **Cài đặt** thêm nhóm **Business Suite** dưới Swiftgram Pro/Swiftgram.
- Không nhét hội thoại Zalo/Facebook giả vào cơ sở dữ liệu chat Telegram.
- Không thêm thư viện nặng nếu hệ thống iOS đã có sẵn khả năng tương đương.
- Không hứa chạy nền 24/7 trên iOS khi chưa có relay. Mọi giới hạn phải ghi rõ trong app.
- Không báo “đã xong” chỉ bằng test Linux. Mỗi phase phải có kiểm chứng build iOS và test iPhone thật theo cổng nghiệm thu.

## Mục lục

0. [Audit dự án trước khi lập kế hoạch](00-audit.md)
1. [Sản phẩm, phạm vi và chức năng](01-product-and-scope.md)
2. [Giao diện và trải nghiệm](02-ui-ux.md)
3. [Kiến trúc và logic toàn dự án](03-architecture-and-logic.md)
4. [Dữ liệu, bảo mật và quyền riêng tư](04-data-and-security.md)
5. [Hiệu năng, dung lượng và build](05-performance-and-size.md)
6. [Lộ trình, kiểm thử và nghiệm thu](06-roadmap-and-acceptance.md)
7. [Rủi ro và quyết định cần chốt](07-risks-and-decisions.md)
8. [Trạng thái triển khai](08-status.md)
9. [Audit sâu](09-deep-audit.md)
10. [Bài học Codemagic](10-codemagic-lessons.md)
11. [Tích hợp tab Chat](11-chat-tab-integration.md)
12. [Transport Zalo Web](12-zalo-web-transport.md)
13. [Điểm gắn Cài đặt/Chat](13-settings-chat-attachment.md)
14. [Automation Executor](14-automation-executor.md)
14. [Checklist pháp lý trước thương mại](14-legal-commercial-checklist.md) (trùng số 14 với file trên, giữ nguyên tên file)
15. [Tab CRM tuỳ chọn ở thanh dưới](15-crm-bottom-tab.md)
16. [Audit điểm gắn hộp thư chung tab Chat](16-chat-tab-attachment-audit.md)
17. [Telegram sender + tab Chat](17-telegram-sender-and-chat-tab.md)
18. [Transport Nhóm + audit docs + bảng còn thiếu theo phase](18-group-transport-and-gap-table.md)

## Ảnh demo giao diện

Bản demo v2 đã bám giao diện Swiftgram thật:

1. Tab Chat hiện tại thành hộp thư chung Tất cả/Telegram/Zalo/Facebook.
2. Cài đặt hiện tại thêm nhóm Business Suite.
3. Mở chat Zalo trong Swiftgram với nhãn khách, AI gợi ý và hồ sơ CRM.
4. CRM mở từ Cài đặt.
5. Tài khoản & Proxy mở từ Cài đặt.
6. Tự động hoá & Chiến dịch mở từ Cài đặt.

Ảnh demo là định hướng bố cục, không phải bằng chứng chức năng đã chạy.
