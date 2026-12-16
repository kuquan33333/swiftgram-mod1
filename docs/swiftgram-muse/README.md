# Swiftgram Muse — Kế hoạch xây dựng

Tài liệu này là kế hoạch chi tiết để tích hợp **Zalo Web + Facebook + CRM + tự động hoá AI + proxy đa tài khoản** vào Swiftgram, giữ nguyên trải nghiệm Swiftgram hiện tại. Kế hoạch gốc lập trước khi code; code staging đã triển khai theo các phase, trạng thái thật xem `08-status.md` và bảng còn thiếu ở `18-group-transport-and-gap-table.md`. Build Codemagic của commit đã push `82a98ef` đã xanh (bản slim 78,03 MB, bản gốc 79,00 MB); vẫn chưa gọi là hoàn thiện/thương mại trước nghiệm thu iPhone thật và các phần staging sau commit đó chưa được build đó chứng minh. Relay Fanpage chưa deploy.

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
2. Quản lý nhiều tài khoản, mỗi tài khoản có phiên, giới hạn gửi và trạng thái sức khoẻ riêng; proxy Zalo là tuỳ chọn theo nick (xem nguyên tắc dưới).
3. Dùng CRM chung: khách hàng, nhãn, ghi chú, lịch hẹn, đơn hàng, lịch sử chăm sóc.
4. Bật tự động hoá/AI trả lời theo sản phẩm, giá, tồn kho và kịch bản của shop.
5. Gửi chiến dịch có kiểm soát, xem báo cáo theo từng tài khoản/nền tảng.
6. Vào quản trị từ tab **Cài đặt** hiện có, không phải học lại giao diện.

## Nguyên tắc không đổi

- Giữ nguyên thanh tab mặc định: **Danh bạ · Cuộc gọi · Chat · Cài đặt** và nút tìm kiếm nổi. Tab CRM ở thanh dưới chỉ là tuỳ chọn mặc định tắt (doc 15).
- Tab **Chat** là hộp thư chung.
- Tab **Cài đặt** thêm nhóm **Business Suite** dưới Swiftgram Pro/Swiftgram.
- Proxy Zalo tuỳ chọn: chỉ chạy không proxy khi người dùng chọn rõ "Không dùng proxy" cho nick đó. Nick đã gắn proxy mà proxy lỗi/chưa khoẻ thì nick dừng, tuyệt đối không tự fallback sang IP thật/không proxy.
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
19. [CRM vận hành: đơn hàng, lịch hẹn, catalog, gộp/nhập khách](19-crm-operations.md)
20. [Zalo media/danh bạ/kết bạn/typing-seen](20-zalo-media-friends-typing-seen.md)
21. [Provider tầng app: chat Zalo/Fanpage + Nhóm](21-chat-group-providers.md)
22. [Quyền riêng tư: khoá Face ID, che đa nhiệm, trần cache, retention, xoá toàn bộ](22-privacy-lock-cache-retention-wipe.md)
23. [Transport nhóm Telegram qua engine gốc](23-telegram-group-transport.md)
24. [Listener tin Telegram đến cho automation](24-telegram-inbound-listener.md)
25. [Nối Zalo media transport vào composer/UI chat](25-zalo-media-composer.md)
26. [Media đến trong chat Zalo/Fanpage + composer Fanpage/Telegram](26-incoming-media-fanpage-composer.md)
27. [Connector API ngân hàng & vận chuyển cấu hình được (generic)](27-external-connectors.md)
28. [Lane C: audit fail-closed, provider và số liệu giả](28-lane-c-fail-closed-audit.md)

## Ảnh demo giao diện

Bản demo v2 đã bám giao diện Swiftgram thật:

1. Tab Chat hiện tại thành hộp thư chung Tất cả/Telegram/Zalo/Facebook.
2. Cài đặt hiện tại thêm nhóm Business Suite.
3. Mở chat Zalo trong Swiftgram với nhãn khách, AI gợi ý và hồ sơ CRM.
4. CRM mở từ Cài đặt.
5. Tài khoản & Proxy mở từ Cài đặt.
6. Tự động hoá & Chiến dịch mở từ Cài đặt.

Ảnh demo là định hướng bố cục, không phải bằng chứng chức năng đã chạy.
