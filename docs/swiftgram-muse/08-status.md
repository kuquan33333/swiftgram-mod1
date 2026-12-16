# 08 — Trạng thái triển khai

Cập nhật: 16/12/2026. Trạng thái hiện tại: build Codemagic của commit đã push
**`82a98ef`** trên nhánh `swiftgram-muse` đã **xanh** — bản slim **78,03 MB**,
bản gốc **79,00 MB** (trong mục tiêu ≤80 MB). Chủ dự án tự build Codemagic và
cài ESign; Muse chỉ code, không build IPA. Build xanh chỉ chứng minh commit đó
compile/đóng gói được, **không** chứng minh nghiệm thu iPhone, transport thật
hay các thay đổi staging sau `82a98ef`. Không gọi là hoàn thiện/thương mại và
không hứa hoàn thành cho tới khi chủ dự án nghiệm thu trên iPhone thật.

Quyết định hiện tại cần khớp mọi tài liệu:

- **Proxy Zalo tuỳ chọn:** chỉ chạy không proxy khi người dùng chọn rõ
  "Không dùng proxy" cho nick đó. Nick đã gắn proxy mà proxy lỗi/chưa khoẻ thì
  nick dừng, tuyệt đối không tự fallback sang IP thật/không proxy.
- **Tab CRM ở thanh dưới tuỳ chọn, mặc định tắt** (doc 15); mặc định vẫn
  Danh bạ · Cuộc gọi · Chat · Cài đặt, CRM mở từ Business Suite.
- **Relay Fanpage chưa deploy** — code staging không đồng nghĩa webhook/OAuth/
  push Fanpage đang chạy thật.
- Giai đoạn đang làm ở staging: thiết kế lại Business Suite, đồng bộ/sender
  Telegram, Nhóm (quét/mời), hộp thư chung tab Chat, CRM vận hành (doc 17–19
  và mục cuối file này); các phần này chưa được build `82a98ef` chứng minh
  nếu nằm ngoài commit đó, và chưa nghiệm thu iPhone.

Phần lịch sử dưới đây ghi theo mốc `957cde2` (audit sâu `076ceab`, xem
`09-deep-audit.md`) để đối chiếu; chỗ nào mâu thuẫn với đoạn trên thì đoạn
trên là trạng thái hiện tại.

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
- Proxy manager: gắn theo nick, không xoay IP, health hết hạn/đổi hồ sơ thì
  về unknown; probe URLSession đã code. Profiles/assignments/health/ghim IP
  thoát persist SQLite qua restart; chặn xoá profile đang gắn; generation
  chống probe cũ ghi đè; IP thoát đổi thì dừng nick. **Quyết định mới:** proxy
  Zalo tuỳ chọn — chỉ không proxy khi chọn rõ "Không dùng proxy"; nick đã gắn
  proxy thì cổng proxy HTTP/SOCKS5 phải healthy, lỗi là dừng, không fallback
  IP thật. (Mô tả cũ "factory Zalo bắt buộc proxyGate healthy" cho mọi nick
  đã hết hiệu lực.)
- Zalo Web: máy trạng thái QR, chuẩn hoá tin, hàng đợi gửi, giới hạn, unknown
  không tự retry, circuit breaker + giãn cách gửi. **Transport mạng thật đã
  code**: QR HTTP, cookie jar từng nick lưu Keychain, getLoginInfo/
  getServerInfo, khôi phục phiên, WS listener/ping/reconnect, sendText
  1-1/nhóm, request qua URLSession theo lựa chọn proxy của nick (gắn proxy
  thì fail-closed, không fallback; không proxy chỉ khi chọn rõ); mock test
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
preflight báo OK trên 35 file Swift. Sau đó build Codemagic của `82a98ef` đã
xanh (slim 78,03 MB / gốc 79,00 MB) — đó là bằng chứng compile/đóng gói của
commit đã push, không thay nghiệm thu iPhone hay kiểm chứng staging sau nó.

## P0 còn lại — implemented một phần hoặc chưa verified, không được báo là đã xong

