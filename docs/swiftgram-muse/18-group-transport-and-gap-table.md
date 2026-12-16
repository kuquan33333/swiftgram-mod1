# 18 — Transport Nhóm (quét/mời) + audit docs + bảng còn thiếu theo phase

Ngày: 16/12/2026. Phạm vi: staging `swiftgram-muse-plan`, Lane D.
Không push, không build IPA. Đối chiếu: toàn bộ `docs/swiftgram-muse/`
(00–16 + README) với code staging hiện tại và zca-js 2.4.0 local
(`chatone-muse/node_modules/zca-js/dist`). Staging không có engine
Telegram gốc (chỉ `submodules/TelegramUI/Sources/AppDelegate.swift`
dạng overlay) nên mọi khẳng định API Telegram đều ghi "chưa xác minh".

## 1. Kế hoạch Nhóm trước vòng này — audit

Đã có: `SGGroupCapabilities`, `SGGroupMember`, `SGGroupInvitePlanner`
(loại trùng/đã là thành viên/chưa đồng ý/vượt trần), UI chọn nền tảng +
dán link + trần ngày, Fanpage/Facebook cá nhân không quét/mời.
Thiếu/lỗi chắc chắn đã sửa vòng này:

| # | Vấn đề | Sửa |
|---|---|---|
| 1 | `validatedGroupLink` dùng `hasSuffix("zalo.me")` nhận cả `evilzalo.me`; `telegram.me` tương tự; nhận link không đường dẫn và có userinfo | Host phải là miền gốc/miền con thật, https, không userinfo, có đường dẫn nhóm; test miền giả mạo |
| 2 | Planner không đếm trùng/ID rỗng; ID rỗng vẫn qua được nếu có consent; trần ngày UI đặt tới 100, không trần cứng | Đếm `skippedDuplicate`/`skippedInvalid`, loại ID rỗng, trần cứng 50/nick/ngày kẹp trong planner |
| 3 | UI không chọn nick (nhiều nick không biết nick nào quét/mời), không danh sách thành viên, không xác nhận trước khi mời, đổi nền tảng giữ nguyên trạng thái cũ | Picker nick, danh sách nhóm/thành viên đã quét, hộp xác nhận hiện số mời/bỏ qua + cảnh báo rủi ro, reset khi đổi nền tảng, trạng thái bận |
| 4 | Consent mời nhóm chưa nối với `SGConsentPurpose.groupInvite` (dễ suy diễn từ consent chiến dịch) | `consentGrantedCustomerIDs(customers:records:account:)` dùng đúng purpose + opt-out/thu hồi của `SGConsentPolicy`; test riêng |
| 5 | Capabilities Telegram ghi quét/mời = true như đã sẵn sàng trong khi chưa có transport/engine để xác minh | Thêm `transportImplemented` (Zalo true = đã code + mock test; Telegram/Facebook false), UI báo rõ chưa nối |

## 2. Transport quét/mời đã bổ sung

### Lõi (`SGBusinessCore/GroupTools.swift`)

- `SGGroupTransport` (một nick): `scanJoinedGroups`,
  `scanMembersByLink`, `scanGroupMembers`, `invite`.
- `SGGroupSummary`/`SGGroupScanResult`: hiện cả `totalMember` nền tảng
  báo và số thành viên hiển thị quét được + cờ `hasMoreMember` —
  không hứa quét đủ, không quét thành viên ẩn.
- `SGGroupInviteRunner`: mời từng người một theo kế hoạch đã xác nhận,
  giãn cách 5 giây, dừng ngay khi bị từ chối/không rõ kết quả/huỷ;
  người chưa rõ kết quả không tự mời lại. Trần ngày + consent đã kẹp
  ở planner trước khi chạy.
- UI (`SGBusinessUI/GroupScreens.swift`) nhận provider từ tầng app:
  transport đúng nick, consent `.groupInvite`, map khách CRM,
  `invitedToday` bền vững, callback ghi báo cáo. Chưa cấp provider
  thì báo chưa nối, không giả vờ. **Dây nối tầng app (`SGBusinessApp`)
  chưa làm vòng này** để tránh xung đột lane khác; hợp đồng provider
  ghi ngay trong doc comment của `SGGroupsView`.

### Zalo Web (`SGZaloWeb/ZaloGroupTransport.swift`) — bằng chứng zca-js 2.4.0

| Việc | Endpoint (dist/apis) | Params/response |
|---|---|---|
| Nhóm đã tham gia | `getAllGroups.js`: GET `{group_poll[0]}/api/group/getlg/v4` | Trả `gridVerMap`; lấy tên/số thành viên tiếp bằng getGroupInfo theo lô 50 |
| Thông tin nhóm/thành viên | `getGroupInfo.js`: POST `{group[0]}/api/group/getmg-v2` | Params `{gridVerMap: JSON {id:0}}`; thành viên hiển thị ở `currentMems` (`models/Group.d.ts`) |
| Quét từ link | `getGroupLinkInfo.js`: GET `{group[0]}/api/group/link/ginfo` | Params `{link, avatar_size:120, member_avatar_size:120, mpage:1}`; chỉ đọc, **không tự tham gia** |
| Mời thành viên | `addUserToGroup.js`: POST `{group[0]}/api/group/invite/v2` | Params `{grid, members, memberTypes:[-1], imei, clientLang}`; `errorMembers` là người bị từ chối |

