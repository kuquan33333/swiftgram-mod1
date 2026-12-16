# 27. Connector API ngân hàng & vận chuyển cấu hình được (generic)

Trạng thái: code ở staging, chưa push/build/deploy, chưa nối hãng cụ thể
nào, chưa test iPhone. Đây là connector **generic theo hợp đồng JSON do
app định nghĩa** — không phải API của một ngân hàng/hãng vận chuyển cụ
thể, không bịa endpoint/khoá của hãng chưa xác minh.

## Nguyên tắc

- Người dùng tự cấu hình: địa chỉ máy chủ https (relay/dịch vụ trung
  gian của shop, hoặc API hãng cấp cho tài khoản của họ nếu trả đúng
  dạng JSON này hoặc qua relay chuyển đổi), đường dẫn, cách xác thực
  (không xác thực / Bearer / API key header riêng / Basic), ánh xạ tên
  trường JSON, ánh xạ trạng thái vận đơn.
- Khoá API/token/mật khẩu và khoá kiểm chữ ký webhook cất **Keychain**
  (`connector.<id>.secret`, `connector.<id>.webhook-secret`), không nằm
  trong cấu hình/SQLite/log/backup. Cấu hình (không bí mật) lưu
  safety_state `crm.external-connectors.v1`. Xoá toàn bộ dữ liệu
  Business xoá cả hai (wipe safety_state + Keychain deleteAll sẵn có).
- Không nhập mật khẩu đăng nhập ngân hàng/OTP: chỉ API key/token hãng
  hoặc dịch vụ trung gian cấp cho việc này. UI ghi rõ điều này.
- Tiền ngân hàng kéo về vào **hộp chờ đối soát, không tự gán đơn**:
  gợi ý khớp mã đơn DH… trong nội dung/số tiền còn thiếu như ghi tay,
  người bán xác nhận mới gán. Chống trùng theo mã giao dịch + số tiền
  + chiều tiền, kể cả với khoản đã ghi tay trước đó.
- Trạng thái vận đơn chỉ áp khi chuyển trạng thái hợp lệ theo luật
  hiện có (`canTransition`); trạng thái lạ chưa ánh xạ thì bỏ qua và
  báo, không đoán. COD/phí chỉ cập nhật khi máy chủ báo số dương.
- Đồng bộ thủ công bằng nút "Đồng bộ ngay" (chưa có lịch nền: iOS
  không hứa chạy nền đều; không giả lập tự động 24/7).

## Hai cách nhận dữ liệu

1. **REST**: app chủ động hỏi máy chủ.
   - Ngân hàng: `GET {base}/{transactionsPath}?since=<ISO8601>`
   - Vận chuyển: `GET {base}/{trackingPath}` với `{trackingCode}` thay
     bằng mã vận đơn, hỏi từng kiện đang giao (trần 50 kiện/lần).
2. **Hộp thư webhook**: app iOS không có địa chỉ công khai để hãng gọi
   webhook trực tiếp. Relay của người dùng nhận webhook từ hãng, xếp
   hàng sự kiện; app kéo `GET {base}/{eventsPath}?since=<ISO8601>` và
   kiểm chữ ký **HMAC-SHA256 hex của chuỗi `payload`** bằng khoá
   webhook trước khi xử lý. Sai chữ ký = bỏ sự kiện, báo rõ.

## Hợp đồng JSON generic (mặc định, sửa được qua ánh xạ trường)

Ngân hàng (REST): mảng tại `data`, mỗi phần tử:

```json
{"id": "FT001", "amount": 500000, "content": "DH12345678 thanh toan",
 "date": "2026-12-16T10:00:00Z"}
```

`amount` có dấu: dương tiền vào, âm tiền ra/hoàn; nhận số hoặc chuỗi
("1.500.000", "1,500,000đ"). `date` nhận ISO8601, epoch giây/mili-giây,
`yyyy-MM-dd HH:mm:ss`, `dd/MM/yyyy HH:mm:ss` (giờ máy).

Vận chuyển (REST): object tại `data`:

```json
{"trackingCode": "ABC123", "status": "out_for_delivery",
 "codAmount": 350000, "carrierFee": 30000}
```

Webhook qua relay: mảng tại `data`, mỗi sự kiện
`{"type": "bank.transaction"|"carrier.status", "payload": "<JSON gốc dạng chuỗi>", "signature": "<HMAC-SHA256 hex của payload>"}`;
payload là object giao dịch/vận đơn như trên.

Ánh xạ trạng thái mặc định là các mã tiếng Anh thông dụng của hợp đồng
generic (delivered, in_transit, out_for_delivery, ...), người dùng sửa
theo máy chủ/hãng của họ trong mục nâng cao của form.

An toàn gọi mạng: chỉ https, không user:pass trong URL, chặn chuyển
hướng sang host khác/giao thức khác (header khoá không rò sang nơi
khác), timeout 20s, trần phản hồi 2MB, lỗi HTTP dịch sang tiếng Việt
(401/403 = khoá/quyền, 404 = sai đường dẫn, 429 = giới hạn tần suất).

