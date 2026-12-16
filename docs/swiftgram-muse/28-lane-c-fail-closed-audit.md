# 28 — Lane C: audit fail-closed, provider và số liệu giả

Bổ sung ở staging ngày 16/12/2026. **Chưa push, chưa build IPA/Codemagic,
chưa nghiệm thu iPhone.** Tài liệu này chỉ ghi phần đã sửa trong staging
và bằng chứng Linux/parse/preflight; không thay thế build iOS hay test
thiết bị thật.

## Lỗi đã sửa

1. **Cờ module Zalo/Fanpage không bao giờ bật.** Cờ mặc định tắt và không
   có công tắc UI, nên automation/campaign Zalo/Fanpage bị chặn dù đã kết
   nối. Nay kết nối thành công, tạo campaign, hoặc mở app với nick/Page
   còn tồn tại sẽ bật đúng module; kill switch vẫn thắng và Facebook cá
   nhân thử nghiệm không tự bật.
2. **Consent/opt-out chưa kiểm tra lại lúc gửi.** Job campaign/automation
   nằm hàng đợi lâu vẫn có thể gửi sau khi khách thu hồi đồng ý, bật kill
   switch, tắt module/AI/rule, tài khoản bị dừng hoặc proxy hỏng. Nay cả
   Zalo, Fanpage và Telegram đều có cổng theo từng job sau claim nhưng
   trước mạng; cổng đóng thì job sang `paused` với
   `send-gate-closed`, không gọi transport/sender. Campaign kiểm tra lại
   khách, identity đúng nick/người nhận và consent campaign; automation
   kiểm tra cờ automation/AI/rule và consent reply khi có khách.
3. **Campaign proxy gate cho Zalo chưa cấu hình đi qua.** Nick chưa chọn
   proxy và chưa chọn rõ Không dùng proxy, hoặc assignment lệch hồ sơ,
   nay bị chặn ngay từ enqueue. Campaign Zalo/Fanpage cũng được drain ngay
   như Telegram thay vì chờ sự kiện khác.
4. **Encode safety state lỗi xoá dữ liệu cũ.** `setSafetyValue` không còn
   biến lỗi encode thành xoá consent/proxy/rate-limit cũ.
5. **Consent và AI key báo lưu/đã kết nối giả.** Lưu consent phải đọc lại
   khớp mới báo thành công. AI chỉ hiện đã kết nối khi Keychain thật sự có
   key; lưu key và đọc lại trước khi lưu cấu hình. Số AI trả lời/chuyển
   người thật hôm nay lấy từ automation log thay vì luôn bằng 0.
6. **Đổi mật khẩu proxy ghi đè trước khi validate và giữ health cũ.** Nay
   validate hồ sơ trước, ghi/đọc lại Keychain, khôi phục mật khẩu cũ nếu
   manager từ chối, và mật khẩu đổi thật thì xoá health/pin để probe lại.
7. **Báo cáo campaign replies/orders luôn bằng 0.** Nay tính attribution
   quan sát được: khách đã nhận campaign, hội thoại đúng nick có hoạt động
   mới hơn job và còn cần trả lời/chưa đọc; đơn không huỷ của đúng khách
   tạo trong 30 ngày sau job đầu. Đây là attribution vận hành, không phải
   bằng chứng nhân quả tuyệt đối.
8. **Request mang token/key dùng `URLSession.shared`.** Relay/OAuth, đăng
   ký push, Graph API và AI transport nay dùng session ephemeral riêng,
   tắt cookie/cache, chặn redirect đổi host/hạ https và giới hạn kích
   thước response.
9. **Avatar/thumbnail tải thẳng CDN bằng IP thật.** Provider nay nhận cả
   tóm tắt hội thoại để biết đúng nick. Zalo tải qua cùng cấu hình proxy
   của nick hoặc lựa chọn Không dùng proxy đã ghi rõ; chưa chọn/proxy lỗi
   thì không tải. UI không còn `AsyncImage` fallback; thiếu provider/cache
   thì hiện chữ cái đầu/placeholder. Ảnh tải nền có trần 2 MB avatar,
   5 MB thumbnail, kiểm tra content-type và vào media cache có trần.
10. **Migration backup best-effort và wipe sót backup cũ.** Backup trước
    migration lỗi/rỗng thì migration dừng. Wipe xoá mọi
    `<db>.pre-v*.bak` và báo lỗi nếu còn file.
11. **Xoá nick/khách và retention sót dữ liệu.** Xoá nick dọn thêm
    chat-history, group invite, rate-limit automation và phần tương ứng
    trong automation state/tasks/log. Xoá khách dọn chat-history đúng hội
    thoại và automation blob của khách. Retention xoá chat-history/group
    invite log không cập nhật trước cutoff.
