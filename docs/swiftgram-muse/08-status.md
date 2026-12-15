# 08 — Trạng thái triển khai

Cập nhật: 15/12/2026, theo HEAD đã báo **`957cde2`** trên nhánh `swiftgram-muse`
(audit sâu `076ceab`, xem `09-deep-audit.md`). Chủ dự án đã duyệt kế hoạch, giao
toàn quyền làm liên tục qua các phase, và **tự build Codemagic** — Muse chỉ code,
không build IPA. Không gọi là hoàn thiện/thương mại cho tới khi Codemagic xanh +
chủ dự án nghiệm thu trên iPhone thật.

## Đã code + test Linux (implemented, verified ở mức Linux)

- Phase 1 Business Core: định danh nền tảng/tài khoản/hội thoại/khách, feature
  flags, kill switch, consent, manual takeover, rate limit, giờ làm việc, hàng
  đợi tác vụ, chống trùng, automation decision, schema SQLite, store bộ nhớ.
- Storage: SQLite migration + **CRUD nối vào coordinator** (957cde2), Keychain wrapper.
- Persist trạng thái an toàn (staging sau 957cde2, chưa push): migration v2
  bảng `safety_state`; rate-limit/dedupe/takeover (coordinator), cửa sổ
  Facebook/private-replied/needsLogin, circuit/spacing/rate-limit/dedupe
  (Zalo) đều đọc-ghi SQLite, test restart Linux xanh.
- Hộp thư chung: lọc Tất cả/Telegram/Zalo/Facebook, tìm kiếm tiếng Việt không
  dấu, badge, phân trang, gộp cập nhật.
- CRM/chiến dịch: đơn hàng, VietQR tại máy, chấm điểm khách, lập kế hoạch chiến
  dịch có consent/trần/giãn cách/chống trùng, coordinator trung tâm.
- Giao diện Business Suite: CRM, Tự động hoá & AI, Tài khoản, Proxy, Chiến dịch
  & Báo cáo; cầu nối mở từ Cài đặt Swiftgram (`SGBusinessApp` adapter link đủ module).
- Proxy manager: gắn theo nick, fail-closed, không fallback IP thật, không xoay
  IP, health hết hạn/đổi hồ sơ thì về unknown; probe URLSession đã code.
  Profiles/assignments/health/ghim IP thoát persist SQLite qua restart; chặn
  xoá profile đang gắn; generation chống probe cũ ghi đè; IP thoát đổi thì
  dừng nick; factory Zalo ở tầng app bắt buộc proxyGate HTTP/SOCKS5 healthy.
- Zalo Web: máy trạng thái QR, chuẩn hoá tin, hàng đợi gửi, giới hạn, unknown
  không tự retry, **circuit breaker + giãn cách gửi** (957cde2).
  Transport giao thức thật là điểm nối riêng, chưa có.
- Facebook Fanpage: cửa sổ 24 giờ (postback gia hạn), chuẩn hoá webhook,
  **private reply đúng một lần, token hết hạn thì dừng Page** (957cde2), Graph
  transport đã code. Relay Worker + đăng nhập Facebook trong app đã code ở
  staging: ASWebAuthenticationSession → callback relay
  (`/facebook/oauth/callback` chuyển code/state về scheme app) → đổi code qua
  relay → chọn Page → token cất Keychain → subscribe webhook → ngắt kết nối
  xoá token. Chưa deploy relay, chưa test iPhone/Meta App thật.
- AI engine: cấu hình nhà cung cấp, catalog/giá/tồn kho, kho kiến thức, prompt
  tối thiểu, kiểm tra giá bịa, **tự nhận model + kiểm tra kết nối, phân loại ý
  định/handoff, chống bịa giá-tồn kho** (957cde2), HTTP transport đã code.
- Codemagic: `codemagic.yaml` fail-fast (secrets, đúng bản Xcode theo
  `versions.json`, submodule đệ quy, cache Bazel) + preflight chống lặp lỗi
  build cũ (`scripts/swiftgram-muse-preflight.py`, bài học ở `10-codemagic-lessons.md`).
  Preflight đã được tăng cường trong vòng staging sau 957cde2: parse YAML thật,
  trùng khai báo cùng module, import-vs-dep trong BUILD, glob coverage, API mới
  hơn deployment target, bí mật ghi cứng, cổng đúng nhánh `swiftgram-muse`;
  có `--self-test` tự chứng minh bắt được lỗi mẫu. Phần tăng cường này **chưa
  push** tại thời điểm viết dòng này.

