# 12 — Zalo Web transport thật: thiết kế từng bước theo bằng chứng

Ngày: 15/12/2026. Trạng thái: **transport mạng thật đã implement (QR HTTP, cookie jar từng nick lưu Keychain, getLoginInfo/getServerInfo, WS listener/ping/reconnect, sendText) + crypto test vector + mock test; chưa gọi mạng thật, chưa kiểm chứng trên iPhone**.

## Nguồn bằng chứng

Toàn bộ endpoint/logic dưới đây đọc trực tiếp từ code **zca-js 2.4.0** (thư viện Zalo Web không chính thức, repo RFS-ADRENO/zca-js) có sẵn trong workspace tại `chatone-muse/node_modules/zca-js/dist/`. Không suy đoán endpoint nào ngoài các file đã đọc:

| File zca-js | Nội dung dùng làm bằng chứng |
|---|---|
| `dist/apis/loginQR.js` | Luồng QR: loadLoginPage, logininfo, verify-client, qr/generate, waiting-scan, waiting-confirm, checksession, userinfo |
| `dist/apis/login.js` | getLoginInfo/getServerInfo trên `wpa.chat.zalo.me`, params mã hoá, signkey |
| `dist/zalo.js` | loginCookie: imei/cookie/userAgent, secretKey = `zpw_enk`, service map `zpw_service_map_v3`, ws `zpw_ws` |
| `dist/context.js` | Mặc định API_TYPE 30, API_VERSION 695 |
| `dist/apiVersion.js` | Tự dò apiType/apiVersion từ bundle chat.zalo.me |
| `dist/utils.js` | makeURL (zpw_ver/zpw_type), getSignKey (MD5 "zsecure"+type+params), ParamsEncryptor (zcid/zcid_ext/enc_ver v2, AES-CBC IV 0), encodeAES/decodeAES bằng secretKey, decodeEventData (encrypt 0–3, AES-GCM + inflate), request + cookie jar, generateZaloUUID |
| `dist/apis/listen.js` | WebSocket listener: header 4 byte, cipher key cmd 1/1, ping cmd 2/1, cmd tin nhắn/nhóm/reaction/typing/seen/delivered, close code 3000/3003 |
| `dist/apis/sendMessage.js` | Gửi text: service map chat/group, `/api/message/sms`, `/api/group/sendmsg|mention`, params AES, toid/grid/clientId/imei/ttl |
| `dist/models/Message.js` | threadId/isSelf: `uidFrom == "0"` là tin của mình |

Lưu ý giấy phép: zca-js là thư viện không chính thức; tài liệu này chỉ ghi lại giao thức quan sát được để tự viết bản Swift, **không sao chép code** của zca-js vào dự án. Trước thương mại cần rà soát giấy phép/điều khoản Zalo.

## Nguyên tắc phiên Web (không trộn native)

- Phiên Web = cookie jar + userAgent trình duyệt + imei giả lập web (`generateZaloUUID`: UUID + "-" + MD5(userAgent)). Đây là danh tính **web**, khác hẳn native iOS của ZolaKit (client_type 2). Hai loại phiên không dùng chung endpoint: Web dùng `*-wpa.chat.zalo.me`/`wpa.chat.zalo.me` với `zpw_type` = API_TYPE (mặc định 30), native bị chặn ở các endpoint này (lỗi 602 zpw_type đã ghi trong audit trước).
- Mỗi nick một phiên Web, một cookie jar riêng, một listener duy nhất. Trùng kết nối bị server đá: WS cmd 3000 "Another connection is opened", close code 3000 DuplicateConnection, 3003 KickConnection (`listen.js`).
- Cookie + imei + userAgent + secretKey lưu Keychain theo nick; không lưu trong SQLite/UserDefaults.

## Bước 1 — Đăng nhập QR (id.zalo.me)

Theo `loginQR.js`, đúng thứ tự:

