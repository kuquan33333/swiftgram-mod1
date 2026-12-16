# 02 — Giao diện và trải nghiệm

## 1. Nguyên tắc giao diện

- Bám giao diện Swiftgram trong ảnh chụp thật của chủ dự án.
- Không đổi thanh tab mặc định, không thêm tab AI/Tài khoản ở thanh dưới; riêng tab CRM là tuỳ chọn mặc định tắt (doc 15).
- Người dùng cũ mở app lên vẫn thấy Danh bạ, Cuộc gọi, Chat, Cài đặt và nút tìm kiếm nổi.
- Tính năng mới chỉ xuất hiện ở hai nơi: tab Chat và nhóm Business Suite trong Cài đặt.
- Màn hình con dùng phong cách iOS grouped list: nền xám nhạt, thẻ trắng bo góc, chữ rõ, khoảng chạm tối thiểu 44pt.
- Hỗ trợ dark mode, Dynamic Type, VoiceOver, giảm chuyển động và tiếng Việt là ngôn ngữ chính.

## 2. Thanh tab

Giữ nguyên:

- Danh bạ
- Cuộc gọi
- Chat, badge chưa đọc
- Cài đặt
- Nút tìm kiếm nổi bên phải

Mặc định không thêm tab mới. Người dùng có thể bật tab CRM ở thanh dưới trong Business Suite → Hiển thị (mặc định tắt, tắt thì chỉ ẩn tab, không xoá dữ liệu). AI/Tài khoản/Chiến dịch vẫn là màn hình con mở từ Cài đặt hoặc từ hội thoại; CRM cũng mở được từ Cài đặt khi tab tắt.

## 3. Tab Chat — hộp thư chung

### Header

- Trái: nút Sửa.
- Giữa: Chat.
- Phải: nút + và nút soạn tin.
- Dưới header: hàng lọc Tất cả, Telegram, Zalo, Facebook.
- Hàng lọc cuộn ngang nếu sau này thêm nền tảng; mặc định chọn Tất cả.

### Dòng hội thoại

- Avatar lớn như Telegram.
- Logo nền tảng nhỏ ở góc dưới phải avatar.
- Tên khách/nhóm, biểu tượng tắt thông báo nếu có.
- Tin cuối tối đa hai dòng.
- Giờ, dấu đã gửi/đã xem, ghim, số chưa đọc.
- Nhãn CRM nhỏ: khách nóng, VIP, khách mới, AI đã trả lời, chờ xử lý.
- Nếu nhiều nick cùng nền tảng, hiện tên nick trong nhãn hoặc dòng phụ khi cần.

### Thao tác

- Bấm: mở chat đúng nền tảng/tài khoản.
- Vuốt trái/phải: ghim, đã đọc, tắt thông báo, nhãn, lưu trữ.
- Nhấn giữ: xem trước, mở CRM, tạo lịch hẹn, tắt AI cho hội thoại.
- Nút +: thêm tài khoản Zalo QR, kết nối Fanpage, tạo nhóm theo nền tảng.
- Nút soạn tin: chọn nền tảng, tài khoản gửi, người nhận.

### Trạng thái rỗng/lỗi

- Chưa có Zalo/Facebook: vẫn hiện Telegram bình thường, kèm thẻ gợi ý kết nối.
- Nick mất phiên hoặc proxy đã gắn bị lỗi: hiện cảnh báo ngay trên bộ lọc và trong Cài đặt, không làm trống hộp thư. Nick chọn rõ "Không dùng proxy" không phải lỗi và không hiện cảnh báo proxy.
- Đang đồng bộ: hiện trạng thái nhỏ, không chặn cuộn danh sách.

## 4. Tab Cài đặt — nhóm Business Suite

Giữ nguyên phần trên:

- Hồ sơ, Thêm tài khoản, Trang cá nhân, Swiftgram Pro, Swiftgram, Tin nhắn đã lưu, Cuộc gọi gần đây.

Thêm nhóm **Business Suite** ở dưới:

- CRM khách hàng, kèm số việc cần chăm.
- Tự động hoá & AI, kèm trạng thái đang bật/tắt.
- Tài khoản Zalo / Facebook, kèm số nick.
- Proxy từng tài khoản, kèm số proxy lỗi.
- Chiến dịch & Báo cáo.

