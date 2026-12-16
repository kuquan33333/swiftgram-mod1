# Swiftgram Relay — Facebook Fanpage + APNs

Cloudflare Worker giữ bí mật phía server cho app Swiftgram Muse: webhook
Messenger, đổi OAuth code, hàng đợi sự kiện khi app offline, đăng ký thiết
bị và gửi APNs. App không chứa app secret hay APNs key.

## Endpoint

| Method | Đường | Việc |
|---|---|---|
| GET | `/health` | Sống + boolean cấu hình (`ready`, `configured.*`), không lộ giá trị secret |
| GET | `/facebook/webhook` | Meta verify challenge (`hub.*`) |
| POST | `/facebook/webhook` | Nhận webhook, xác thực `X-Hub-Signature-256`, chống trùng, xếp hàng KV, push APNs |
| GET | `/facebook/oauth/callback` | Meta chuyển code/state về, relay chuyển tiếp vào app qua `swiftgram-business://facebook-oauth` cho ASWebAuthenticationSession |
| POST | `/facebook/oauth/exchange` | `{code, redirect_uri}` → user token (đổi tiếp long-lived), secret ở env; `redirect_uri` phải khớp callback của chính relay |
| POST | `/devices/register` | App đăng ký APNs token + `page_ids` (khớp `SGAPNSRegistration`) |
| POST | `/devices/unregister` | `{device_token}` xoá thiết bị khi ngắt Fanpage/đăng xuất (idempotent, trả `deleted`) |
| GET | `/events?page_id=[&limit=&cursor=]` | App kéo sự kiện đúng Page; thiếu `page_id` bị từ chối; `limit` 1–100 (mặc định 100), phân trang bằng `next_cursor`/`has_more` |
| POST | `/events/ack` | `{page_id, keys:[...]}` xoá sự kiện đã xử lý đúng scope Page |

Chống trùng theo `page_id + message_id/comment_id` (3 ngày), sự kiện giữ
7 ngày, giới hạn tần suất webhook/OAuth, body tối đa 256 KB. Push APNs
payload `sg_type=facebook_message` khớp `SGFBRelayPush` phía app;
provider JWT (ES256) được cache 45 phút trong isolate (xoay key là bỏ
cache, APNs báo `ExpiredProviderToken` thì ký mới và thử lại một lần);
`apns-collapse-id` theo hội thoại Page+khách, `apns-expiration` 24 giờ
(sự kiện vẫn còn trong hàng đợi KV để poll). Token chết hẳn — 410
`Unregistered` hoặc 400 `BadDeviceToken`/`DeviceTokenNotForTopic` — tự
xoá thiết bị; lỗi 400 cấu hình (`BadTopic`...) không xoá. Thiếu cấu hình
APNs thì bỏ qua push, webhook vẫn xếp hàng.

Fail-closed: thiếu binding KV cần thiết thì webhook/register/unregister/
poll/ack trả 503 `relay-not-configured` (Meta sẽ gửi lại webhook), không
báo `queued`/thành công giả. `/health` vẫn trả 200 kèm `ready:false` và
từng mục `configured` để chẩn đoán mà không lộ secret.

## Triển khai một chạm

Checklist đầy đủ từng bước (tài khoản/quyền cần chuẩn bị, Cloudflare, Meta
App, Webhook, OAuth, App Review, APNs, nghiệm thu, sự cố):
**[DEPLOY-CHECKLIST.vi.md](DEPLOY-CHECKLIST.vi.md)**.

```bash
cd relay
npm test                  # test relay + script deploy (mock, không deploy thật)
npm run deploy:dry-run    # xem kế hoạch, không chạm Cloudflare
npm run deploy:one-touch  # chạy thật: KV -> deploy -> secret ẩn -> health-check
```

`scripts/deploy.mjs` tự: kiểm tra đăng nhập Cloudflare (mở `wrangler login`
nếu chưa), đảm bảo 2 KV `EVENTS`/`DEVICES` (dùng lại namespace/id cũ, không
tạo trùng khi chạy lại; điền id vào `wrangler.toml` kèm sao lưu `.bak`),
deploy Worker, đặt secret qua prompt ẩn (`FB_APP_ID`, `FB_APP_SECRET`,
`FB_VERIFY_TOKEN`, `RELAY_API_KEY` >= 32 ký tự, tuỳ chọn APNs từ file `.p8`;
verify token/khoá relay để trống sẽ tự sinh và hiện một lần để chép sang
Meta/app), rồi health-check `/health` tới khi `ready=true`. Secret không ghi
vào file/log, không truyền qua argv. Bước nào lỗi là dừng và báo rõ bước đó;
sửa xong chạy lại script (idempotent). Tuỳ chọn: `--keep-existing-secrets`,
`--skip-apns`, `--require-apns`, `--url <relay>` (custom domain),
`npm run health -- --url https://<relay>` chỉ kiểm tra sức khoẻ.
Xem `node scripts/deploy.mjs --help`.

Sau deploy, trong Meta App dashboard (chi tiết trong checklist):

1. Thêm sản phẩm Messenger/Webhooks, callback URL
   `https://<worker>/facebook/webhook`, verify token đúng `FB_VERIFY_TOKEN`.
2. Subscribe fields: `messages`, `messaging_postbacks`, `feed`.
3. App Review các quyền app xin (`pages_messaging`,
   `pages_manage_metadata`, `pages_read_engagement`, `pages_show_list`) nếu
   dùng Page ngoài vai trò dev/tester của Meta App, rồi mới chuyển Live.
4. Redirect URI của Facebook Login khai đúng `https://<worker>/facebook/oauth/callback` (app tự dựng từ địa chỉ relay đã lưu). Relay chỉ đổi code khi `redirect_uri` khớp chính xác callback suy ra từ URL exchange của relay; nếu callback công khai khác host request (custom domain đứng trước workers.dev), khai thêm biến `OAUTH_REDIRECT_URIS` (danh sách chính xác, cách nhau dấu phẩy) trong `wrangler.toml` `[vars]`.

APNs cần Apple Developer: key `.p8` đúng Team ID, bundle ID đúng bản ký
thật, entitlement Push Notifications còn sau khi ký ESign/TestFlight.
Môi trường sandbox/production do app khai khi đăng ký thiết bị.

## Lưu ý vận hành

- Mọi endpoint của app bắt buộc header `X-Relay-Key` đúng `RELAY_API_KEY`;
  thiết bị `page_ids` rỗng không nhận push của Page nào. App hiện chưa gọi
  `/devices/unregister` (ngắt Fanpage đang đăng ký lại `page_ids` rỗng) và
  chưa dùng `limit`/`cursor` khi poll — cả hai đã sẵn phía relay, tương
  thích ngược với app hiện tại.
- `RELAY_API_KEY` hiện là credential dùng chung: máy nào có khoá đều gọi được
  relay trong scope Page khai báo. Thương mại nhiều khách/thiết bị cần cấp
  credential riêng từng thiết bị, thu hồi/xoay khoá và gắn quyền theo Page.
- Không ghi bí mật vào code, `wrangler.toml` hay log. Token người dùng chỉ
  trả về app qua HTTPS, relay không lưu token.
- KV giới hạn tần suất là cửa sổ cố định gần đúng; quy mô lớn chuyển
  Durable Object/Queue.
- Sự kiện echo của Page bị lọc, không push lại chính mình.
- Chưa deploy trong vòng code này; chủ dự án duyệt rồi mới triển khai.
