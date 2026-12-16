# 19 — CRM vận hành: đơn hàng, lịch hẹn, catalog, gộp/nhập khách

Cập nhật: 16/12/2026, staging, chưa push, chưa build IPA, chưa test iPhone.

## Audit trước khi bổ sung

Kế hoạch ở `01-product-and-scope.md` đã có CRM gồm lịch hẹn, đơn hàng,
VietQR, sản phẩm/catalog AI, nhập CSV/TXT/vCard/XLSX và gộp khách đa nền
tảng. Trước vòng này staging mới có một phần lõi:

- Schema SQLite có bảng `appointments`, `products`, `orders` nhưng chưa có
  model lịch hẹn, chưa CRUD đơn/lịch/sản phẩm và chưa màn hình thao tác.
- `SGOrder` + `SGVietQR` đã có logic tổng tiền/CRC nhưng chưa lưu đơn,
  chưa cấu hình tài khoản nhận tiền, chưa hiện mã QR.
- `SGShopCatalog`/`SGProduct` đã nối AI và lưu UserDefaults nhưng chưa có
  màn hình nhập sản phẩm/kiến thức; bảng `products` chưa được đồng bộ.
- Nhập CSV/vCard đã có parser; TXT chưa có. Gộp khách chưa có xem trước,
  cảnh báo hay chuyển dữ liệu liên quan.
- Doanh thu hôm nay trong CRM chưa lấy từ đơn thật.

## Đã bổ sung

### Đơn hàng & VietQR

- Màn hình trong CRM: lọc đang xử lý/chờ thanh toán/đã xong/tất cả, tạo,
  sửa, xem chi tiết, xoá đơn chưa thu tiền, chuyển trạng thái theo luật
  `draft -> awaitingPayment -> paid -> shipped -> delivered`, huỷ ở các
  trạng thái cho phép. Đơn đã giao/đã huỷ không mở lại; đơn đã thu tiền
  không sửa món/tiền/khách và không xoá hẳn.
- Chọn sản phẩm từ catalog hoặc nhập tay, số lượng, phí giao hàng, giảm
  giá, ghi chú, tổng tiền. Lưu SQLite bảng `orders` kèm payload đầy đủ;
  khách không tồn tại thì không tạo đơn mồ côi.
- Trừ tồn kho đúng một lần khi ghi đã thanh toán, hoàn kho khi huỷ đơn đã
  trừ; thiếu tồn kho theo dõi được thì chặn ghi đã thanh toán và báo rõ
  sản phẩm còn bao nhiêu. Cập nhật điểm/giai đoạn khách theo đơn đã thu.
- Cấu hình tài khoản nhận VietQR (BIN 6 số, số tài khoản, tên chủ tài
  khoản) lưu trong SQLite `safety_state`; hiện hình QR bằng CoreImage,
  đúng tổng tiền và nội dung mã đơn ngắn, sao chép chuỗi VietQR. Chưa cấu
  hình đúng thì không tạo QR hỏng.
- Doanh thu hôm nay tính từ đơn đã thu tiền cập nhật trong ngày.

### Lịch hẹn & nhắc việc

- Model `SGAppointment`, CRUD SQLite bảng `appointments`, lọc sắp tới/
  quá hạn/đã xong/tất cả, tạo/sửa/xoá/đánh dấu xong, nhắc trước
  0/5/15/30/60 phút hoặc 1 ngày.
- Đặt thông báo local trên máy theo giờ nhắc; huỷ nhắc khi xong/xoá/quá
  hạn. Chưa cấp quyền thông báo thì lịch vẫn lưu và UI báo cảnh báo rõ.
  Nạp dữ liệu Business Suite đặt lại nhắc cho lịch còn hạn bằng cùng mã
  thông báo nên không nhắc trùng.
- Badge/việc cần chăm tính cả khách có lịch quá hạn hoặc trong hôm nay.

### Sản phẩm & kiến thức AI