Mỗi dòng dùng icon màu, nhãn rõ, giá trị phụ và mũi tên như các dòng cài đặt hiện có.

## 5. Màn hình chat Zalo/Facebook

- Header giống Telegram: quay lại, avatar có logo nền tảng, tên, dòng phụ nền tảng + nick + trạng thái, gọi, CRM.
- Dưới header: nhãn khách, điểm, lịch sử mua.
- Bong bóng tin theo phong cách Telegram.
- Thẻ AI gợi ý nằm trên composer, có thể thu gọn/tắt cho hội thoại.
- Nút AI: Gửi luôn, Sửa, Tạo đơn.
- Thẻ hồ sơ khách rút gọn, bấm mở CRM.
- Composer: +, nhập tin, ghi âm, gửi; mở rộng mẫu nhanh, sản phẩm, VietQR, lịch hẹn.
- Không che mất tin cuối; khi bàn phím mở, danh sách tự cuộn đúng vị trí.

## 6. CRM

- Header quay lại Cài đặt, tiêu đề CRM khách hàng.
- Pipeline bốn ô: Mới, Tiềm năng, Đang chốt, Đã mua.
- Bộ lọc: Cần chăm hôm nay, Khách nóng, VIP, Chưa trả lời, Lịch hẹn.
- Danh sách khách có logo nền tảng, trạng thái, điểm, việc tiếp theo.
- Hồ sơ khách: liên hệ theo từng nền tảng, nhãn, ghi chú, đơn hàng, lịch sử, lịch hẹn, opt-out.
- Nút thêm khách/nhập danh sách ở cuối hoặc nút + trên header.

## 7. Tài khoản & Proxy

- Mỗi tài khoản là một thẻ: logo nền tảng, tên nick, trạng thái, proxy (hoặc "Không dùng proxy" nếu đã chọn rõ), độ trễ khi có proxy, giới hạn gửi, công tắc.
- Thêm/sửa nick Zalo phải chọn rõ gắn proxy hoặc "Không dùng proxy"; không để trạng thái proxy mơ hồ.
- Proxy đã gắn bị lỗi hiện màu cam/đỏ, ghi rõ nick đã tự tạm dừng và không tự chạy bằng IP thật.
- Bấm vào thẻ mở chi tiết: phiên, proxy, kiểm tra kết nối, giới hạn, nhật ký, đăng xuất/xoá dữ liệu.
- Thêm tài khoản: chọn Telegram, Zalo QR, Facebook Fanpage; Facebook cá nhân chỉ hiện khi bật thử nghiệm.

## 8. Tự động hoá & AI

- Thẻ trạng thái AI lớn ở trên: đang hoạt động, số tin đã trả lời, số lần chuyển người thật, công tắc tổng.
- Danh sách luật dạng grouped list: hỏi giá, chào khách, chốt đơn/VietQR, chuyển người thật, giờ làm việc.
- Mỗi luật có phạm vi nick/nền tảng, điều kiện, mẫu/AI, giới hạn và nhật ký.
- Kết nối AI tách riêng: hãng, API key, model tự nhận, kiểm tra kết nối.
- Kho kiến thức và catalog sản phẩm/giá tách riêng, dễ sửa.

## 9. Chiến dịch & Báo cáo

- Thẻ chiến dịch đang chạy: tiến độ, đã gửi, trả lời, tạo đơn, lỗi, nút tạm dừng/dừng.
- Chỉ số: tỉ lệ trả lời, tỉ lệ tạo đơn, doanh thu, khách cần chăm.
- Biểu đồ đơn giản bằng vẽ native, không thêm thư viện biểu đồ nặng.
- Tạo chiến dịch theo bước: đối tượng, nội dung, tài khoản gửi, lịch/giới hạn, xem trước, xác nhận.

## 10. Màu sắc và biểu tượng

- Màu chính theo Swiftgram/Telegram xanh dương.
- Telegram, Zalo, Facebook dùng màu nhận diện riêng cho logo nhỏ và trạng thái.
- Dùng SF Symbols và icon vẽ native; không đóng gói bộ icon ảnh lớn.
- Avatar khách dùng ảnh thật khi có, chữ cái đầu khi chưa tải, không dùng ảnh mẫu nặng.
- Không dùng hiệu ứng kính/blur nặng trên danh sách dài.