- **iPhone chưa nghiệm thu**: Codemagic `82a98ef` đã xanh và có IPA slim
  78,03 MB / gốc 79,00 MB, nhưng hành vi trên iPhone thật (đăng nhập Telegram,
  Swiftgram/Pro tiếng Việt, đổi icon, Business Suite, Zalo QR + proxy/không
  proxy chọn rõ) vẫn chờ chủ dự án cài ESign bản slim và test. Thay đổi
  staging sau `82a98ef` cần build mới mới có bằng chứng compile iOS.
- **Tab Chat trong TelegramUI**: logic hộp thư chung đã có, nhưng chưa bọc bộ
  lọc Tất cả/Telegram/Zalo/Facebook vào chat list gốc, chưa mở đúng nền
  tảng/nick từ tab Chat. Điểm nối này cần build iOS để kiểm chứng an toàn.
- **Zalo transport thật**: đã code theo docs 12 nhưng chưa kiểm chứng mạng
  thật trên iPhone (server có thể đã đổi giao thức sau zca-js 2.4.0; WS qua
  proxy SOCKS5/HTTP lẫn chế độ không proxy chọn rõ, cookie sống qua restart,
  hiệu năng crypto thuần cần đo thiết bị; nick gắn proxy lỗi phải dừng chứ
  không fallback). Media/danh bạ/lời mời chưa nối đầy đủ; Nhóm xem doc 18.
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
  nick thắng đồng ý chung, xoá nick/khách dọn consent). UI phải thể hiện rõ
  lựa chọn "Không dùng proxy" tách biệt với chưa cấu hình. Thêm nick/quét QR
  Zalo và hành vi UI trên iPhone chưa nghiệm thu.
- **Hàng đợi gửi bền vững**: job có payload nội dung/người nhận/kênh,
  claim nguyên tử có lease trong SQLite, recovery job running quá lease
  sang `unknown` (không tự gửi lại), retry backoff lỗi tạm, dead-letter
  khi hết lượt, idempotency vĩnh viễn kể cả job terminal. Coordinator,
  campaign planner và Zalo queue đã nối job store; test restart/claim
  trùng/ambiguous xanh trên Linux. Build xanh `82a98ef` không chứng minh
  hành vi hàng đợi trên iPhone thật.
- **Encrypted backup**: đã có xuất/nhập mã hoá mật khẩu PBKDF2-HMAC-SHA256
  (mặc định 600.000 vòng) + ChaCha20-Poly1305, metadata/xem trước khôi phục,
  sai mật khẩu hoặc sửa file đều báo lỗi xác thực; backup không chứa bí mật.
  Luồng xuất/nhập trên iPhone chưa nghiệm thu.
- Push/APNs/App Group/Keychain sau ký ESign chưa kiểm chứng. Dung lượng IPA
  đã đo ở `82a98ef` (slim 78,03 MB / gốc 79,00 MB); RAM/pin trên iPhone chưa đo.

## Việc tiếp theo theo thứ tự

1. Chủ dự án cài ESign bản slim của `82a98ef` (78,03 MB), test iPhone: đăng
   nhập Telegram, Swiftgram/Pro tiếng Việt, đổi icon, Business Suite, Zalo QR
   với cả hai lựa chọn proxy gắn / "Không dùng proxy" chọn rõ, và tab CRM
   mặc định tắt (bật/tắt nếu đã có trong bản đó).
2. Hoàn thiện staging hiện tại — thiết kế lại, đồng bộ/sender Telegram, Nhóm,
   hộp thư chung tab Chat, CRM vận hành — test Linux + preflight, rồi mới
   build Codemagic tiếp theo; không dùng build xanh cũ làm bằng chứng cho
   code staging mới.
3. Test Zalo Web transport thật trên iPhone; xác minh nick gắn proxy lỗi thì
   dừng, không fallback IP thật.
4. Deploy relay Fanpage + khai Meta App/Redirect URI/App Review rồi mới test
   OAuth/webhook/APNs thật (hiện relay chưa deploy).