- Params mã hoá AES bằng secretKey, response giải mã theo
  `utils.js handleZaloResponse` (error_code ngoài → giải mã data →
  error_code trong → data trong), URL gắn `zpw_ver`/`zpw_type` như
  `makeURL`. Base service map chỉ nhận https (qua `apiURL` sẵn có).
- Mọi request đi qua `perform` của `SGZaloWebTransport` (cổng proxy
  fail-closed + cookie jar của nick) qua cầu nối nội bộ nhỏ; file
  transport nhóm không tự mở mạng, không fallback IP thật.
  `SGZaloWebTransport.groupTransport()` cấp bản đúng nick.
- Lỗi: thiếu secretKey/service map/cổng proxy đóng = `notConnected`
  (chắc chắn chưa chạy); server error_code = `rejected`; mất mạng/
  HTTP lỗi/không giải mã được = `ambiguous` (không tự thử lại).
- Mock test `ZaloGroupTransportTests` (8 ca): getlg→getmg, quét link,
  link miền giả mạo không chạm mạng, quét theo ID, mời + errorMembers,
  error_code bị từ chối, fail-closed thiếu khoá/map, cổng proxy đóng.
- Chưa kiểm chứng: request thật trên iPhone/nick thật, server còn
  đúng giao thức zca-js 2.4.0 không, phân trang `mpage` > 1,
  `memberIds` đầy đủ hơn `currentMems` nhưng không tên (chưa dùng),
  rủi ro hạn chế nick khi quét/mời.

### Telegram — chưa xác minh được, không bịa API

Staging không có TelegramCore/ChatListUI/engine gốc nên không kiểm
chứng được API liệt kê nhóm/thành viên/mời của engine. Đã sẵn giao
diện `SGGroupTransport` + UI/planner/runner dùng chung; bản Telegram
chỉ viết khi đọc được code engine trên nhánh đích (nhóm công khai/
đã tham gia, tôn trọng quyền riêng tư, giới hạn nền tảng, flood-wait
phải dừng). Trước lúc đó UI báo transport chưa nối.

### Facebook

Fanpage chính thức không quét/mời thành viên nhóm; Facebook cá nhân
không bật. Giữ nguyên, không transport.

## 3. Audit toàn bộ docs đối chiếu code

- **README** ghi "lượt này chỉ lập kế hoạch, chưa code" và mục lục
  thiếu 14-automation/15/17, nguyên tắc "không tạo tab CRM riêng"
  mâu thuẫn doc 15 (tab CRM tuỳ chọn, mặc định tắt). Đã sửa README.
- **Hai file cùng số 14** (`14-automation-executor.md`,
  `14-legal-commercial-checklist.md`): không đổi tên vòng này vì
  link ngoài staging có thể trỏ tới; mục lục README liệt kê cả hai.
- **08-status** là ảnh chụp tại `957cde2` + các vòng staging sau đó;
  nhiều mục "chưa" đã được các vòng sau xử lý một phần (persist, UI
  thao tác, relay/OAuth/APNs tầng app, automation executor). Đọc
  08-status phải kèm doc 09/14/16/18 và trạng thái lane hiện tại,
  không dùng một mình để kết luận còn thiếu. Vòng này chỉ cập nhật
  mục Giai đoạn 4 Nhóm trong 08-status.
- **09-deep-audit** (15/12) kết luận "khung tính năng" đã cũ một
  phần: transport Zalo/Facebook/AI và persist đã code sau audit;
  ba điểm nghẽn còn đúng ở mức tích hợp app thật + kiểm chứng
  iPhone, không còn đúng ở mức "chưa có transport".
- **12-zalo-web-transport** mục 8 ghi "nhóm, lời mời chưa thiết kế":
  đã bổ sung ở doc 18 này (media/danh bạ/typing/seen gửi đi vẫn chưa).
- **06-roadmap** phase vẫn dùng được làm khung; bảng mục 4 dưới đây
  là trạng thái còn thiếu theo đúng phase đó. Lưu ý tên gọi lệch:
  "Giai đoạn 4 Nhóm" trong 08-status không phải Phase 4 của roadmap
  (Phase 4 = Zalo Web một nick; Nhóm thuộc Phase 6 đa nick/chiến dịch).
- **11/13/16** nhất quán: chưa patch TelegramUI/Cài đặt chính vì
  thiếu code nhánh đích; điều kiện dừng còn nguyên.
