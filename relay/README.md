# Swiftgram Relay — Facebook Fanpage + APNs

Cloudflare Worker giữ bí mật phía server cho app Swiftgram Muse: webhook
Messenger, đổi OAuth code, hàng đợi sự kiện khi app offline, đăng ký thiết
bị và gửi APNs. App không chứa app secret hay APNs key.

## Endpoint

| Method | Đường | Việc |
|---|---|---|
| GET | `/health` | Kiểm tra relay sống |
| GET | `/facebook/webhook` | Meta verify challenge (`hub.*`) |
| POST | `/facebook/webhook` | Nhận webhook, xác thực `X-Hub-Signature-256`, chống trùng, xếp hàng KV, push APNs |
| GET | `/facebook/oauth/callback` | Meta chuyển code/state về, relay chuyển tiếp vào app qua `swiftgram-business://facebook-oauth` cho ASWebAuthenticationSession |
| POST | `/facebook/oauth/exchange` | `{code, redirect_uri}` → user token (đổi tiếp long-lived), secret ở env |
| POST | `/devices/register` | App đăng ký APNs token + `page_ids` (khớp `SGAPNSRegistration`) |
| GET | `/events?page_id=` | App kéo sự kiện đúng Page; thiếu `page_id` bị từ chối |
| POST | `/events/ack` | `{page_id, keys:[...]}` xoá sự kiện đã xử lý đúng scope Page |

Chống trùng theo `page_id + message_id/comment_id` (3 ngày), sự kiện giữ
7 ngày, giới hạn tần suất webhook/OAuth, body tối đa 256 KB. Push APNs
payload `sg_type=facebook_message` khớp `SGFBRelayPush` phía app; token
APNs chết (410) tự xoá thiết bị. Thiếu cấu hình APNs thì bỏ qua push,
webhook vẫn xếp hàng.

## Triển khai

```bash
cd relay
npm test
npx wrangler kv namespace create EVENTS
npx wrangler kv namespace create DEVICES
# Điền 2 id vào wrangler.toml
npx wrangler secret put FB_APP_ID
npx wrangler secret put FB_APP_SECRET
npx wrangler secret put FB_VERIFY_TOKEN   # tự đặt chuỗi ngẫu nhiên dài
npx wrangler secret put APNS_TEAM_ID
npx wrangler secret put APNS_KEY_ID
npx wrangler secret put APNS_KEY_P8       # dán nội dung file .p8
npx wrangler secret put RELAY_API_KEY     # BẮT BUỘC >=32 ký tự; thiếu/ngắn relay fail-closed 503
npx wrangler deploy
```

Sau deploy, trong Meta App dashboard:

1. Thêm sản phẩm Messenger/Webhooks, callback URL
   `https://<worker>/facebook/webhook`, verify token đúng `FB_VERIFY_TOKEN`.
2. Subscribe fields: `messages`, `messaging_postbacks`, `feed`.
3. App Review quyền `pages_messaging` nếu dùng Page ngoài vai trò
   dev/tester của Meta App.
4. Redirect URI của Facebook Login khai đúng `https://<worker>/facebook/oauth/callback` (app tự dựng từ địa chỉ relay đã lưu).

APNs cần Apple Developer: key `.p8` đúng Team ID, bundle ID đúng bản ký
thật, entitlement Push Notifications còn sau khi ký ESign/TestFlight.
Môi trường sandbox/production do app khai khi đăng ký thiết bị.

## Lưu ý vận hành

- Mọi endpoint của app bắt buộc header `X-Relay-Key` đúng `RELAY_API_KEY`;
  thiết bị `page_ids` rỗng không nhận push của Page nào.
- `RELAY_API_KEY` hiện là credential dùng chung: máy nào có khoá đều gọi được
  relay trong scope Page khai báo. Thương mại nhiều khách/thiết bị cần cấp
  credential riêng từng thiết bị, thu hồi/xoay khoá và gắn quyền theo Page.
- Không ghi bí mật vào code, `wrangler.toml` hay log. Token người dùng chỉ
  trả về app qua HTTPS, relay không lưu token.
- KV giới hạn tần suất là cửa sổ cố định gần đúng; quy mô lớn chuyển
  Durable Object/Queue.
- Sự kiện echo của Page bị lọc, không push lại chính mình.
- Chưa deploy trong vòng code này; chủ dự án duyệt rồi mới triển khai.
