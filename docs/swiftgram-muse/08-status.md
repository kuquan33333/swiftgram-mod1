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
  không tự retry, circuit breaker + giãn cách gửi. **Transport mạng thật đã
  code**: QR HTTP, cookie jar từng nick lưu Keychain, getLoginInfo/
  getServerInfo, khôi phục phiên, WS listener/ping/reconnect, sendText
  1-1/nhóm, mọi request qua URLSession gắn proxy fail-closed; mock test
  xanh, chưa gọi mạng thật/chưa test iPhone.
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
- **Zalo transport thật**: đã code theo docs 12 nhưng chưa kiểm chứng mạng
  thật trên iPhone (server có thể đã đổi giao thức sau zca-js 2.4.0; WS qua
  proxy SOCKS5/HTTP, cookie sống qua restart, hiệu năng crypto thuần cần đo
  thiết bị). Media/danh bạ/nhóm/lời mời chưa nối.
- **Facebook relay/OAuth/APNs**: relay Worker và luồng OAuth/chọn Page/Keychain/
  subscribe trong app đã code ở staging nhưng **chưa deploy relay, chưa khai
  Meta App/Redirect URI, chưa App Review, chưa test iPhone**. APNs tầng app
  đã code: xin quyền, registerForRemoteNotifications, lưu device token,
  đăng ký relay theo Page, nhận push mở đúng hội thoại qua pending route,
  local notification chống trùng khi app còn sống; không chiếm delegate
  thông báo của Swiftgram gốc nên app delegate gốc phải chuyển tiếp
  token/response. Push thật còn chờ entitlement `aps-environment`,
  provisioning/chứng chỉ ký thật và APNs key trên relay; ESign ký lại khác
  team có thể cắt entitlement hoặc lệch môi trường sandbox/production.
- **UI thao tác thật**: đã có thêm/sửa khách, nhập key AI/kiểm tra kết nối,
  tạo/dừng campaign, xuất/nhập backup mã hoá, kết nối Fanpage, xử lý job
  lỗi, và vòng này bổ sung UI proxy đầy đủ (thêm/sửa/xoá/gán-gỡ nick/reset
  ghim IP/cảnh báo dùng chung, mật khẩu Keychain) cùng ghi đồng ý campaign
  theo khách + nick/nền tảng trong form CRM (persist SQLite, thu hồi theo
  nick thắng đồng ý chung, xoá nick/khách dọn consent). Chưa có thêm
  nick/quét QR Zalo trong app; chưa typecheck iOS/Codemagic/iPhone.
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
5. Test Zalo Web transport thật một nick + proxy với nick của chủ dự án trên iPhone.
6. Nối Facebook Fanpage relay/OAuth/APNs, AI API thật trên thiết bị, chiến dịch nhóm nhỏ.
7. Backup mã hoá, tối ưu dung lượng/hiệu năng, nghiệm thu hằng ngày.

## Thiết kế lại giai đoạn 1 (2026-12-16, staging, chưa push/build)

- Điều hướng: bỏ `.id(refreshRevision)` ở trang chủ Business Suite — refresh
  xong lúc đang ở màn con không còn dựng lại cây giao diện/làm mất ngăn xếp,
  back đúng một cấp, giữ trạng thái.
- Tài khoản gộp 3 nền tảng: mục "Tài khoản" có Thêm tài khoản chọn
  Telegram/Zalo/Fanpage, danh sách nick nhóm theo nền tảng; bỏ lối
  "Kết nối Fanpage" riêng ở Vận hành. Telegram hiện ghi rõ đồng bộ ở
  giai đoạn 2, chưa giả vờ đã nối.
- Fanpage: relay/App ID/khoá chuyển vào "Cài đặt nâng cao" thu gọn cuối
  màn; luồng thường chỉ đăng nhập Facebook và chọn Fanpage.
- Business Suite lên Cài đặt chính: chưa làm — clone thưa không có module
  Cài đặt chính của nhánh đích, không đoán API. Lối vào vẫn Cài đặt →
  Swiftgram → Business Suite.
- Kiểm chứng: parse Swift 6.2.1 hai file UI OK, preflight OK. Chưa
  typecheck iOS/Codemagic/iPhone.

## Giai đoạn 4 Nhóm (staging, chưa push) — cập nhật Lane D 16/12/2026, chi tiết doc 18
- Mục Nhóm trong Business Suite: chọn nền tảng + nick, dán link, quét nhóm đã tham gia/thành viên hiển thị, trần mời/ngày (trần cứng 50), xác nhận trước khi mời.
- Lõi an toàn: loại trùng/ID rỗng/đã là thành viên/chưa đồng ý consent mời nhóm/vượt trần; link chỉ nhận https đúng miền (loại miền giả mạo); runner mời từng người, giãn cách, dừng khi lỗi/không rõ kết quả.
- Transport Zalo Web quét/mời đã code theo zca-js 2.4.0 (getlg/getmg-v2/link ginfo/invite v2) qua cổng proxy của nick + mock test; chưa nối provider tầng app, chưa kiểm chứng iPhone/nick thật.
- Telegram group transport chưa viết: staging không có engine gốc để xác minh API. Fanpage/Facebook cá nhân không quét/mời.
