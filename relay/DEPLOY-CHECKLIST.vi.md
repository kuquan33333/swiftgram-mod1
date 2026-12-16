# Checklist triển khai Swiftgram Relay — từng bước

Relay là Cloudflare Worker giữ bí mật phía server (Meta App Secret, APNs key)
cho tính năng Fanpage: nhận webhook Messenger/bình luận, đổi mã đăng nhập
Facebook, xếp hàng sự kiện khi app offline và gửi thông báo đẩy APNs.

Nguyên tắc an toàn xuyên suốt:

- **Không gửi secret thật qua chat/email** (App Secret, file `.p8`, khoá
  relay…). Anh tự nhập trực tiếp vào script trên máy của anh; script hỏi ẩn,
  không ghi secret vào file hay log.
- Script deploy chạy lại nhiều lần được (idempotent): KV/secret đã có thì
  dùng lại/giữ nguyên, không tạo trùng, không xoá gì.
- Tên menu trên Meta/Apple/Cloudflare có thể lệch nhẹ theo phiên bản giao
  diện; nội dung cần điền thì giữ đúng như checklist này.

## 0. Tài khoản và quyền cần có trước (phần anh phải cấp)

| Hạng mục | Cần gì | Ai làm được |
|---|---|---|
| Cloudflare | Tài khoản Cloudflare (gói Free đủ cho relay nhỏ), quyền tạo Workers + KV trong tài khoản đó | Chủ tài khoản; script mở `wrangler login` để anh tự duyệt trên trình duyệt |
| Meta Developer | Tài khoản nhà phát triển Meta đã xác thực, quyền tạo Meta App | Anh (tài khoản Facebook của anh) |
| Facebook Page | Quyền quản trị đầy đủ (full control) trên Page sẽ kết nối; Page phải thuộc cùng hệ sinh thái tài khoản đăng nhập app | Anh |
| Apple Developer | Tư cách thành viên Apple Developer Program (trả phí) và vai trò Account Holder/Admin để tạo APNs key `.p8` | Anh — không có thì bỏ qua APNs trước, app vẫn poll sự kiện được, chỉ chưa có push |
| Bản ký app | Bundle ID + entitlement Push Notifications còn nguyên trong bản ký thật (TestFlight/App Store/ESign đúng team) | Theo cách ký anh đang dùng; ký lại khác team có thể làm push không tới |
| Trang pháp lý | URL công khai: Chính sách quyền riêng tư (bắt buộc cho Meta App), Điều khoản, hướng dẫn xoá dữ liệu người dùng | Anh chuẩn bị nội dung/địa chỉ; cần trước khi xin App Review |

Chuẩn bị thêm: email liên hệ của Meta App, biểu tượng app (1024×1024),
tên hiển thị của app, và một tài khoản Facebook phụ để đóng vai khách nhắn
tin thử vào Page.

## 1. Deploy relay lên Cloudflare (một chạm)

Trên máy có Node.js >= 18, tại thư mục `relay/`:

```bash
cd relay
npm test                  # test relay + script deploy (mock, không chạm Cloudflare)
npm run deploy:dry-run    # xem kế hoạch trước, không thay đổi gì
npm run deploy:one-touch  # chạy thật
```

Script sẽ làm lần lượt và dừng ngay khi có bước lỗi (báo rõ bước nào):

1. Chạy test relay; chưa đạt là không deploy.
2. Kiểm tra đăng nhập Cloudflare (`wrangler whoami`); chưa đăng nhập thì mở
   `wrangler login` cho anh duyệt trên trình duyệt. **Kiểm tra đúng tài
   khoản Cloudflare** trước khi duyệt.
3. Hỏi xác nhận gõ `DEPLOY`.
4. Đảm bảo 2 KV namespace `EVENTS`/`DEVICES`: đã có id trong `wrangler.toml`
   thì dùng lại (và đối chiếu còn tồn tại trong tài khoản); chưa có thì tìm
   namespace cũ theo tên, không thấy mới tạo. Id được điền vào
   `wrangler.toml`, có sao lưu `wrangler.toml.bak-*` trước khi sửa.
