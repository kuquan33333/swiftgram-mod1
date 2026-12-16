# 03 — Kiến trúc và logic toàn dự án

## 1. Sơ đồ tổng thể

```text
Swiftgram UI gốc
├─ Danh bạ / Cuộc gọi / Cài đặt: giữ nguyên, Cài đặt thêm Business Suite
└─ Chat container
   ├─ Telegram: danh sách và màn hình chat gốc
   ├─ Zalo: danh sách/chat module Zalo
   ├─ Facebook: danh sách/chat module Facebook
   └─ Tất cả: lớp tóm tắt hội thoại chung

Module mới trong Swiftgram/
├─ SGBusinessCore: mô hình chung, CRM, automation, campaign, task, policy
├─ SGBusinessStorage: SQLite, migration, backup, export
├─ SGBusinessUI: CRM, tài khoản, proxy, automation, campaign, báo cáo
├─ SGUnifiedInbox: tóm tắt hội thoại, lọc, tìm kiếm, badge, điều hướng
├─ SGZaloWeb: QR login, phiên, listener, gửi/nhận, proxy từng nick
├─ SGFacebookPage: OAuth/Page, webhook client, gửi/nhận chính thức
├─ SGAIEngine: nhà cung cấp AI, kho kiến thức, catalog, gợi ý/trả lời
└─ SGProxyManager: hồ sơ proxy, kiểm tra, gắn theo tài khoản, fail-closed

Adapter mỏng vào Telegram gốc
├─ TelegramAccountAdapter: tài khoản, peer, mở chat, sự kiện tin đến
├─ TelegramSettingsAdapter: thêm nhóm Business Suite vào Cài đặt
└─ TelegramChatAdapter: lối vào CRM/AI trong chat Telegram
```

## 2. Quy tắc phụ thuộc

- `SGBusinessCore` chỉ dùng Foundation, chạy test trên Linux.
- Storage không phụ thuộc UI.
- Zalo/Facebook/AI không phụ thuộc TelegramUI.
- UI phụ thuộc core/storage/adapter qua protocol.
- Chỉ adapter được chạm TelegramCore/AccountContext/TelegramUI.
- NotificationService không import Business UI/AI; nếu cần, chỉ đọc một subset rất nhỏ và đã kiểm chứng extension-safe.
- Mỗi module có `BUILD` riêng, warnings-as-errors, không vòng phụ thuộc.

## 3. Định danh thống nhất

Mọi dữ liệu phải gắn rõ nền tảng và tài khoản:

```text
Platform = telegram | zalo | facebookPage | facebookPersonal
AccountKey = platform + localAccountID
ConversationKey = AccountKey + remoteConversationID
CustomerKey = UUID nội bộ
CustomerIdentity = CustomerKey + Platform + remoteUserID + AccountKey
MessageKey = ConversationKey + remoteMessageID
```

Không dùng số điện thoại hoặc tên làm khoá chính. Gộp khách giữa các nền tảng phải có xem trước và xác nhận, không tự gộp mù.

## 4. Lớp tóm tắt hội thoại

Hộp thư Tất cả không sao chép toàn bộ lịch sử chat. Mỗi hội thoại chỉ lưu tóm tắt:

- nền tảng, tài khoản, mã hội thoại;
- tên, avatar URL/cache key, loại hội thoại;
- tin cuối rút gọn, thời gian, chưa đọc, ghim, tắt thông báo;
- trạng thái CRM, nhãn, khách liên kết, việc tiếp theo;
- lần đồng bộ cuối, trạng thái lỗi.

Telegram cập nhật tóm tắt từ adapter. Zalo/Facebook cập nhật từ listener/webhook. Danh sách sắp xếp theo ghim và thời gian, phân trang, gộp cập nhật theo lô để không giật.

## 5. Luồng tin đến

```text
Telegram/Zalo/Facebook nhận tin
→ chuẩn hoá thành InboundEvent
→ chống trùng theo MessageKey
→ cập nhật tóm tắt hội thoại và badge
→ liên kết CRM, chấm điểm, gắn nhãn
→ kiểm tra automation: bật/tắt, phạm vi, giờ, consent, takeover, giới hạn
→ luật cố định hoặc AI
→ hàng đợi gửi theo tài khoản
→ gửi qua đúng nền tảng/proxy
→ ghi nhật ký và trạng thái thật
```