1. `GET https://id.zalo.me/account?continue=https%3A%2F%2Fchat.zalo.me%2F` — lấy HTML, regex `https://stc-zlogin.zdn.vn/main-([\d.]+).js` để lấy **login version** `v`. Không lấy được version thì dừng, không đoán.
2. `POST https://id.zalo.me/account/logininfo` form `continue=https://zalo.me/pc`, `v=<version>`.
3. `POST https://id.zalo.me/account/verify-client` form `type=device`, `continue`, `v`.
4. `POST https://id.zalo.me/account/authen/qr/generate` form `continue`, `v` → `data.code` + `data.image` (PNG base64, tiền tố `data:image/png;base64,`). Ảnh này vẽ QR cho người dùng quét bằng app Zalo gốc. Hạn QR phía client zca-js đặt timeout 100 giây → sự kiện expired, cho retry tạo mã mới.
5. `POST https://id.zalo.me/account/authen/qr/waiting-scan` form `code`, `continue=https://chat.zalo.me/`, `v` — long-poll: `error_code == 8` nghĩa là chưa quét, gọi lại ngay; có `data` (gồm display_name) = đã quét → trạng thái scanned.
6. `POST https://id.zalo.me/account/authen/qr/waiting-confirm` form `code`, `gToken=""`, `gAction=CONFIRM_QR`, `continue`, `v` — long-poll tương tự; `error_code == -13` = người dùng từ chối trên điện thoại (declined); `error_code == 0` = đã xác nhận.
7. `GET https://id.zalo.me/account/checksession?continue=https%3A%2F%2Fchat.zalo.me%2Findex.html` redirect manual — chốt cookie phiên vào jar (cookie quan trọng gồm `zpsid`, `zpw_sek` theo chú thích trong `utils.js request()`; phải parse set-cookie đúng chuẩn, không tách chuỗi thô).
8. `GET https://jr.chat.zalo.me/jr/userinfo` → `data.logged` phải true, `data.info` là hồ sơ tài khoản.

Header các bước trên giả lập trình duyệt desktop (sec-ch-ua Chromium 130/Windows, accept-language vi-VN, Referer id.zalo.me/chat.zalo.me) và userAgent mặc định Firefox 133 Windows trong `zalo.js loginQR`. **Điểm cần quyết định khi code thật:** giữ nguyên dấu vân tay trình duyệt này cho ổn định giao thức, nhưng ghi rõ trong tài liệu sản phẩm đây là phiên Web; không đổi userAgent giữa chừng cho một nick (imei gắn với MD5 userAgent).

Ánh xạ vào máy trạng thái sẵn có `SGZaloQRState`: generate → `waitingScan` (payload = ảnh QR base64 hoặc code), waiting-scan có data → `scanned`, waiting-confirm 0 → `authorized`, timeout 100s → `expired`, -13 → `failed(declined)`, lỗi mạng long-poll → `failed` tạm thời (không giết phiên đã authorized, đã có sẵn logic degraded).

## Bước 2 — Mở phiên API (wpa.chat.zalo.me)

Sau QR, theo `zalo.js loginCookie` + `login.js`:

1. Sinh `imei = UUID + "-" + MD5(userAgent)`, giữ cố định theo nick trong Keychain.
2. Dò apiType/apiVersion: tải `https://chat.zalo.me/`, tìm script `zalo-chat-static.*.js` (ưu tiên `default-embed-render.<hash>.js`), regex `apiVersion:(\d+)` và `apiType:("embed"===__ZaBUNDLENAME__?31:30)` (`apiVersion.js`). Không dò được thì fallback type 30 / version 695 (`context.js`). Cache theo URL bundle.
3. `GET https://wpa.chat.zalo.me/api/login/getLoginInfo` với params mã hoá:
   - Dữ liệu gốc: `{computer_name:"Web", imei, language:"vi", ts}`.
   - `ParamsEncryptor`: `zcid` = AES-CBC(IV 0, key cố định trong code zca-js) của `"<type>,<imei>,<firstLaunchTime>"` xuất hex hoa; `zcid_ext` chuỗi hex ngẫu nhiên 6–12 ký tự; encryptKey ghép từ MD5(zcid_ext) và zcid theo thuật toán even/odd trong `utils.js`; params gửi kèm `zcid`, `zcid_ext`, `enc_ver="v2"`, `params` = AES-CBC(encryptKey, JSON dữ liệu) base64.
   - `signkey` = MD5(`"zsecure" + type + <giá trị params theo thứ tự khoá đã sắp xếp>`) với type `getlogininfo`.
   - URL luôn kèm `zpw_ver=<apiVersion>&zpw_type=<apiType>` (makeURL) và `nretry=0`.
   - Response `data` giải mã AES-CBC bằng encryptKey → JSON chứa `uid`, `zpw_enk` (secretKey của phiên), `zpw_service_map_v3`, `zpw_ws`.
4. `GET https://wpa.chat.zalo.me/api/login/getServerInfo` params thường (không mã hoá dữ liệu): `imei`, `type`, `client_version`, `computer_name=Web`, `signkey` tính với type `getserverinfo` trên đúng 4 trường đó. Response `data` chứa `settings` (zca-js ghi chú server trả `setttings` sai chính tả, phải đỡ cả hai), `extra_ver`; settings chứa `features.socket` (ping_interval, retries, close_and_retry_codes, rotate_error_codes) và `features.sharefile` (giới hạn file).
5. Từ đây mọi API nghiệp vụ: URL lấy từ **service map** `zpw_service_map_v3` (chat/group/file/...), params JSON mã hoá AES-CBC IV 0 bằng secretKey (khoá base64 `zpw_enk`), gửi form `params=<base64>`, response `error_code` ngoài + `data` giải mã AES cùng khoá rồi kiểm tra `error_code` trong (`handleZaloResponse`). Lỗi HTTP/mạng giữa chừng khi gửi = ambiguous → job unknown, không tự gửi lại (đã có sẵn ở client).