5. AI API thật trên thiết bị, chiến dịch nhóm nhỏ, backup mã hoá, đo RAM/pin,
   nghiệm thu hằng ngày. Không hứa mốc hoàn thành.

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
- Transport Zalo Web quét/mời đã code theo zca-js 2.4.0 (getlg/getmg-v2/link ginfo/invite v2) theo lựa chọn proxy của nick (gắn proxy lỗi thì dừng, không fallback; không proxy chỉ khi chọn rõ) + mock test; provider tầng app đã nối (doc 21), chưa kiểm chứng iPhone/nick thật.
- Telegram group transport chưa viết: staging không có engine gốc để xác minh API. Fanpage/Facebook cá nhân không quét/mời.

## Giai đoạn staging hiện tại (16/12/2026, chưa nghiệm thu iPhone)

- **Thiết kế lại:** mục Thiết kế lại giai đoạn 1 ở trên (điều hướng, tài khoản gộp 3 nền tảng, Fanpage thu gọn cài đặt nâng cao); Business Suite lên Cài đặt chính chưa làm.
- **Telegram sync/sender + tab Chat:** doc 17 — hộp thư chung có chủ sở hữu ở tầng app, sender Telegram qua engine gốc ở mức adapter/job; lớp vỏ TelegramUI (hàng lọc trong chat list gốc) chưa gắn vì staging thiếu code nhánh đích.
- **Nhóm:** doc 18 + mục Giai đoạn 4 ở trên — lõi an toàn và transport Zalo quét/mời đã code + mock test; provider tầng app đã nối (doc 21), transport Telegram chưa nối, chưa test nick thật. Request Nhóm theo lựa chọn proxy của nick: gắn proxy lỗi thì dừng, không fallback; không proxy chỉ khi chọn rõ.
- **CRM vận hành:** doc 19 — đơn hàng/VietQR, lịch hẹn/nhắc việc, catalog/kiến thức AI, gộp/nhập khách (gồm nhập XLSX thuần Swift) và sao lưu mã hoá v2 gồm đơn/lịch/catalog/VietQR (file v1 vẫn khôi phục được, dữ liệu hiện tại thắng khi trùng mã) đã bổ sung ở staging + test Linux; chưa build IPA cho vòng này, chưa test iPhone. Tab CRM thanh dưới vẫn tuỳ chọn mặc định tắt (doc 15).
- **Zalo media/danh bạ/kết bạn/typing-seen:** doc 20 — transport theo zca-js 2.4.0 local + accessor tầng app theo nick active; chưa gọi mạng thật/iPhone.
- **Khoá app/cache/retention/xoá dữ liệu:** doc 22 — Face ID/mật mã, che đa nhiệm, trần cache, retention tuỳ chọn, xoá toàn bộ; cần `NSFaceIDUsageDescription` ở Info.plist app gốc + test iPhone.
- **Fanpage:** relay chưa deploy; chưa khai Meta App/Redirect URI/App Review, chưa test OAuth/webhook/APNs thật.

## Connector ngân hàng/vận chuyển generic (staging, chưa push/build)

- Chi tiết doc 27: connector cấu hình được (REST poll + hộp thư webhook
  qua relay có kiểm HMAC), endpoint/xác thực/ánh xạ trường/trạng thái do
  người dùng cấu hình, khoá cất Keychain; chưa nối ngân hàng/hãng cụ
  thể nào, không bịa API hãng.
- Nối vào đối soát/vận chuyển hiện có: tiền kéo về vào hộp chờ đối soát
  (không tự gán đơn, chống trùng mã giao dịch), trạng thái vận đơn áp
  theo luật chuyển trạng thái sẵn có; UI cấu hình trong Đơn hàng, đối
  soát & vận chuyển.
- Kiểm chứng Linux Swift 6.2.1: test connector 15/15, harness app+SQLite
  mock transport 13/13, parse UI/app OK, preflight OK. Chưa typecheck
  SwiftUI/Xcode/Codemagic/iPhone, chưa gọi máy chủ thật; cần anh cấp
  tài khoản/API key/quyền từng hãng + relay nếu dùng webhook (doc 27).