- Màn hình thêm/sửa/xoá sản phẩm (giá, tồn kho tuỳ chọn, lựa chọn, từ
  khoá), mục kiến thức shop, phí giao hàng và mức giảm giá đã công bố.
- Lưu vào `SGShopCatalog` hiện có để AI dùng ngay; đồng bộ phần
  id/tên/giá/tồn kho vào bảng `products`. Chuẩn hoá và chặn tên trống,
  trùng mã sản phẩm, kiến thức thiếu tiêu đề/nội dung, giảm giá ngoài
  0–100%.

### Gộp & nhập khách

- Xem trước gộp: tên/số giữ lại, số tài khoản liên hệ, số đơn/lịch sẽ
  chuyển, cảnh báo khác tên, khác số, cùng nick khác tài khoản khách và
  opt-out. Xác nhận mới gộp.
- Gộp trong một giao dịch SQLite: đơn, lịch hẹn, hội thoại, ghi chú,
  nhãn, consent, metadata job đang chờ và danh tính chuyển sang hồ sơ
  chính; hồ sơ phụ bị xoá sau cùng. Opt-out và thu hồi đồng ý thắng.
- Nhập TXT bằng chọn file hoặc dán danh sách, xem trước khách/lỗi từng
  dòng; nhận dạng `Tên | SĐT | nhãn`, `Tên - SĐT`, `Tên SĐT`, chỉ SĐT.
  Cùng màn hình nhập CSV/vCard theo parser sẵn có và xuất CSV. Trùng số
  điện thoại với khách sẵn có bị bỏ qua, không ghi đè hồ sơ cũ.

## Kiểm chứng đã chạy

- Swift 6.2.1 Linux: `SGBusinessCore`, `SGBusinessStorage`, `SGAIEngine`
  biên dịch `-warnings-as-errors`; toàn bộ test Core/Storage/AI typecheck.
- Harness chạy thật trên Linux với SQLite hệ thống: TXT, VietQR, catalog
  AI, lưu/reopen đơn-lịch-sản phẩm, chặn đơn mồ côi, gộp khách chuyển
  đơn/lịch và thu hồi consent thắng — 20/20 kiểm tra đạt.
- Parse Swift cho UI/app đã chạm; preflight staging và `--self-test` đạt.
- Chưa typecheck SwiftUI/UIKit bằng Xcode/Bazel, chưa build IPA, chưa
  test iPhone thật (QR quét bằng app ngân hàng, quyền thông báo, chọn
  file, Dynamic Type/dark mode).

## Còn thiếu / chưa làm

- Ảnh sản phẩm, bật/tắt bán từng sản phẩm, danh sách ngân hàng chọn
  sẵn theo BIN (hiện nhập BIN thủ công có hướng dẫn).
- Gửi VietQR/sản phẩm/lịch hẹn trực tiếp từ composer chat; hiện thao tác
  trong CRM, sao chép mã VietQR để gửi tay.
- Đối soát thanh toán tự động/webhook ngân hàng: người dùng vẫn kiểm tra
  tiền vào rồi bấm đã thanh toán. Vận chuyển mới có trạng thái giao,
  chưa có hãng vận chuyển/mã vận đơn/phí theo địa chỉ.
- Bấm thông báo lịch hẹn chưa mở thẳng hồ sơ khách/lịch hẹn; thông báo
  chỉ nhắc trên máy và phụ thuộc quyền thông báo iOS.
- Ghi chú/lịch sử chăm sóc riêng trong hồ sơ khách. Báo cáo doanh thu
  và xuất XLSX ở vòng riêng (RevenueReport/XLSXExport).

## Bổ sung 16/12/2026 (staging, chưa push/build/iPhone): XLSX + backup v2

