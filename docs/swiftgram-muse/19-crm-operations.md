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

- Nhập XLSX, ảnh sản phẩm, bật/tắt bán từng sản phẩm, danh sách ngân
  hàng chọn sẵn theo BIN (hiện nhập BIN thủ công có hướng dẫn).
- Gửi VietQR/sản phẩm/lịch hẹn trực tiếp từ composer chat; hiện thao tác
  trong CRM, sao chép mã VietQR để gửi tay.
- Đối soát thanh toán tự động/webhook ngân hàng: người dùng vẫn kiểm tra
  tiền vào rồi bấm đã thanh toán. Vận chuyển mới có trạng thái giao,
  chưa có hãng vận chuyển/mã vận đơn/phí theo địa chỉ.
- Bấm thông báo lịch hẹn chưa mở thẳng hồ sơ khách/lịch hẹn; thông báo
  chỉ nhắc trên máy và phụ thuộc quyền thông báo iOS.
- Ghi chú/lịch sử chăm sóc riêng trong hồ sơ khách, báo cáo doanh thu
  theo kỳ/khách/sản phẩm và sao lưu mã hoá chưa gồm đơn/lịch/catalog/
  tài khoản VietQR (backup hiện gồm tài khoản/khách/cấu hình).
