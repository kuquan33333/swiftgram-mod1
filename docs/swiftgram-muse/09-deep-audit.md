# 09 — Audit sâu toàn bộ chức năng mới

Ngày audit: 15/12/2026. Phạm vi: toàn bộ tài liệu và code trên nhánh `swiftgram-muse`, đối chiếu kế hoạch với code thật. Không build IPA theo yêu cầu chủ dự án; chủ dự án tự build Codemagic.

## Kết luận tổng

Nền module hoá nhẹ và đúng hướng, logic an toàn đã có, test Linux 54/54. Nhưng hiện tại là **khung tính năng + logic lõi**, chưa phải app dùng khách thật. Ba điểm nghẽn lớn nhất:

1. Dây nối vào app thật: tab Chat chưa tích hợp, dữ liệu chưa chảy từ Telegram/Zalo/Facebook vào hộp thư/CRM.
2. Bền vững: queue, rate-limit, dedupe, takeover, cửa sổ Facebook chủ yếu trong RAM; SQLite mới migration, chưa CRUD.
3. Giao thức thật: Zalo Web chưa transport/listener, Facebook chưa relay/OAuth, AI chưa tự nhận model/kiểm tra key.

Mức hoàn thiện logic ước lượng: Zalo ~25%, Facebook Fanpage ~45%, AI ~55%, Proxy ~60%, Core/Inbox/CRM logic khá nhưng chưa vòng đời thật.

## Đã sửa ngay trong vòng audit này

- Thêm `SGBusinessApp` adapter link đủ module vào app, coordinator dùng chung, nạp dữ liệu vào Business Suite, lưu flags/backup khôi phục.
- Proxy: đổi hồ sơ hoặc gắn lại proxy thì health về unknown; health hết hạn sau 15 phút.
- Facebook: postback gia hạn cửa sổ 24 giờ.
- AI: endpoint ngoài chỉ https, http chỉ localhost.
- Zalo: đã authorized thì không xin QR mới.
- Coordinator: ghi rate-limit khi xếp hàng gửi, nhật ký có trần 500.
- Campaign: đang paused thì không lập job.
- Codemagic: thiếu Xcode đúng bản thì dừng rõ ràng ngay, thêm cache Bazel.

## P0 — phải xong trước khi dùng khách thật

### Tích hợp app
- Tab Chat: adapter tóm tắt Telegram, container bộ lọc Tất cả/Telegram/Zalo/Facebook, badge đa nền tảng, bấm mở đúng nền tảng/nick, vuốt/nhấn giữ/compose.
- Lối vào Business Suite hiện ở trang con Swiftgram; thiết kế chốt là nhóm ở Cài đặt chính dưới Swiftgram Pro/Swiftgram. Cần gắn vào SettingsController gốc hoặc ghi rõ bước tạm.
- Màn hình Business Suite phải thao tác thật: thêm/sửa/xoá khách, nhãn, lịch hẹn, bật/tắt nick, kiểm tra proxy, tạo/dừng campaign, nhập key AI/chọn model/catalog. Hiện chủ yếu hiển thị.

### Dữ liệu bền vững
- SQLite CRUD đầy đủ theo `SGBusinessStore`, serial queue, file protection, busy timeout, integrity check, sao lưu trước migration.
- Schema bổ sung: messages_recent, automation_rules/events, ai_configs, knowledge_items, campaigns/recipients, job_items, sync_state.
- Persist queue có payload, claim/lease/recovery, rate-limit, dedupe, takeover, cửa sổ Facebook. Giết app giữa chừng không gửi trùng, không reset trần ngày.
- Backup xuất ra phải mã hoá bằng mật khẩu; hiện JSON chưa mã hoá.
- Xoá nick phải xoá phiên Keychain và dữ liệu liên quan; cài đè khác chứng chỉ phải cảnh báo sao lưu.

### Zalo Web
- Transport thật một nick: QR, cookie phiên Keychain, WebSocket listener, heartbeat/reconnect backoff, khôi phục phiên, đăng xuất.
- Media/nhóm/danh bạ/lời mời/tìm SĐT/QR/typing/đã xem/thu hồi/reaction theo phase.
- Mọi đường gửi bắt buộc qua cổng proxy + rate limit + giãn cách ngẫu nhiên như người; circuit breaker khi lỗi liên tiếp.
- Lỗi mạng giữ authorized ở trạng thái degraded, chỉ lỗi xác thực rõ mới failed.