5. Deploy Worker.
6. Đặt secret qua prompt ẩn (ký tự nhập không hiện). Cần chuẩn bị sẵn:
   - `FB_APP_ID`, `FB_APP_SECRET`: lấy ở bước 2 (Meta App). Chưa tạo Meta
     App thì làm bước 2 trước rồi mới chạy script — hai giá trị này bắt buộc
     đúng định dạng, không bỏ qua được.
   - `FB_VERIFY_TOKEN`: để trống cho script tự sinh, hoặc tự đặt chuỗi
     ngẫu nhiên >= 16 ký tự. Giá trị tự sinh chỉ hiện **một lần** — chép
     ngay vào nơi an toàn, bước 3 sẽ dán vào Meta.
   - `RELAY_API_KEY`: để trống cho script tự sinh, hoặc tự đặt >= 32 ký tự.
     Đây là khoá nhập vào app khi kết nối Fanpage; tự sinh cũng chỉ hiện
     một lần.
   - APNs (tuỳ chọn lần đầu): `APNS_TEAM_ID`, `APNS_KEY_ID` và đường dẫn
     file `.p8` trên máy (bước 5). Chưa có thì để trống Team ID để bỏ qua;
     webhook vẫn xếp hàng, app vẫn nhận sự kiện khi mở/poll, chỉ chưa push.
7. Health-check `GET /health` tới khi `ready=true`. Nếu chưa đạt, script báo
   mục `configured.*` nào còn `false` và thoát mã 3 — sửa xong chạy lại
   script là được (phần đã xong được giữ nguyên).

Kết thúc, script in 3 địa chỉ cần dùng tiếp (thay `<relay>` bằng địa chỉ
thật của anh, dạng `https://swiftgram-relay.<tài-khoản>.workers.dev`):

- Địa chỉ relay nhập trong app: `https://<relay>`
- Webhook callback: `https://<relay>/facebook/webhook`
- OAuth redirect URI: `https://<relay>/facebook/oauth/callback`

Chạy lại sau này (đổi code, xoay secret, bổ sung APNs):

```bash
npm run deploy:one-touch -- --keep-existing-secrets   # giữ secret cũ, chỉ deploy lại
npm run deploy:one-touch                              # hỏi từng secret: giữ hay thay
npm run health -- --url https://<relay>               # chỉ kiểm tra /health
```

Lưu ý: nếu dùng custom domain đứng trước workers.dev làm địa chỉ công khai,
khai thêm `OAUTH_REDIRECT_URIS` trong `wrangler.toml` như ghi chú sẵn trong
file, và chạy script với `--url https://<custom-domain>`.

## 2. Tạo Meta App

1. Vào `developers.facebook.com/apps` → **Create App**.
2. Chọn loại app phục vụ doanh nghiệp/Page (Business) — nếu giao diện hỏi
   use case, chọn hướng quản lý Page/Messenger cho doanh nghiệp.
3. Đặt tên app, email liên hệ; nếu hỏi Business Portfolio, gắn đúng doanh
   nghiệp sở hữu Page (cần cho App Review và xác minh doanh nghiệp sau này).
4. Vào **App Settings → Basic**:
   - Ghi lại **App ID** và **App Secret** (bấm Show, xác thực mật khẩu) —
     đây là `FB_APP_ID`/`FB_APP_SECRET` nhập vào script ở bước 1. App
     Secret không đưa vào app iOS, không gửi qua chat.
   - Điền **Privacy Policy URL**, **Terms of Service URL**, **User Data
     Deletion** (URL hướng dẫn xoá dữ liệu), biểu tượng app, danh mục.
5. Thêm sản phẩm (**Add Product**):
   - **Facebook Login** (để app đăng nhập và xin quyền Page).
   - **Messenger** và/hoặc **Webhooks** (để nhận sự kiện Page). Tuỳ giao
     diện, webhook nằm trong Messenger → Settings hoặc mục Webhooks riêng;
     cả hai đều khai cùng callback ở bước 3.

## 3. Khai webhook (nhận tin nhắn/bình luận)

1. Trong Meta App, mở phần **Webhooks** (đối tượng **Page**) hoặc
   **Messenger → Settings → Webhooks**.
2. **Callback URL**: `https://<relay>/facebook/webhook`
3. **Verify Token**: đúng giá trị `FB_VERIFY_TOKEN` đã đặt ở bước 1.
4. Bấm **Verify and Save**. Meta gọi thử `GET` tới relay; relay trả challenge
   nếu token khớp. Lỗi ở bước này thường do: sai verify token, relay chưa
   deploy xong/`ready=false`, hoặc dán thừa khoảng trắng.
5. Đăng ký các trường sự kiện (**Subscribe** fields):
   - `messages` — tin nhắn khách gửi vào Page.
   - `messaging_postbacks` — khách bấm nút/menu trong Messenger.
   - `feed` — bình luận mới trên bài viết của Page.
6. Đăng ký Page vào app: app tự gọi `/{page}/subscribed_apps` khi anh kết
   nối Fanpage thành công trong app (bước 4). Kiểm tra lại trong dashboard:
   Page phải xuất hiện ở danh sách Page đã đăng ký nhận webhook của app.
7. Gửi thử một tin nhắn từ tài khoản phụ vào Page, rồi kiểm tra trong app
   (hộp thư Fanpage) và/hoặc nút **Test** của từng field trong dashboard.

