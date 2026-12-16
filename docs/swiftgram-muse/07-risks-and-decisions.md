# 07 — Rủi ro và quyết định cần chốt

## 1. Rủi ro kỹ thuật

| Rủi ro | Mức | Cách giảm |
|---|---:|---|
| Build Telegram-iOS nặng, lâu, dễ lỗi môi trường | Cao | Đo baseline, cache Bazel, build theo mốc, không đổi pin giữa phase |
| Sửa sâu TelegramUI gây xung đột upstream | Cao | Adapter mỏng, module riêng, ít file gốc bị chạm |
| Zalo Web đổi giao thức | Cao | Lõi tách riêng, nhật ký lỗi rõ, cập nhật nhanh, không hứa ổn định tuyệt đối |
| Facebook cá nhân checkpoint/khoá nick | Rất cao | Để phase thử nghiệm sau, ưu tiên Fanpage chính thức |
| iOS giết app nền, mất thông báo/tự trả lời | Cao | Ghi rõ giới hạn, push Telegram/Fanpage, relay khi cần 24/7 |
| ESign cắt extension/App Group/APNs | Cao | Test IPA ký thật sớm, thiết kế suy giảm mềm |
| Nhiều nick tốn pin/RAM | Trung bình | Giới hạn kết nối, tải lười, cache trần, đo pin/RAM từng phase |
| AI bịa giá/chính sách | Cao | Chỉ dùng catalog/kho kiến thức, kiểm tra trước gửi, chuyển người thật |
| Chiến dịch gây khoá nick | Cao | Chỉ khách đã tương tác/đồng ý, trần cứng, giãn cách, dừng khẩn cấp |
| GPL/điều khoản nền tảng | Cao | Rà soát trước thương mại, cung cấp mã nguồn, không mở rộng bypass |

## 2. Quyết định đã chốt trong kế hoạch

- Nhánh: `swiftgram-muse` từ `main`.
- Giao diện: giữ tab Swiftgram mặc định, Chat là hộp thư chung, Cài đặt chứa Business Suite; tab CRM ở thanh dưới là tuỳ chọn mặc định tắt (doc 15).
- Facebook: Fanpage chính thức trước, cá nhân thử nghiệm sau; relay Fanpage chưa deploy.
- Zalo: Web QR, không giả lập điện thoại.
- Proxy Zalo tuỳ chọn: chỉ không proxy khi người dùng chọn rõ cho nick đó. Proxy đã gắn lỗi/chưa khoẻ thì nick dừng, không tự fallback IP thật/không proxy.
- Dữ liệu: Business Suite riêng, không trộn vào Postbox Telegram.
- Hiệu năng/dung lượng: có ngân sách và đo chênh lệch từng phase.

## 3. Quyết định còn mở

Build Codemagic của `82a98ef` đã xanh (slim 78,03 MB / gốc 79,00 MB) nên câu hỏi build baseline đã có đáp án ở mức compile/dung lượng; nghiệm thu iPhone vẫn còn mở. Các quyết định còn lại:

1. Facebook bắt đầu bằng Fanpage nào, khi nào deploy relay/webhook riêng (hiện chưa deploy)?
2. Kênh ký app chính: ESign, TestFlight hay chứng chỉ nhà phát triển riêng?
3. Có cần relay 24/7 hay chấp nhận giới hạn iOS ở bản đầu?
4. Mức tự động hoá mặc định: AI gợi ý để người duyệt, hay AI tự gửi trong phạm vi đã bật?
5. Chính sách giữ lịch sử Zalo/Facebook trong app: 30 ngày, 90 ngày hay lâu hơn?

## 4. Điều kiện dừng

Dừng phase và báo rõ nếu:

- Build không qua hoặc IPA không cài được trên iPhone thật.
- Điểm tích hợp Chat/Cài đặt buộc sửa sâu lõi Telegram ngoài dự kiến.
- Zalo QR/listener không ổn định trên iPhone thật.
- Nick đã gắn proxy mà không fail-closed được (tự fallback IP thật/không proxy), hoặc chạy không proxy khi người dùng chưa chọn rõ.
- Dung lượng/RAM vượt ngân sách mà chưa có cách tối ưu.
- Ký app làm mất push/extension cần thiết cho phạm vi đã hứa.