Nếu kết quả gửi không rõ, trạng thái là `unknown`, không tự gửi lại. Phải đối soát trước khi retry.

## 6. Hàng đợi và giới hạn

- Mỗi tài khoản một hàng đợi tuần tự cho gửi tin; nhiều tài khoản chạy song song có giới hạn.
- Ưu tiên: trả lời khách đang chờ, tin người thật, automation, chiến dịch.
- Trần theo phút/giờ/ngày cho từng nick và từng loại hành động.
- Gặp giới hạn/chặn từ nền tảng: dừng nick liên quan, ghi lỗi, không đổi nick/IP.
- Chiến dịch chạy nền trong app khi còn sống; lịch dài hạn cần relay hoặc nhắc mở app.
- Mọi tác vụ có idempotency key, trạng thái, số lần thử, lỗi rút gọn, biên nhận.

Trạng thái tác vụ:

```text
draft → validated → queued → running → succeeded | failed | unknown
queued/running → paused | cancelRequested → cancelled
```

## 7. Automation và AI

Thứ tự quyết định:

1. Kill switch tổng và công tắc module.
2. Tài khoản còn hoạt động, không bị hạn chế; với Zalo: proxy đã gắn phải khoẻ, hoặc nick đã được chọn rõ "Không dùng proxy".
3. Hội thoại thuộc phạm vi được phép.
4. Không phải tin của chính mình, bot, hệ thống hoặc tin cũ.
5. Manual takeover và giờ làm việc.
6. Luật từ khoá/kịch bản cố định.
7. AI nếu được bật và có đủ dữ liệu.
8. Chuyển người thật nếu không chắc.

AI chỉ nhận dữ liệu tối thiểu: tin khách, ngữ cảnh ngắn, sản phẩm/giá liên quan, chính sách shop. Không gửi cookie, mật khẩu, API key, toàn bộ lịch sử CRM. Mọi câu trả lời tự động phải qua kiểm tra: không bịa giá, không hứa ngoài chính sách, không lộ dữ liệu khách khác.

## 8. Proxy

- Hồ sơ proxy lưu riêng, mật khẩu trong Keychain.
- Zalo: proxy tuỳ chọn theo nick. Chỉ chạy không proxy khi lựa chọn "Không dùng proxy" được lưu rõ cho nick đó; chưa cấu hình/chưa chọn không đồng nghĩa không-proxy.
- Nick Zalo đã gắn proxy: một URLSession/transport gắn proxy cố định; kiểm tra proxy trước khi bật nick và định kỳ thưa.
- Proxy đã gắn lỗi/chưa khoẻ: nick tạm dừng, hàng đợi giữ nguyên, thông báo rõ; tuyệt đối không tự fallback IP thật/không proxy. Bỏ proxy chỉ khi người dùng chọn rõ.
- Facebook: gắn proxy cố định khi áp dụng. Telegram: dùng cơ chế proxy gốc; proxy từng nick chỉ làm khi audit chứng minh lõi hỗ trợ an toàn.
- Không xoay IP, không đổi nick để né giới hạn.

## 9. Vòng đời app

- Mở app: tải tóm tắt hộp thư trước, khởi động listener theo thứ tự ưu tiên, không chặn màn hình đầu.
- Vào nền: giảm tần suất, giữ kết nối cần thiết trong giới hạn iOS, lưu trạng thái.
- Vuốt xoá app: Zalo/Facebook cá nhân dừng nghe; Telegram/Fanpage dựa vào push/relay.
- Đăng xuất/xoá nick: dừng listener, huỷ tác vụ, xoá phiên, hỏi xoá hay giữ CRM.
- Đổi tài khoản Telegram không làm đổi tài khoản gửi của tác vụ đang chạy.

## 10. Relay tuỳ chọn

Relay Fanpage hiện **chưa deploy** (code staging không đồng nghĩa đang chạy thật). Relay chỉ thêm khi cần 24/7 thật:

- Giữ phiên Zalo Web/Facebook Page webhook, nhận tin, chạy automation, gửi APNs.
- App iPhone là nơi quản trị và nhắn tay.
- Relay phải mã hoá phiên, phân quyền, nhật ký, sao lưu và xoá dữ liệu rõ ràng.
- Không đưa phiên Telegram MTProto lên relay trong kế hoạch này.