Khôi phục phiên khi mở lại app: đọc cookie/imei/userAgent từ Keychain → bước 2 lại để lấy secretKey/service map/ws mới. Không cần quét QR lại trừ khi getLoginInfo báo lỗi xác thực rõ.

## Bước 3 — Listener WebSocket

Theo `listen.js`:

- URL: phần tử đầu của `zpw_ws` + query `t=<timestamp>` + zpw_ver/zpw_type (makeURL). Header: `origin: https://chat.zalo.me`, `cookie` = cookie string cho `https://chat.zalo.me`, `user-agent` của phiên.
- Khung nhị phân: 4 byte header `[version:1][cmd:UInt16 LE][subCmd:1]` + payload JSON UTF-8.
- Server gửi cmd 1/subCmd 1 chứa `key` = cipherKey cho sự kiện mã hoá; sau đó client ping cmd 2/subCmd 1, data `{eventId: timestamp}`, chu kỳ `settings.features.socket.ping_interval`.
- Payload sự kiện: JSON `{data, encrypt}`; `decodeEventData`: encrypt 0 = JSON thô; 1 = base64 → inflate (zlib); 2 = base64 (URL-decode trước) → AES-GCM (iv 16 byte đầu, additionalData 16 byte tiếp, ciphertext+tag phần còn lại, khoá = base64 cipherKey) → inflate; 3 = AES-GCM → không inflate. JSON parse phải chịu số nguyên lớn (zca-js dùng json-bigint) — phía Swift đọc ID dạng chuỗi, tránh Double.
- Bảng cmd đã có bằng chứng:
  - 501/551 subCmd 0: tin 1-1 (`msgs`), content chứa `deleteMsg` = thu hồi (undo).
  - 521: tin nhóm (`groupMsgs`).
  - 510/511 subCmd 1: tin cũ 1-1/nhóm (requestOldMessages gửi cmd tương ứng, data `{first:true,lastId,preIds:[]}` + req_id).
  - 502: delivered/seen 1-1; 522: delivered/seen nhóm.
  - 601: controls — `file_done`, sự kiện nhóm (`act_type=group`), bạn bè (`act_type=fr`, bỏ qua act `req` trùng `req_v2`), `transfer_sync2`.
  - 602: typing (`act=typing`/`gtyping`).
  - 612: reaction mới; 610/611: reaction cũ.
  - 3000: trùng kết nối, đóng ngay, không reconnect giành phiên.
- Reconnect: chỉ khi close code nằm trong `settings.features.socket.close_and_retry_codes`, theo lịch `retries[code]` (times/max) và xoay endpoint `zpw_ws` khi code thuộc `rotate_error_codes`. Ngoài danh sách thì dừng và báo trạng thái, không reconnect mù.
- Chuẩn hoá tin: `uidFrom == "0"` = tin của mình (isSelf), threadId 1-1 = uidFrom (hoặc idTo nếu của mình), nhóm = idTo (`Message.js`). Đổ vào `SGZaloRawMessage` + `normalize` sẵn có (dedupe bền vững đã có).

## Bước 4 — Gửi tin text

Theo `sendMessage.js handleMessage`:

- 1-1: `POST {serviceMap.chat[0]}/api/message/sms?nretry=0&zpw_ver&zpw_type`; nhóm: `POST {serviceMap.group[0]}/api/group/sendmsg` (có mention thì `/mention`, quote thì `/quote`).
- Params JSON: `message`, `clientId` = timestamp ms, `ttl:0`; 1-1 thêm `toid`, `imei`; nhóm thêm `grid`, `visibility:0`, `mentionInfo` JSON khi có @mention. Mã hoá AES-CBC secretKey → form `params`.
- Response qua `handleZaloResponse`: error_code 0 + data giải mã được = thành công (lấy mã tin từ data để trả về job); error_code khác 0 = rejected rõ ràng; lỗi mạng/HTTP không rõ = ambiguous.
- Media/file/sticker: chưa thiết kế ở vòng này (uploadAttachment + `photo_original/send?`, `asyncfile/msg?` có trong sendMessage.js nhưng cần đọc thêm uploadAttachment và kiểm chứng riêng; không hứa trong skeleton).

## Cổng proxy (fail-closed)

