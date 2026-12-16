# 01 — Sản phẩm, phạm vi và chức năng

## 1. Định vị

Swiftgram Muse là bản Swiftgram mở rộng cho bán hàng/chăm sóc khách hàng đa nền tảng. Telegram vẫn là lõi gốc của Swiftgram. Zalo và Facebook là các module gắn thêm, dùng chung hộp thư, CRM, automation và proxy manager.

Người dùng chính:

- Chủ shop/nhân viên bán hàng dùng nhiều nick Zalo, Telegram và Fanpage.
- Người cần trả lời nhanh, không bỏ sót khách, có AI hỗ trợ nhưng vẫn kiểm soát được.
- Người dùng Swiftgram hiện tại, không muốn đổi thói quen giao diện.

## 2. Nền tảng và thứ tự ưu tiên

### Telegram — lõi gốc

- Giữ toàn bộ chức năng Swiftgram/Telegram hiện có.
- Đa tài khoản Telegram theo cơ chế Swiftgram.
- Hội thoại Telegram xuất hiện trong hộp thư chung và mở bằng màn hình chat gốc.
- CRM/automation gắn theo tài khoản Telegram và peer.
- Thông báo đẩy Telegram giữ nguyên nếu quyền ký app và extension còn đủ.

### Zalo Web — module chính thứ hai

- Đăng nhập bằng QR, xác nhận trong app Zalo gốc.
- Phiên Web riêng, cookie lưu Keychain.
- Nghe tin, gửi tin, ảnh, video, file, sticker, vị trí, danh thiếp theo khả năng lõi.
- Danh bạ, nhóm, lời mời kết bạn, tìm bạn theo số điện thoại/QR theo khả năng lõi.
- Mỗi nick Zalo có hàng đợi gửi, giới hạn và trạng thái riêng; proxy là tuỳ chọn theo nick — chỉ không proxy khi người dùng chọn rõ "Không dùng proxy".
- App Zalo gốc vẫn là thiết bị chính; không giả lập đăng nhập điện thoại.

### Facebook Fanpage — đường chính thức

- Kết nối Page qua Meta Messenger Platform/webhook.
- Nhận tin, trả lời, private reply theo chính sách Meta, cửa sổ nhắn tin 24 giờ.
- CRM và AI dùng chung với Telegram/Zalo.
- Cần relay/webhook để nhận sự kiện ổn định và gửi thông báo đẩy về app. Trạng thái hiện tại: relay Fanpage **chưa deploy**, nên chưa hứa nhận webhook/push Fanpage thật.

### Facebook cá nhân — thử nghiệm sau

- Chỉ cân nhắc sau khi Zalo và Fanpage ổn định.
- Giao thức không chính thức, cookie phiên, mã hoá đầu cuối và nguy cơ checkpoint/khoá nick cao.
- Không lấy làm nền thương mại chính, không hứa ổn định như Fanpage.

## 3. Chức năng theo module

### 3.1 Hộp thư chung

- Lọc: Tất cả, Telegram, Zalo, Facebook.
- Lọc phụ: chưa đọc, chưa trả lời, khách nóng, VIP, cần chăm hôm nay, theo tài khoản.
- Mỗi dòng: avatar, logo nền tảng nhỏ, tên, tin cuối, giờ, chưa đọc, ghim, tắt thông báo, nhãn CRM.
- Tìm kiếm theo tên, số điện thoại, nội dung, nhãn, tài khoản.
- Vuốt: ghim, tắt thông báo, đánh dấu đã đọc, gắn nhãn, lưu trữ, xoá theo quyền từng nền tảng.
- Badge tab Chat là tổng chưa đọc cần xử lý, không cộng mù mọi nhóm ồn.
- Bấm hội thoại mở đúng màn hình chat của nền tảng và đúng tài khoản gửi.

### 3.2 Màn hình chat

- Telegram: dùng màn hình gốc, chỉ thêm lối vào CRM/AI ở vị trí không phá composer.
- Zalo/Facebook: màn hình chat theo phong cách Telegram.
- Header hiện nền tảng, nick đang dùng, trạng thái hoạt động.
- Nhãn khách, điểm khách, lịch sử mua, nút mở CRM.
- AI gợi ý trả lời: gửi luôn, sửa, tạo đơn, chuyển người thật.
- Mẫu trả lời nhanh, sản phẩm, VietQR, lịch hẹn, ghi chú.
- Trạng thái gửi/nhận/đã xem theo dữ liệu thật từng nền tảng, không tự suy diễn.

### 3.3 CRM

