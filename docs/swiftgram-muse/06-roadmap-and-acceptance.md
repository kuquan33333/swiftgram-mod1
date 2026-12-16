# 06 — Lộ trình, kiểm thử và nghiệm thu

## Nguyên tắc làm việc

- Làm trên nhánh `swiftgram-muse` từ `main`.
- Mỗi phase có phạm vi, file được chạm, test, bằng chứng và cổng dừng.
- Không báo xong nếu chỉ parse/test Linux. Phải phân biệt: đã code, đã build iOS, đã test iPhone, đã nghiệm thu.
- Test bằng dữ liệu/link/tài khoản thật của chủ dự án khi phase cần.
- Báo tiến độ giữa chừng ở phase dài, không im lặng tới cuối.

## Phase 0 — Audit và baseline

- Audit cấu trúc, điểm tích hợp Chat/Cài đặt, proxy, thông báo, build.
- Đo baseline dung lượng/hiệu năng nếu được duyệt build.
- Chốt phạm vi Facebook Fanpage trước, Facebook cá nhân sau.

Nghiệm thu: tài liệu audit và kế hoạch được duyệt.

## Phase 1 — Nền Business Core

- Mô hình nền tảng/tài khoản/hội thoại/khách/tác vụ.
- SQLite, migration, Keychain wrapper, feature flags, kill switch.
- Test Linux cho core, chống trùng, hàng đợi, giới hạn, consent, takeover.

Nghiệm thu: test core xanh, không chạm giao diện Telegram.

## Phase 2 — Cài đặt và khung Business Suite

- Thêm nhóm Business Suite vào Cài đặt.
- Màn hình rỗng có thật cho CRM, Automation, Tài khoản, Proxy, Chiến dịch.
- Điều hướng, dark mode, Dynamic Type, tiếng Việt.

Nghiệm thu: build iOS, cài iPhone, mở được mọi màn hình, không phá tab cũ.

## Phase 3 — Hộp thư chung Telegram

- Container tab Chat với bộ lọc.
- Lớp tóm tắt hội thoại Telegram, badge, tìm kiếm, mở chat gốc.
- Nhãn CRM cơ bản trên dòng hội thoại.

Nghiệm thu: Telegram vẫn mượt, chưa đọc/ghim/tắt thông báo đúng, đổi tài khoản không nhầm.

## Phase 4 — Zalo Web một nick

- QR login, phiên Keychain, listener, danh sách hội thoại, chat text/ảnh/file.
- Proxy riêng cho nick, trạng thái sức khoẻ, đăng xuất/xoá phiên.
- Thông báo local khi app còn sống.

Nghiệm thu: test iPhone với nick thật, app Zalo gốc vẫn dùng được, proxy lỗi thì nick dừng.

## Phase 5 — CRM và AI trả lời

- Hồ sơ khách, nhãn, ghi chú, lịch hẹn, đơn hàng, VietQR.
- Kho kiến thức, catalog giá, kết nối AI, gợi ý và tự trả lời có kiểm soát.
- Manual takeover, nhật ký, chuyển người thật.

Nghiệm thu: khách hỏi giá/ship/đặt mua, AI trả đúng dữ liệu shop, không bịa, người thật chen vào thì AI dừng.

## Phase 6 — Đa nick và chiến dịch

- Nhiều nick Zalo/Telegram, hàng đợi và giới hạn riêng.
- Chiến dịch khách đã tương tác, xem trước, lịch, trần, dừng khẩn cấp, báo cáo.
- Quét nhóm chỉ đọc/gắn nhãn có cảnh báo và trần cứng.

Nghiệm thu: chạy thử nhóm nhỏ, báo cáo khớp thực tế, không gửi trùng, dừng được ngay.

## Phase 7 — Facebook Fanpage

- Kết nối Page, webhook/relay, nhận/trả lời, private reply, cửa sổ 24 giờ.
- Đưa Fanpage vào hộp thư chung, CRM, AI, báo cáo.
- APNs qua relay nếu có chứng chỉ phù hợp.

Nghiệm thu: Page thật nhận tin, trả lời đúng cửa sổ Meta, thông báo về app.

## Phase 8 — Tối ưu và phát hành thử

- Đo lại dung lượng, RAM, pin, tốc độ mở/cuộn.
- Dọn cache, dead code, asset, localization.
- Kiểm tra ký ESign/TestFlight, extension, push, App Group, Keychain.
- Tài liệu hướng dẫn, điều khoản, quyền riêng tư, sao lưu.

Nghiệm thu: IPA cài được, dùng thử hằng ngày, lỗi nghiêm trọng bằng 0, giới hạn còn lại ghi rõ.

## Phase 9 — Tuỳ chọn sau

- Relay 24/7 cho Zalo/Fanpage.
- Facebook cá nhân thử nghiệm riêng, cảnh báo rủi ro.
- Android/PC hub nếu iOS nền không đủ.

## Kiểm thử bắt buộc

- Unit test core: định danh, chống trùng, hàng đợi, giới hạn, consent, takeover, migration, import/export.
- Test giao diện: tab Chat, Cài đặt, CRM, tài khoản, automation, dark mode, chữ lớn.
- Test tích hợp: Telegram, Zalo QR, Fanpage webhook, proxy lỗi, mất mạng, đổi nick, đăng xuất.
- Test hiệu năng: mở app, cuộn 1.000 hội thoại, nhiều nick nghe tin, cache đầy.
- Test dung lượng: IPA và từng extension so với baseline.
- Test iPhone thật mỗi phase có giao diện/lõi mới.