- Transport của một nick nhận **session factory** từ tầng app: URLSession đã gắn `connectionProxyDictionary` của proxy nick đó (cơ chế probe đã có ở SGProxyManager) + WebSocket task trên cùng session. Không có đường `URLSession.shared` trong transport.
- Trước mọi request/WS connect: `SGProxyManager.assertCanRun(account:requiresProxy:)`; proxy chưa healthy/hết hạn health (TTL 15 phút đã có) thì ném `notConnected`, job retry backoff, tuyệt đối không fallback IP thật.
- Đổi proxy = phiên Web phải đăng nhập lại từ bước 2 (cookie giữ nguyên nhưng IP thoát đổi đột ngột là tín hiệu rủi ro; ghi cảnh báo UI). Không xoay proxy tự động.
- Skeleton hiện tại nhận `proxyGate: () throws -> Void` và `sessionProvider` do tầng app cấp, để module SGZaloWeb không phụ thuộc vòng SGProxyManager; tầng app nối gate thật.

## Code đã viết kèm tài liệu này

`Swiftgram/SGZaloWeb/Sources/ZaloWebTransport.swift`:

- Hằng endpoint + builder URL/form cho từng bước QR/login (thuần, test được, không mạng).
- `SGZaloWebSession` (cookie header, imei, userAgent, apiType/apiVersion, secretKey ref) — chỉ giữ tham chiếu, bí mật thật ở Keychain tầng app.
- Khung WS: encode/decode header 4 byte, bảng cmd → loại sự kiện.
- `SGZaloCrypto` protocol + bản thật `SGZaloWebCrypto` trong `ZaloCrypto.swift`: AES-CBC params/response, AES-GCM+inflate sự kiện encrypt 0–3, ParamsEncryptor (zcid/encryptKey), signkey MD5, imei MD5(userAgent). Thuần Swift, không dep CryptoKit/CommonCrypto/zlib; vector độc lập (RFC 1321, FIPS-197, openssl AES-256-CBC, node:crypto AES-256-GCM+zlib) pass trên Linux, module Zalo 30/30 test warnings-as-errors.
- `ZaloNetworkTransport.swift`: QR flow HTTP đầy đủ, cookie jar riêng từng nick serialize vào Keychain, dò apiType/apiVersion, getLoginInfo/getServerInfo, khôi phục phiên, sendText 1-1/nhóm; mọi request qua proxyGate + URLSession gắn proxy của nick, không client/gate thì fail-closed.
- `ZaloListener.swift`: WS listener cipherKey/ping/reconnect theo settings/xoay endpoint, registry một nick một listener, chuẩn hoá tin 1-1/nhóm/undo/typing/reaction/control/delivered-seen.
- Mock test `ZaloNetworkTransportTests`: full QR→login→send→persist→restore, waiting/declined, proxy gate chặn trước mạng, cookie domain/path/expiry, listener cipher/ping/message/reconnect/rotate/duplicate.

## Chưa kiểm chứng / rủi ro còn lại

1. Chưa chạy bất kỳ request thật nào tới id.zalo.me/wpa.chat.zalo.me từ iPhone; toàn bộ bằng chứng là code zca-js 2.4.0 trong workspace, giao thức có thể đã đổi sau bản đó.
2. AES-CBC/GCM/inflate/MD5 đã implement thuần Swift và khớp vector độc lập; còn chưa kiểm chứng là server Zalo thật chấp nhận params/sự kiện giải mã đúng trên iPhone. Khoá cố định zcid là hằng giao thức quan sát từ zca-js, cần rà soát giấy phép/điều khoản trước thương mại. Hiệu năng crypto thuần với sự kiện lớn cần đo trên iPhone.
3. Cookie jar trên iOS: URLSession tự quản cookie theo domain; cần kiểm chứng cookie `zpsid`/`zpw_sek` sống qua restart và không lẫn giữa các nick (mỗi nick một URLSession + HTTPCookieStorage riêng, không dùng shared).
4. WebSocket qua proxy SOCKS5/HTTP bằng URLSessionWebSocketTask + connectionProxyDictionary chưa chứng minh trên iOS thật; nếu không qua được proxy thì phải dừng nick, không chạy IP thật.
5. Long-poll waiting-scan/waiting-confirm giữ request lâu: cần timeout/ huỷ khi người dùng đóng màn QR, tránh giữ nhiều poll song song.
6. Giới hạn nền iOS: listener chết khi app bị vuốt xoá; không hứa thông báo/auto-reply 24/7 khi không có relay.
7. Rủi ro khoá nick vẫn còn dù là phiên Web: bulk, kết bạn lạ, quét nhóm, AI trả lời quá nhanh đều có thể bị hạn chế. Spacing/circuit/rate-limit bền vững đã có ở client phải giữ nguyên khi nối transport.
8. Media, danh bạ, nhóm, lời mời, typing/seen gửi đi: chưa thiết kế vòng này, cần đọc thêm từng API zca-js và kiểm chứng riêng.