### Facebook Fanpage
- Relay webhook xác thực chữ ký, OAuth Page, APNs, lưu cửa sổ/token bền vững.
- Gửi qua hàng đợi/giới hạn/kill-switch chung; private reply đúng một lần theo comment; token hết hạn chuyển Page sang needsLogin.
- Message tag/HUMAN_AGENT, attachment/quick reply/template theo phase.

### AI
- Tự nhận model + kiểm tra kết nối từng hãng khi nhập key, lọc model TTS/embedding/image.
- Phân loại ý định trước AI: khiếu nại, mặc cả sâu, đòi người thật, thiếu dữ kiện → handoff.
- Validator thêm tồn kho, phí, giảm giá %, tổng tiền hợp lệ; không khớp sản phẩm thì hỏi lại.
- Tách bong bóng, độ trễ gõ, cooldown hội thoại, nhật ký AI.

### Proxy
- Transport từng nick nhận session đã gắn proxy từ manager; không còn đường URLSession.shared cho Zalo/Facebook cá nhân.
- Cảnh báo/chặn nhiều nick chung proxy, IP thoát đổi bất thường, quốc gia không khớp.

### Build Codemagic
- Xcode 27.1/macOS 27 có thể không có trên Codemagic công khai; cần máy tự host hoặc hạ pin sau test lại.
- Checkout phải đủ submodule; cache Bazel; đo thời gian từng bước và dung lượng IPA.
- IPA fake-signed/ESign có thể cắt extension/App Group/APNs; checklist sau ký bắt buộc.

## P1 — hoàn thiện vòng tiếp theo

- Gộp khách đa nền tảng có xem trước/xác nhận; validate ID rỗng/ký tự phân tách.
- Consent theo nền tảng/tài khoản/mục đích/nguồn/thời hạn; opt-out sau xếp hàng vẫn chặn lúc gửi.
- Keyword rule có scope/priority/match mode/bỏ dấu tiếng Việt; tin chào, ngoài giờ, chống lặp.
- Campaign lọc nhãn/pipeline, xem trước, chia nick, dừng khẩn cấp, báo cáo trả lời/đơn.
- CSV chuẩn RFC4180, vCard folded lines; VietQR byte-length và validate BIN/tài khoản.
- Hộp thư tìm theo SĐT/nội dung/tên nick, lọc khách nóng/VIP/cần chăm, index cho danh sách lớn.
- Thông báo local khi app còn sống; Fanpage/relay APNs phase riêng.
- Đo baseline IPA/RAM/pin/mở lạnh/cuộn; cấm Business UI/AI vào extension.

## P2 — tối ưu và pháp lý

- Accessibility: Dynamic Type lớn, VoiceOver, giảm chuyển động, chạm 44pt trên iPhone thật.
- Chuỗi giao diện vào hệ thống strings; sửa tên SGAiSummary thành SGAISummary.
- GPL: phân phối IPA kèm mã nguồn; rà soát điều khoản Telegram/Meta/Zalo trước thương mại; trang điều khoản/quyền riêng tư trong app.
- Báo cáo/biểu đồ từ dữ liệu thật, probe proxy endpoint tự host.

## Checklist nghiệm thu tối thiểu

1. Codemagic build xanh, IPA cài được, tab gốc nguyên vẹn, Business Suite mở được không hai thanh nav.
2. Restart không mất dữ liệu, flags, trần gửi, hàng đợi; giết app giữa gửi không trùng.
3. Proxy lỗi/đổi port/hết hạn health: nick dừng, không request IP thật.
4. Zalo QR thật, app gốc vẫn dùng, listener nhận tin, gửi text/ảnh/file đúng nick.
5. Fanpage webhook về dưới 5 giây, trả lời trong 24h, ngoài cửa sổ bị chặn, private reply một lần.
6. AI nhập key tự nhận model, hỏi giá đúng catalog, bịa giá/tồn kho thì handoff, khiếu nại chuyển người thật.
7. Campaign nhóm nhỏ: consent, trần, giãn cách, dừng khẩn cấp, báo cáo khớp.
8. Backup mã hoá khôi phục được; xoá nick xoá phiên; extension/push sau ký kiểm tra rõ.
9. Đo IPA, RAM, pin nền 1 giờ, mở lạnh, cuộn hộp thư lớn so với bản gốc.

## Thứ tự làm tiếp

Link/adapter và lưu trữ bền vững → build Codemagic xanh theo log thật → tab Chat → Zalo transport một nick → AI tự nhận model/handoff → Facebook relay → campaign nhóm nhỏ → tối ưu dung lượng/hiệu năng → nghiệm thu iPhone hằng ngày.