- **14-legal** vẫn là cổng chặn thương mại, chưa mục nào được coi
  là xong chỉ bằng code.

## 4. Bảng còn thiếu toàn dự án theo phase (06-roadmap)

Trạng thái: **Code** = đã viết ở staging; **Nối** = đã nối vào app
thật; **Chứng minh** = build/iPhone/tài khoản thật. Thiếu cột nào
ghi rõ cột đó.

| Phase | Đã có (staging) | Còn thiếu |
|---|---|---|
| 0 Audit/baseline | Doc 00/09/16/17 | Baseline dung lượng/RAM/pin trên IPA thật; chốt phạm vi thương mại/pháp lý (doc 14-legal) |
| 1 Business Core | Identity/policy/queue/schema/consent/kill-switch + test; SQLite CRUD/persist safety state | Chứng minh restart/giết app trên iPhone; file protection/integrity trên thiết bị |
| 2 Cài đặt + khung Business Suite | UI module đầy đủ màn hình, lối vào tạm Cài đặt → Swiftgram → Business Suite | Nhóm Business Suite ở Cài đặt chính (thiếu code nhánh đích); build/iPhone: điều hướng, dark mode, chữ lớn, không phá tab cũ |
| 3 Hộp thư chung Telegram | Logic lọc/badge/tìm kiếm, adapter tóm tắt, container + UI lọc, sync nick/danh bạ/hội thoại tầng module | Patch tab Chat gốc (thiếu ChatListUI nhánh đích); mở đúng chat gốc, badge gốc, đổi tài khoản; chứng minh iPhone |
| 4 Zalo Web một nick | QR/cookie Keychain/listener/sendText 1-1+nhóm, proxy fail-closed, transport nhóm quét/mời (doc 18) | Nối UI nhóm vào tầng app (provider + invitedToday bền vững + ghi báo cáo); media/ảnh/file, danh bạ, lời mời kết bạn, typing/seen gửi đi; request thật iPhone + nick thật; WS qua proxy trên iOS; app Zalo gốc vẫn dùng được |
| 5 CRM + AI | CRM/đơn/VietQR/chấm điểm, AI catalog/model discovery/intent/handoff/validator, automation executor + wiring | AI API thật trên thiết bị (key thật, model thật); lịch hẹn/nhắc việc vòng đời thật; nhật ký/handoff chứng minh iPhone |
| 6 Đa nick + chiến dịch | Planner consent/trần/giãn cách/chống trùng, queue bền vững, Nhóm planner/runner/transport Zalo | Chiến dịch nhóm nhỏ thật (consent→gửi→báo cáo khớp); Telegram group transport (chờ engine); trần ngày mời bền vững + báo cáo mời lưu trữ; dừng khẩn cấp chứng minh iPhone |
| 7 Facebook Fanpage | Graph transport, cửa sổ 24h, private reply một lần, relay Worker + OAuth/chọn Page/Keychain/subscribe tầng app, APNs tầng app; relay test 8/8 | Deploy relay, khai Meta App/Redirect URI, App Review, webhook thật, APNs entitlement/key + push thật; chứng minh Page thật/iPhone |
| 8 Tối ưu + phát hành thử | Codemagic fail-fast + preflight, slim/icon scripts | Build xanh theo log thật + đo IPA/RAM/pin/mở lạnh/cuộn; ESign/TestFlight: extension/push/App Group/Keychain; hướng dẫn/điều khoản/quyền riêng tư; nghiệm thu hằng ngày |
| 9 Tuỳ chọn sau | Relay Fanpage (một phần), thiết kế relay 24/7 trong doc | Relay 24/7 Zalo (quyết định chủ dự án + chi phí/vận hành); Facebook cá nhân (không khuyến nghị); Android/PC hub |

## 5. Cần build / iPhone / relay / Meta — nói thẳng

- **Build**: vòng này không build IPA theo lệnh. Code mới chỉ qua
  preflight tĩnh; typecheck Bazel/Xcode chưa chạy (máy staging không
  có swiftc). Lỗi typecheck/link nếu có chỉ lộ ở Codemagic.
- **iPhone**: mọi transport (Zalo QR/listener/gửi/quét/mời, proxy
  SOCKS5/HTTP, cookie qua restart, APNs sau ESign) chưa chứng minh
  trên thiết bị/nick thật. Không gọi là xong trước nghiệm thu iPhone.
- **Relay**: code + test local xong, chưa deploy, chưa có secret/
  APNs key thật; Zalo 24/7 khi app bị vuốt xoá vẫn cần relay riêng
  và quyết định của chủ dự án.
- **Meta**: chưa khai Meta App/Redirect URI, chưa App Review; quyền
  nhắn tin Fanpage phụ thuộc phê duyệt của Meta, không hứa trước.
- **Telegram**: group transport chờ code engine nhánh đích; không
  đoán API để tránh lặp lỗi build dài.