## 4. Khai OAuth Facebook Login và kết nối trong app

1. Trong Meta App → **Facebook Login → Settings**:
   - **Client OAuth Login**: Yes.
   - **Web OAuth Login**: Yes.
   - **Enforce HTTPS**: Yes.
   - **Valid OAuth Redirect URIs**: thêm đúng một dòng
     `https://<relay>/facebook/oauth/callback` (khớp từng ký tự, không thêm
     dấu `/` cuối, không query). Relay chỉ đổi mã đăng nhập khi redirect URI
     khớp chính xác địa chỉ này.
2. App xin các quyền sau khi đăng nhập (đã cố định trong code app):

   | Quyền | Dùng để làm gì |
   |---|---|
   | `pages_show_list` | Liệt kê Page anh quản lý để chọn Page kết nối |
   | `pages_read_engagement` | Đọc thông tin/nội dung Page, bình luận |
   | `pages_manage_metadata` | Đăng ký Page nhận webhook (`subscribed_apps`) |
   | `pages_messaging` | Đọc/gửi tin nhắn Messenger của Page |

3. Trong app Swiftgram, mở phần kết nối Fanpage, nhập: địa chỉ relay
   (`https://<relay>`), Meta App ID, khoá relay (`RELAY_API_KEY`). Lưu xong
   bấm kết nối: app mở trang đăng nhập Facebook chính thức
   (ASWebAuthenticationSession), anh đăng nhập tài khoản quản trị Page,
   cấp quyền, chọn Page. Relay đổi mã lấy token phía server; app không giữ
   App Secret.
4. Kiểm tra sau kết nối: Page hiện đúng tên; nhắn thử từ tài khoản phụ;
   trả lời thử từ app; bình luận thử trên bài viết. Cả ba chiều đều qua thì
   phần Facebook xong ở chế độ thử nghiệm.

## 5. APNs (thông báo đẩy khi app đóng)

Chỉ làm được khi có Apple Developer Program (bước 0). Relay gửi push bằng
APNs Auth Key (`.p8`), không dùng chứng chỉ `.p12`.

1. Vào `developer.apple.com/account` → **Certificates, Identifiers &
   Profiles → Keys** → bấm **+**.
2. Đặt tên key, tick **Apple Push Notifications service (APNs)**, Continue →
   Register.
3. **Download** file `.p8` — Apple chỉ cho tải **một lần**. Cất vào nơi an
   toàn (trình quản lý mật khẩu/kho lưu trữ mã hoá), không gửi qua chat,
   không đưa vào repo. Ghi lại **Key ID** (10 ký tự) hiện trên trang key.
4. **Team ID** (10 ký tự) nằm ở trang Membership / góc tài khoản developer.
5. Kiểm tra App ID của bundle đang ký: **Identifiers** → bundle ID của app
   phải bật capability **Push Notifications**. Bản ký thật phải giữ
   entitlement `aps-environment` đúng môi trường:
   - Bản debug chạy từ Xcode: `sandbox`.
   - TestFlight/App Store: `production`.
   - Ký lại bằng ESign khác team/bundle: device token thuộc team/bundle của
     bản ký lại; APNs key của team gốc có thể bị Apple từ chối
     (`DeviceTokenNotForTopic`/`BadTopic`) và relay sẽ tự xoá thiết bị chết.
     Push chỉ chắc chắn khi bundle + team + entitlement khớp nhau.
6. Chạy lại script deploy, nhập `APNS_TEAM_ID`, `APNS_KEY_ID` và đường dẫn
   file `.p8` khi được hỏi (secret cũ chọn giữ nguyên):
   `npm run deploy:one-touch`
7. Kiểm tra: `https://<relay>/health` phải có `configured.apns=true`. Mở
   app, cho phép thông báo, kết nối Fanpage (app tự đăng ký device token với
   relay), vuốt đóng app, nhắn thử vào Page từ tài khoản phụ → thông báo
   đẩy phải tới và bấm vào mở đúng hội thoại.

## 6. App Review và đưa app lên Live (dùng cho Page ngoài vai trò thử nghiệm)

Khi Meta App còn ở **Development mode**, chỉ tài khoản có vai trò trong app
(Admin/Developer/Tester) mới cấp quyền được. Muốn khách/người ngoài vai trò
dùng, hoặc Page không thuộc vai trò thử nghiệm, phải qua App Review rồi mới
chuyển **Live mode**.

1. **App Roles**: thêm tài khoản thử nghiệm (Tester) nếu cần người kiểm thử
   riêng; tài khoản review của Meta sẽ dùng thông tin anh cung cấp ở bước 3.
