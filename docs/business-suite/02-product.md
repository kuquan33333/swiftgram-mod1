# 02 — Đặc tả sản phẩm và nghiệm thu

## UX chung
Tab Công cụ native dùng theme, localization VI/EN, dynamic type, VoiceOver, dark mode, iPad; giữ tất cả tab hiện tại kể cả news/ẩn danh bạ-cuộc gọi. Dashboard hiện tài khoản đang chọn, trạng thái local/cloud, số tác vụ, cảnh báo quyền, nhóm công cụ; không dùng số liệu giả trong bản chạy thật. Nếu chưa có dữ liệu: empty state; lỗi có lý do và cách xử lý. Tất cả thao tác có preview, phạm vi, kết quả, lịch sử; mục chưa khả dụng phải hiển thị lý do hoặc ẩn theo flag, không có nút chết. Chat/peer info thêm mở hồ sơ CRM, nhãn, ghi chú, lịch follow-up, mẫu trả lời và AI draft; không thêm overlay làm hỏng composer.

## Danh mục
| ID | Module & yêu cầu | Definition of done (ngoài test native) |
|---|---|---|
| ACC-01 | Quản lý nhiều tài khoản hiện có, lọc, nhóm, trạng thái, chuyển tài khoản, sửa tên/bio/avatar, quản lý phiên/2FA qua UI chính thức | Không lộ token, đúng tài khoản, logout hủy jobs; không bắt reauth vô cớ |
| ACC-02 | Nhập nhiều backup native chính chủ từ Files/ZIP có xác nhận; preview, dedupe, lỗi từng mục; session/TData nghiên cứu định dạng và đường migration được phép | Dữ liệu thử nghiệm, không tải lên cloud, không bỏ qua xác thực. Định dạng không tương thích hướng dẫn login QR/phone; không implement chuyển khóa đăng nhập không được hỗ trợ |
| NET-01 | Proxy Manager SOCKS5/MTProto, nhập TXT/CSV, edit/delete/test kết nối, group, latency, chọn; cấu hình per-account chỉ nếu engine hỗ trợ | Parser chống dữ liệu lỗi, password Keychain, trạng thái thật, không tự đổi IP/tài khoản để né khóa; scope global phải hiện rõ |
| CRM-01 | CRUD hồ sơ, nhãn/nhóm, tên, username/peer ID, phone tự nguyện, nguồn, notes, pipeline khách mới/tiềm năng/đang tư vấn/đã mua/VIP, lịch sử, follow-up | Search/filter/sort, merge trùng có preview, revoke consent, delete/export, mở chat đúng account |
| CRM-02 | Nhập CSV/XLSX/TXT/vCard từ Files/iCloud, mapping cột, validate, preview, báo lỗi dòng, xuất CSV/XLSX, backup/restore | CSV quote/BOM/newline; giới hạn kích thước; ZIP traversal/bomb và formula injection; offline; không tự import vào Telegram/iPhone |
| INB-01 | Inbox đa tài khoản theo phạm vi chọn, chưa phản hồi, trạng thái xử lý, nhãn, quick reply, deep link, thông báo follow-up | Hiện hội thoại gốc đúng account; không nhân bản nội dung nhạy cảm mặc định |
| GRP-01 | Group Manager: tìm nhóm/kênh công khai, kiểm tra link, danh sách quản lý, thống kê số thành viên, admin, join/leave nếu quyền API cho phép, tìm nội dung được phép, report | Thống kê tổng hợp, paginated/cancel, quyền admin; không thu gom người lạ/phone ẩn, không vượt giới hạn |
| GRP-02 | Link mời, duyệt join request, welcome, moderation có quyền; lời mời theo yêu cầu/đồng ý, import danh sách tự nguyện, trạng thái và báo cáo | Preview từng đối tượng, opt-out, quyền riêng tư, không cưỡng thêm người hay tự động tiếp cận nhóm lạ |
| CNT-01 | Content Studio: soạn text/rich text, link, emoji, ảnh/video/album/file, poll, button nếu bot hỗ trợ, template, draft, media library, AI viết/sửa/dịch/hashtag | Preview theo destination, quyền đăng, post nhiều kênh/nhóm được phép, sửa/xóa bài có xác nhận, không trùng |
| CNT-02 | Lịch nội dung, lên lịch đăng, lịch lặp có điều kiện runtime, thống kê thực, forward/repost nguồn được phép và attribution | Phân biệt server-scheduled vs local queue; không giả lập view/like; không vượt protected content |
| STY-01 | Story Studio: ảnh/video/caption/link/sticker theo hỗ trợ native, chọn tài khoản/kênh đủ quyền, privacy, thời gian hiển thị, preview, quản lý/edit/delete, lịch và report | Kiểm tra eligibility/premium/boost/quota, quyền privacy từng target, không hứa đăng nền nếu chưa có API/runtime phù hợp |
| CMP-01 | Campaign Studio: nhóm khách đồng ý nhận tin, mẫu cá nhân hóa, text/media, preview, lịch, gửi có xác nhận, pause/cancel, báo cáo sent/error/reply khi đo được | Không gửi người không opt-in, recheck consent lúc thực thi, stop khi Telegram hạn chế, không chuyển account/proxy để né giới hạn; không tự dùng tài khoản khác |
| BOT-01 | Bot Manager: kết nối bot chính chủ có quyền, kiểm tra quyền, cấu hình welcome/away/quick replies, join request | Revoke/detach ngay được, token Keychain/server secret, không log |
| AUT-01 | Rule builder, keyword, welcome, away, follow-up, auto-tag, manual takeover; auto reply foreground; background extension experimental | Chỉ chat đã chọn, chống loop/trùng, pause, lịch hoạt động, không phản hồi bot/service/outgoing mặc định |
| AI-01 | Provider abstraction: OpenAI/Gemini/Claude/DeepSeek/compatible nếu hỗ trợ và được phép; AI viết bài/story/bio/dịch, reply draft, gợi ý nhãn, kế hoạch, report | Opt-in riêng, chỉ dữ liệu được phép gửi, người dùng duyệt mặc định, timeout, hủy, chi phí, không huấn luyện/scrape Telegram data |
| AUT-02 | Native Telegram Business greeting/away; optional Cloud Business Bot xử lý script/AI độc lập iPhone | Quyền chính thức, scope/revoke, không chuyển MTProto session lên server, disclose chi phí; cloud tắt mặc định |
| JOB-01 | Task Center chung: queued/running/scheduled/paused/cancelled/failed/success/unknown; tiến độ và log; resume có kiểm soát | Crash/network recovery, idempotency, không gửi lại khi không biết kết quả, bảo toàn job đúng account |
| ANL-01 | Dashboard theo account/nhóm/campaign, export reports, stats có nguồn và thời gian | Phân biệt accepted/sent/read/reply khi đo được; không hiện số liệu suy diễn; tổng đúng từng trạng thái |
| SEC-01 | Feature flags, opt-in, data protection, retention, backup, kill switch, diagnostics redacted | Off = không background/network mới; revoke/logout dừng; main không thay đổi |

## Ngoài phạm vi
Spam/cold DM từ danh sách quét; invite người không đồng ý; lách flood/ban bằng proxy hay account rotation; nuôi acc/giả tương tác; nhập credential của người khác; tự bỏ qua 2FA/khóa; phá nội dung được bảo vệ. Chức năng nào không được Telegram/iOS hỗ trợ phải ghi unsupported/conditional, không giả thành công.