- Hồ sơ khách gộp theo người, nhưng vẫn tách nguồn Telegram/Zalo/Facebook và tài khoản liên hệ.
- Pipeline: mới, tiềm năng, đang tư vấn, đang chốt, đã mua, VIP, ngừng chăm sóc.
- Nhãn, ghi chú, điểm khách, lịch hẹn, nhắc việc, lịch sử chăm sóc.
- Đơn hàng, sản phẩm, thanh toán VietQR, trạng thái giao hàng.
- Nhập/xuất CSV, TXT, vCard, XLSX; xem trước, báo lỗi từng dòng, chống trùng.
- Sao lưu/khôi phục có mã hoá, xuất báo cáo.
- Opt-out và đồng ý nhận tin theo từng mục đích.
- CRM mở từ Business Suite trong Cài đặt; tab CRM ở thanh dưới chỉ là tuỳ chọn, mặc định tắt (doc 15).

### 3.4 Tự động hoá và AI

- Tin chào khách mới, trả lời ngoài giờ, từ khoá, hỏi giá, hỏi sản phẩm, ship, tồn kho, bảo hành, khiếu nại.
- AI chỉ dùng kho kiến thức, bảng giá và tồn kho shop cung cấp; không bịa giá/chính sách.
- Giọng trả lời tự nhiên, ngắn, tách bong bóng khi phù hợp, có độ trễ gõ phím hợp lý.
- Chuyển người thật khi khách khiếu nại, mặc cả sâu, AI không chắc hoặc khách yêu cầu.
- Manual takeover: người thật đã trả lời thì AI dừng theo hội thoại trong thời gian cấu hình.
- Giờ làm việc, giới hạn theo nick, cooldown, chống lặp, chống trả lời chính mình/bot.
- Nhật ký AI: tin đến, quyết định, nội dung đã gửi, lỗi, lý do bỏ qua.
- Nhà cung cấp AI: OpenAI, Gemini, OpenRouter, DeepSeek, Claude, endpoint tương thích; chỉ nhập API key, tự nhận model khả dụng và kiểm tra kết nối.

### 3.5 Chiến dịch

- Gửi cho khách đã từng tương tác/đồng ý, lọc theo nhãn, pipeline, nền tảng, tài khoản.
- Xem trước danh sách, mẫu tin cá nhân hoá, lịch gửi, khung giờ, giãn cách, trần ngày.
- Chia tải theo nick có kiểm soát, không tự đổi nick/IP để né giới hạn.
- Dừng khẩn cấp, tạm dừng, tiếp tục, báo cáo gửi/lỗi/trả lời/tạo đơn.
- Mời nhóm, quét nhóm chỉ đọc và gắn nhãn phải có cảnh báo rủi ro, trần cứng và xác nhận trước khi chạy.

### 3.6 Tài khoản và proxy

- Thêm/xoá/bật/tắt tài khoản Telegram, Zalo, Facebook.
- Mỗi tài khoản: phiên, hàng đợi, giới hạn, nhật ký lỗi, trạng thái sức khoẻ; proxy tuỳ chọn theo nick.
- Zalo: người dùng chọn rõ một trong hai — gắn proxy HTTP/SOCKS5, hoặc "Không dùng proxy". Không suy diễn không-proxy từ việc chưa cấu hình/thiếu proxy.
- Proxy HTTP/SOCKS5 cho Facebook khi áp dụng; SOCKS5/MTProto cho Telegram theo khả năng lõi.
- Kiểm tra proxy đã gắn: IP thoát, độ trễ, quốc gia, lần kiểm tra cuối.
- Proxy đã gắn bị lỗi/chưa khoẻ thì nick tự tạm dừng, không tự fallback sang IP thật/không proxy; muốn bỏ proxy phải do người dùng chọn rõ.
- Không xoay IP liên tục. Một nick gắn proxy thì gắn ổn định với một proxy.

### 3.7 Thông báo

- Telegram: thông báo đẩy gốc nếu ký app đủ quyền.
- Zalo/Facebook cá nhân: thông báo local khi app còn sống; không hứa khi vuốt xoá app.
- Fanpage/relay: webhook nhận tin, gửi APNs về app.
- Thông báo theo tài khoản, từ khoá, khách VIP, cuộc gọi và việc cần chăm.
- Không đọc thông báo của app Zalo/Facebook/Telegram gốc.

## 4. Ngoài phạm vi giai đoạn đầu

- Không xây lại Telegram từ đầu.
- Không nhúng nguyên bridge Go/JavaScript nặng vào app.
- Không tự động hoá Facebook cá nhân ở bản thương mại đầu tiên.
- Không hứa App Store duyệt được. Kênh phân phối thực tế là ESign/TestFlight/Ad Hoc tuỳ chứng chỉ.
- Không spam người lạ, không quét và nhắn hàng loạt không đồng ý.
- Không dùng proxy/tài khoản xoay vòng để né khoá.