12. **Hai lỗi logic lộ ra khi chạy toàn bộ test Linux.** Danh sách sản
    phẩm sắp tên theo locale thay vì collation nhị phân của SQLite
    (`Áo` trước `Quần`). Kỳ vọng test VietQR được sửa đúng độ dài byte:
    `Cảm ơn bạn` là 15 byte UTF-8 nên trường là `62190815...`, không phải
    `62200816...`.

## Kiểm chứng đã chạy

- Harness SwiftPM ở `/tmp/sg-lane-c`, Swift 6.2.1 Linux, symlink tới
  staging; SQLite shim ở `/tmp/sg-connector-app`.
- Lần chạy toàn bộ đầu tiên: 383 test, 3 failure. Hai failure catalog và
  một failure kỳ vọng VietQR đã sửa như trên.
- Chạy lại 11 test đích gồm test mới Lane C và ba test từng fail: **11/11
  pass**. Chạy lại toàn bộ harness sau sửa: **383/383 test pass**. Test
  mới chứng minh transport/sender không được gọi khi cổng
  gửi đóng, encode lỗi không xoá safety value, đổi credential proxy làm
  mất health/pin, wipe xoá mọi migration backup, xoá nick/khách và
  retention dọn chat/automation data.
- `swiftc -parse` xanh cho các file App/UI đã sửa. Đây chỉ là parse, không
  phải typecheck SwiftUI/UIKit đầy đủ.
- `scripts/swiftgram-muse-preflight.py`: **PREFLIGHT OK**. Preflight vẫn
  báo các file thuộc repo gốc không có trong staging và yêu cầu
  `codemagic.yaml` fail-fast nếu thiếu lúc build.
- Quét lại Business modules: không còn `URLSession.shared` hay
  `AsyncImage` trong code chạy thật (chỉ còn hai comment giải thích không
  dùng shared session); không thấy TODO/FIXME thật, `fatalError` hay
  `try!` trong code chạy thật của các module Business đã quét. `try!` chỉ
  còn trong test fixture.

## Còn thiếu hoặc chưa đủ bằng chứng

### Ngoài code

- Build Codemagic mới cho toàn bộ staging sau commit xanh `82a98ef`, cài
  ESign và nghiệm thu iPhone thật: đăng nhập Telegram, Business Suite,
  tab Chat, Face ID/che đa nhiệm, push, icon, dung lượng IPA và hiệu năng.
- Nick Zalo thật cho QR/session/listener/send/media/danh bạ/nhóm, cả ba
  trường hợp proxy healthy, proxy lỗi/hết hạn và chọn rõ Không dùng proxy;
  kiểm tra IP thoát thực tế, không chỉ logic gate.
- Fanpage thật: deploy relay, khai Meta App/Redirect URI/webhook, App
  Review/quyền nhắn tin, OAuth, poll/ack, APNs và entitlement sau ESign.
- AI provider thật với key/model của từng hãng, chất lượng trả lời,
  catalog/giá/tồn kho và handoff trên thiết bị.
- Connector ngân hàng/vận chuyển của hãng cụ thể: API/key/quyền và đối
  soát dữ liệu thật; bản generic hiện tại không tự chứng minh từng hãng.
- Đo RAM/pin/tốc độ với nhiều nick, khoảng 1.000 hội thoại, cache đầy và
  hàng đợi dài; kiểm tra giới hạn nền iOS khi app bị vuốt đóng.
- Pháp lý/phân phối thương mại, chính sách nền tảng và quyết định kênh
  phát hành.

### Trong code, chưa sửa ở Lane C

- Facebook campaign ngoài cửa sổ 24 giờ vẫn có thể được xếp rồi fail
  `outside-window` lúc gửi; planner/UI chưa lọc hoặc cảnh báo trước theo
  cửa sổ và chưa có đường message tag/opt-in hợp lệ ngoài cửa sổ.
- Zalo service map vẫn chấp nhận host https/wss do server cấp; redirect
  Zalo cần kiểm chứng thêm trên nick thật trước khi áp allowlist cứng để
  không làm hỏng endpoint hợp lệ chưa biết.
- Một số đường lưu UserDefaults/Keychain/storage khác vẫn dùng API không
  trả lỗi; Lane C chỉ sửa các đường an toàn consent/AI/proxy. Cần audit
  tiếp để UI không báo lưu thành công khi DB/Keychain lỗi ở mọi màn hình.
- Xoá toàn bộ dữ liệu vẫn cần kiểm chứng chuỗi Keychain/cache/file staged
  và automation đang chạy dở trên iPhone; Linux chỉ chứng minh phần
  SQLite/backup.
- Avatar thật vẫn phụ thuộc nguồn cấp `avatarCacheKey`; provider đã đúng
  nick/proxy nhưng nếu listener/provider chưa cấp URL avatar thì UI vẫn
  hiện chữ cái đầu.
- Video/audio đến chưa phát trong app, ảnh đến chưa có trình xem phóng
  to, Facebook cá nhân gửi tin/media và ghi âm external chat vẫn chưa hỗ
  trợ; các phần này phải tiếp tục ghi rõ chưa hỗ trợ, không giả lập.