2. Hoàn thiện bước 2 mục 4 (privacy policy, xoá dữ liệu, biểu tượng, email)
   và xác minh doanh nghiệp (**Business Verification**) nếu Meta yêu cầu
   cho quyền nâng cao — chuẩn bị giấy tờ doanh nghiệp, việc này do anh làm
   trực tiếp với Meta.
3. **App Review → Permissions and Features**: xin từng quyền ở bảng bước 4
   mục 2. Mỗi quyền cần:
   - Mô tả rõ dùng vào việc gì trong app (quản lý hộp thư Fanpage cho chủ
     shop: nhận/trả lời tin nhắn, xem bình luận, đăng ký webhook).
   - Video quay màn hình (screencast) cho thấy: đăng nhập Facebook → cấp
     quyền → chọn Page → nhận tin nhắn khách → trả lời; với `feed` thì quay
     thêm cảnh bình luận mới hiện trong app.
   - Tài khoản/Page thử nghiệm để đội review tự kiểm tra (không dùng tài
     khoản cá nhân chính; tạo Page thử + tài khoản thử có đủ vai trò).
4. Gửi review, theo dõi phản hồi trong dashboard; bị từ chối thì đọc đúng lý
   do, bổ sung video/mô tả rồi gửi lại — không đổi App ID tạo app mới để né.
5. Được duyệt đủ quyền thì chuyển app sang **Live mode** (công tắc ở đầu
   dashboard). Sau khi Live, kết nối lại Fanpage trong app một lần và kiểm
   tra lại ba chiều như bước 4 mục 4.
6. Lưu ý: App Review là quyết định của Meta, không ai cam kết chắc chắn
   được duyệt; quyền `pages_messaging` thường bị soi kỹ nhất vì liên quan
   nhắn tin thay mặt Page.

## 7. Kiểm tra nghiệm thu cuối (trước khi dùng thật)

- [ ] `GET https://<relay>/health` → `ready=true`; `configured.apns=true`
      nếu đã làm bước 5.
- [ ] Webhook verify thành công trong Meta dashboard; đủ 3 field
      `messages`, `messaging_postbacks`, `feed`.
- [ ] Khách nhắn tin → app nhận (mở app: hiện trong hộp thư; đóng app: có
      push nếu đã có APNs).
- [ ] Trả lời từ app → khách nhận đúng nội dung trên Messenger.
- [ ] Bình luận mới trên Page → hiện trong app.
- [ ] Tắt mạng/đóng app một lúc, khách nhắn thêm vài tin, mở lại app → sự
      kiện chờ trong hàng đợi được kéo về, không mất, không trùng.
- [ ] Ngắt kết nối Fanpage trong app → relay ngừng push Page đó.

## 8. Vận hành và sự cố thường gặp

- **Xem log relay**: `npx wrangler tail` trong thư mục `relay/` (log không
  chứa secret; đừng dán log có token người dùng ra nơi công khai).
- **Xoay secret**: chạy `npm run deploy:one-touch`, ở secret cần đổi trả lời
  `n` để nhập giá trị mới. Đổi `FB_VERIFY_TOKEN` thì sửa cả trong Meta
  webhook; đổi `RELAY_API_KEY` thì nhập lại khoá mới trong app; đổi APNs key
  thì tạo key mới trên Apple, đặt xong mới thu hồi key cũ.
- **Giới hạn hiện tại cần biết trước khi bán cho nhiều khách**:
  `RELAY_API_KEY` là khoá dùng chung — máy nào có khoá đều gọi được relay
  trong phạm vi Page khai báo. Thương mại nhiều khách/thiết bị cần cấp khoá
  riêng từng thiết bị, thu hồi/xoay khoá và gắn quyền theo Page (chưa có
  trong bản này).
- Sự cố hay gặp:

  | Hiện tượng | Kiểm tra |
  |---|---|
  | Meta verify webhook thất bại | Verify token khớp `FB_VERIFY_TOKEN` chưa; `/health` ready chưa; callback URL đúng `https://<relay>/facebook/webhook` |
  | Đăng nhập Facebook báo redirect URI không hợp lệ | Valid OAuth Redirect URI phải khớp từng ký tự `https://<relay>/facebook/oauth/callback` |
  | Kết nối được Page nhưng không nhận tin | Page đã `subscribed_apps` chưa; đủ 3 field chưa; app còn Development mode mà tài khoản không có vai trò |
  | App nhận tin khi mở nhưng không có push | `configured.apns`; entitlement/bundle/team của bản ký; đã cho phép thông báo chưa; môi trường sandbox/production |
  | `/health` ready=false | Mục `configured.*` nào false thì thiếu phần đó: chạy lại script deploy và bổ sung |
  | Script báo KV id không có trong tài khoản | Đang đăng nhập sai tài khoản Cloudflare (`npx wrangler whoami`) hoặc namespace đã bị xoá |