## File đã thêm/sửa

- Mới `SGBusinessCore/Sources/ExternalConnectors.swift`: cấu hình +
  kiểm tra hợp lệ, client generic (transport trừu tượng), phân tích
  JSON theo ánh xạ trường, kiểm chữ ký webhook, lập kế hoạch nhập
  tiền/cập nhật vận đơn.
- Mới `SGBusinessCore/Tests/ExternalConnectorTests.swift`: 15 test.
- Mới `SGBusinessApp/Sources/ExternalConnectorApp.swift`: lưu cấu hình
  + Keychain, URLSession transport thật, đồng bộ qua đúng
  `savePayment`/`saveShipment` hiện có, kiểm tra kết nối không ghi
  dữ liệu.
- Mới `SGBusinessUI/Sources/ConnectorScreens.swift`: danh sách kết nối
  + form cấu hình (SecureField cho khoá, để trống khi sửa = giữ khoá
  cũ), đồng bộ/kiểm tra/xoá. Lối vào: CRM → Đơn hàng, đối soát & vận
  chuyển → "Kết nối ngân hàng & vận chuyển".
- Sửa `BusinessScreens.swift` (HomeData/Actions/SGCRMView),
  `CRMOrderScreens.swift` (SGOrdersView + lối vào),
  `BusinessApp.swift` (homeData/uiActions). Không đổi BUILD (glob sẵn
  bao phủ file mới), không đổi schema SQLite.

## Kiểm chứng đã chạy (Linux, Swift 6.2.1)

- `ExternalConnectorTests` 15/15 + `PaymentShippingTests` 10/10,
  warnings-as-errors. Toàn bộ Core 143 test: 1 fail có sẵn từ trước ở
  kỳ vọng byte VietQR (doc 19 đã ghi), không liên quan vòng này.
- Harness chạy thật Core+Storage(SQLite)+file tầng app với stub
  `SGBusinessApp` đúng chữ ký và mock transport: lưu cấu hình, đồng bộ
  ngân hàng ghi 2 khoản vào hộp chờ, gợi ý khớp mã đơn, đồng bộ lần 2
  chống trùng, vận chuyển cập nhật đã giao giữ COD, kiểm tra kết nối,
  xoá kết nối giữ tiền đã đồng bộ — 13/13 PASS.
- Parse Swift 5 file UI/app đã chạm OK; preflight + self-test OK
  (128 file, iOS 15).
- Chưa typecheck SwiftUI/Xcode, chưa build Codemagic, chưa test iPhone,
  chưa gọi máy chủ thật nào. Keychain thật chỉ kiểm được trên iPhone
  (Linux không có Security nên harness dùng kết nối không xác thực).

## Cần anh cấp để nối hãng thật (từng hãng một)

Connector generic chỉ chạy khi có máy chủ trả đúng hợp đồng trên. Để
nối một ngân hàng/hãng cụ thể cần anh quyết định/cấp, không tự suy:

1. **Ngân hàng**: ngân hàng nào; tài khoản doanh nghiệp/cá nhân có
   được cấp API sao kê/biến động số dư không (nhiều ngân hàng chỉ cấp
   cho doanh nghiệp qua hợp đồng), hay dùng dịch vụ trung gian đọc
   biến động (tên dịch vụ, gói, điều khoản giữ thông tin đăng nhập —
   cân nhắc rủi ro nếu dịch vụ đòi mật khẩu ngân hàng). Cần: địa chỉ
   API/relay, API key/token + quyền đọc giao dịch, tài liệu trường dữ
   liệu thật để đặt ánh xạ, giới hạn tần suất.
2. **Hãng vận chuyển** (GHN/GHTK/Viettel Post/...): tài khoản shop tại
   hãng, API token hãng cấp (thường trong trang quản trị shop của
   hãng), tài liệu API tra vận đơn + mã trạng thái thật của hãng để
   đặt ánh xạ, hãng có webhook không và relay nhận webhook đặt ở đâu
   (cần máy chủ công khai chạy 24/7 nếu dùng webhook).
3. **Relay** (nếu dùng): nơi chạy (VPS/Cloudflare Worker/...), miền
   https, khoá webhook hai phía thống nhất. App không tự deploy relay.
4. Quyết định: đồng bộ thủ công như hiện tại có đủ không, hay cần
   lịch nền/thông báo khi có tiền vào (cần relay + APNs, việc riêng).

Chưa có các mục trên thì kết nối để trống, đối soát/vận chuyển ghi tay
vẫn hoạt động như cũ. Cấu hình kết nối chưa đưa vào sao lưu mã hoá
(khoá không bao giờ vào backup; cấu hình nhập lại khi đổi máy) — bổ
sung sau nếu anh muốn.