- **Nhập XLSX** (`SGBusinessCore/XLSXImport.swift`, thuần Swift không
  thư viện): đọc ZIP stored/deflate + inflate RFC 1951 + XML tối thiểu
  (sharedStrings, inlineStr, rich text, sheet đầu tiên theo
  workbook/rels), chỉ lấy giá trị đã lưu trong ô, không chạy công
  thức/macro. Trần: file 10MB, giải nén 32MB, 20.000 dòng, 64 cột
  (chống zip-bomb). Nhận diện cột Tên/SĐT/Nhãn (kể cả "Họ tên", "Số
  điện thoại"), không tiêu đề thì cột 1/2/3 = tên/SĐT/nhãn (CSV không
  tiêu đề cũng giữ dòng đầu, trước đây bị nuốt làm tiêu đề). Ô số mất
  số 0 đầu (901234567) và dạng 8490.../khoa học được sửa đúng hai
  dạng đó; trùng số báo lỗi từng dòng như CSV. UI màn Gộp & nhập khách
  nhận `.xlsx` (kể cả file đổi đuôi nhưng ruột ZIP).
- **Sao lưu mã hoá v2**: thêm đơn hàng, lịch hẹn, catalog AI (sản
  phẩm/kiến thức/phí/giảm giá) và tài khoản nhận VietQR vào cùng file
  mã hoá PBKDF2 + ChaCha20-Poly1305; vẫn không chứa token/cookie/API
  key/mật khẩu proxy. File v1 cũ khôi phục được. Xem trước hiện số
  đơn/lịch/sản phẩm + có VietQR hay không.
- **Luật khôi phục**: dữ liệu hiện tại thắng khi trùng mã — đơn đã thu
  tiền không bị bản cũ hạ trạng thái, tài khoản nhận tiền đang dùng
  không bị đổi lặng lẽ, catalog hiện tại giữ nguyên phần trùng; backup
  bổ sung phần máy chưa có, đơn/lịch của khách không tồn tại bị bỏ
  (không mồ côi), không trừ tồn kho lại, lịch còn hạn được đặt lại
  nhắc trên máy. Ghi lỗi một phần thì báo rõ số mục chưa lưu.
- Kiểm chứng Linux: `XLSXBackupTests` 8/8 (fixture XLSX deflate/stored
  thật, backup v2 round-trip + preview, v1 decode, gộp an toàn) trong
  bộ Core; module Core/Zalo/Storage biên dịch warnings-as-errors.
  Chưa typecheck SwiftUI/Xcode, chưa chọn file thật trên iPhone,
  chưa khôi phục trên máy thứ hai.
- **Xuất XLSX + CSV Excel** (`SGBusinessCore/XLSXExport.swift`, thuần
  Swift): ZIP stored + XML Office Open XML một trang tính, đóng băng
  dòng tiêu đề + bộ lọc; điểm/tiền là ô số, SĐT là chữ giữ số 0 đầu,
  tên bắt đầu "=" không thành công thức (inlineStr). Màn Gộp & nhập
  khách xuất `.xlsx` và CSV có BOM/CRLF để Excel đọc đúng dấu; sửa
  luôn parser CSV không nhận CRLF (Swift gộp thành một Character).
- **Báo cáo doanh thu theo kỳ** (`SGBusinessCore/RevenueReport.swift`
  + màn `SGRevenueReportView` trong CRM): theo ngày (30 ngày)/tuần
  (12 tuần)/tháng (12 tháng), chỉ đơn đã thu tiền tính doanh thu theo
  `updatedAt`, mốc trống vẫn hiện, kèm trung bình đơn, chờ thanh toán,
  đơn huỷ, khách/sản phẩm bán chạy nhất kỳ; xuất `.xlsx`/CSV Excel.
- Kiểm chứng Linux bổ sung: `RevenueXLSXExportTests` 7/7, file XLSX
  xuất đọc lại bằng openpyxl đúng SĐT dạng chữ/điểm dạng số, toàn bộ
  Core 107 test còn 1 fail có sẵn ở kỳ vọng byte VietQR (code đúng
  15 byte, test chờ 16), preflight + self-test đạt, parse Swift UI đã
  chạm đạt. Chưa typecheck SwiftUI/Xcode, chưa test iPhone/Excel thật
  trên máy anh.