Kiểm chứng Linux tại 957cde2: **70/70 test + 4/4 test SQLite, warnings-as-errors**;
preflight báo OK trên 35 file Swift. Giao diện SwiftUI và cầu nối điều hướng mới
parse OK, chưa typecheck bằng Xcode/Bazel.

## P0 còn lại — implemented một phần hoặc chưa verified, không được báo là đã xong

- **Codemagic/iOS/iPhone chưa chứng minh**: chưa build Bazel/iOS, chưa có IPA,
  chưa test iPhone thật. Xcode pin trong `versions.json` có thể không có trên
  Codemagic công khai (cần máy tự host hoặc hạ pin sau test lại).
- **Tab Chat trong TelegramUI**: logic hộp thư chung đã có, nhưng chưa bọc bộ
  lọc Tất cả/Telegram/Zalo/Facebook vào chat list gốc, chưa mở đúng nền
  tảng/nick từ tab Chat. Điểm nối này cần build iOS để kiểm chứng an toàn.
- **Zalo transport thật**: chưa có giao thức Zalo Web thật (QR/cookie phiên,
  WebSocket listener, heartbeat/reconnect, khôi phục phiên). Hiện là máy trạng
  thái + hàng đợi + circuit breaker quanh một transport chưa nối.
- **Facebook relay/OAuth/APNs**: relay Worker và luồng OAuth/chọn Page/Keychain/
  subscribe trong app đã code ở staging nhưng **chưa deploy relay, chưa khai
  Meta App/Redirect URI, chưa App Review, chưa test iPhone**; APNs còn chờ
  entitlement/key sau ký thật.
- **UI thao tác thật**: màn hình Business Suite chủ yếu hiển thị; chưa đủ
  thêm/sửa/xoá khách, thêm nick/quét QR, nhập key AI/chọn model, kiểm tra
  proxy, tạo/dừng campaign ngay trong app.
- **Hàng đợi gửi bền vững**: job có payload nội dung/người nhận/kênh,
  claim nguyên tử có lease trong SQLite, recovery job running quá lease
  sang `unknown` (không tự gửi lại), retry backoff lỗi tạm, dead-letter
  khi hết lượt, idempotency vĩnh viễn kể cả job terminal. Coordinator,
  campaign planner và Zalo queue đã nối job store; test restart/claim
  trùng/ambiguous xanh trên Linux. Chưa chứng minh trên iOS/Codemagic.
- **Encrypted backup**: đã có xuất/nhập mã hoá mật khẩu PBKDF2-HMAC-SHA256
  (mặc định 600.000 vòng) + ChaCha20-Poly1305, metadata/xem trước khôi phục,
  sai mật khẩu hoặc sửa file đều báo lỗi xác thực; backup không chứa bí mật.
  Chưa nối nút xuất/nhập vào giao diện và chưa typecheck iOS/Codemagic.
- Push/APNs/App Group/Keychain sau ký ESign chưa kiểm chứng; dung lượng
  IPA/RAM/pin chưa đo baseline.

## Việc tiếp theo theo thứ tự

1. Hoàn thiện persist trạng thái + UI thao tác thật, test Linux xanh, preflight OK.
2. Chủ dự án tự build Codemagic bằng `codemagic.yaml` trên đúng nhánh
   `swiftgram-muse`, sửa lỗi typecheck/link theo log build thật, đo dung lượng IPA.
3. Cài iPhone thật, kiểm tra Cài đặt → Business Suite và không phá tab cũ.
4. Bọc tab Chat bằng bộ lọc nền tảng sau khi build xanh.
5. Nối Zalo Web transport thật một nick + proxy, test với nick của chủ dự án.
6. Nối Facebook Fanpage relay/OAuth/APNs, AI API thật trên thiết bị, chiến dịch nhóm nhỏ.
7. Backup mã hoá, tối ưu dung lượng/hiệu năng, nghiệm thu hằng ngày.
