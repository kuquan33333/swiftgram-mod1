# 14 — Checklist pháp lý trước thương mại

> Tài liệu vận hành nội bộ, không phải tư vấn pháp lý. Trước khi bán, thu tiền, phát hành công khai hoặc xử lý dữ liệu khách thật ở quy mô thương mại, chủ dự án cần luật sư/chuyên gia tuân thủ tại Việt Nam và thị trường đích rà soát bản cuối.
>
> Nguyên tắc truyền thông bắt buộc: **không hứa Zalo không khoá, không hứa tự động hoá an toàn tuyệt đối, không hứa chạy nền 24/7 trên iOS khi chưa có relay và bằng chứng thiết bị thật.**

## 0. Cổng chặn phát hành thương mại

Chưa phát hành thương mại nếu còn bất kỳ mục nào sau đây:

- [ ] Chưa xác định pháp nhân/cá nhân vận hành, địa chỉ, email hỗ trợ, kênh khiếu nại và người phụ trách dữ liệu.
- [ ] Điều khoản, chính sách quyền riêng tư và hướng dẫn xoá dữ liệu chưa có URL công khai, ổn định, khớp nội dung trong app.
- [ ] Chưa rà soát GPL và chưa chuẩn bị mã nguồn tương ứng cho đúng bản IPA phát hành.
- [ ] Chưa có quyền sử dụng Fanpage/Meta App hoặc chưa qua App Review cho quyền cần thiết khi dùng ngoài vai trò thử nghiệm.
- [ ] Chưa hoàn tất đánh giá tác động xử lý dữ liệu cá nhân và chuyển dữ liệu ra nước ngoài khi thuộc trường hợp phải làm.
- [ ] Chưa có quy trình tiếp nhận yêu cầu xoá dữ liệu, sự cố dữ liệu, thu hồi token/khoá và thông báo người dùng.
- [ ] Tài liệu bán hàng còn câu chữ gây hiểu nhầm là sản phẩm chính thức của Telegram/Zalo/Meta hoặc bảo đảm không khoá nick.

## 1. Danh tính sản phẩm và nhãn hiệu

- [ ] Chốt tên thương mại, logo, bundle ID, tên nhà phát hành và mô tả không gây nhầm lẫn với Telegram, Swiftgram, Zalo, Facebook/Meta.
- [ ] Không dùng logo/icon/ảnh chụp giao diện của nền tảng theo cách hàm ý chứng thực, tài trợ hoặc liên kết chính thức.
- [ ] Ghi rõ trong app, trang bán hàng và tài liệu hỗ trợ: Zalo Web là kết nối không chính thức; Facebook Fanpage dùng kênh chính thức trong phạm vi quyền được cấp.
- [ ] Rà soát tên miền, tên app, từ khoá quảng cáo và nội dung onboarding để không hứa “không khoá”, “chống khoá tuyệt đối”, “spam không bị phát hiện” hoặc tương tự.
- [ ] Chuẩn bị cảnh báo trước lần kết nối Zalo đầu tiên và trước khi bật chiến dịch: rủi ro cảnh báo/hạn chế/khoá, trách nhiệm chủ tài khoản, khuyến nghị tài khoản phụ và sao lưu.

## 2. GPL, mã nguồn mở và giấy phép thành phần

Swiftgram/Telegram-iOS là nền GPL; bản phân phối phải được rà soát theo đúng phiên bản giấy phép và cách đóng gói thực tế.

- [ ] Lập inventory toàn bộ thành phần: Swiftgram/Telegram-iOS, module tự viết, thư viện Bazel, Rust/WebRTC/FFmpeg/rlottie, relay, mã tham khảo giao thức và asset/font/icon.
- [ ] Ghi cho từng thành phần: nguồn, phiên bản/commit, giấy phép, sửa đổi, cách liên kết/đóng gói, nghĩa vụ thông báo và cung cấp mã nguồn.
- [ ] Giữ nguyên copyright/license notices; đưa màn hình hoặc tệp “Giấy phép mã nguồn mở” vào bản phát hành.
- [ ] Chuẩn bị **corresponding source** cho đúng IPA/binary phát hành: mã nguồn đã sửa, script build/cài đặt, cấu hình cần thiết, không thiếu submodule/patch; kiểm tra người nhận build lại được theo hướng dẫn.
- [ ] Chọn phương thức cung cấp mã nguồn đúng GPL: kèm bản phân phối hoặc written offer còn hiệu lực, URL ổn định và người chịu trách nhiệm duy trì.
- [ ] Rà soát riêng mã/hằng giao thức học từ `zca-js` và mọi đoạn mã tham khảo khác; không sao chép mã khi chưa rõ giấy phép/tương thích GPL.
- [ ] Rà soát FFmpeg codec/build flags, WebRTC, thư viện mã hoá và asset để tránh giấy phép/patent/notice bị bỏ sót.
- [ ] Không dùng điều khoản thương mại để tước quyền GPL của người nhận đối với phần GPL; tách rõ phần dịch vụ/relay/nội dung độc quyền nếu có.
- [ ] Lưu bằng chứng phát hành: commit, checksum IPA, checksum gói mã nguồn, ngày phát hành, kênh phân phối và bản license đi kèm.

## 3. Telegram và Swiftgram

- [ ] Đọc điều khoản Telegram API/client hiện hành tại thời điểm phát hành; không mở rộng tính năng bypass read receipt, nội dung tự huỷ, giới hạn nền tảng hoặc Pro trả phí khi chưa có ý kiến pháp lý.
- [ ] Dùng `api_id/api_hash` đúng chủ thể đăng ký; không chia sẻ bí mật build; có quy trình xoay/thu hồi khi lộ.
- [ ] Không mạo danh client chính thức; không thu thập thông tin đăng nhập Telegram ngoài luồng gốc.
- [ ] Kiểm tra chính sách dữ liệu Telegram đối với CRM/automation, đặc biệt tin nhắn người dùng, nhóm, kênh và dữ liệu người không phải khách hàng.
- [ ] Xác nhận nghĩa vụ Swiftgram upstream về attribution, tên gọi, Pro và mã nguồn.

## 4. Zalo không chính thức

- [ ] Ghi rõ Zalo Web QR không phải API/kênh chính thức và có thể thay đổi/ngừng hoạt động.
- [ ] Không quảng bá khả năng né phát hiện, chống khoá hoặc gửi hàng loạt an toàn.
- [ ] Mặc định an toàn: chỉ khách đã tương tác/đồng ý, trần gửi, giãn cách, dừng khẩn cấp, circuit breaker, proxy fail-closed và cảnh báo khi nền tảng trả lỗi.
- [ ] Không thu thập mật khẩu Zalo; QR/cookie phiên chỉ lưu vùng bảo mật, có đăng xuất/xoá phiên và cảnh báo không chia sẻ.
- [ ] Có quy trình dừng tính năng Zalo nhanh khi giao thức đổi, có cảnh báo hàng loạt hoặc yêu cầu từ chủ sở hữu nền tảng.
- [ ] Đánh giá rủi ro điều khoản Zalo, quyền riêng tư của thành viên nhóm/người được quét và tính hợp pháp của việc thu thập dữ liệu từ nhóm.
- [ ] Không quét/lưu dữ liệu người không liên quan chỉ vì kỹ thuật cho phép; giới hạn mục đích, thời gian lưu và quyền truy cập.

## 5. Meta/Facebook Fanpage và App Review

- [ ] Xác định Meta App, pháp nhân, business verification, vai trò admin/developer/tester và Fanpage được phép kết nối.
- [ ] Chỉ xin quyền tối thiểu; lập bảng quyền → tính năng → dữ liệu → lý do → video chứng minh cho App Review.
- [ ] Kiểm tra nhu cầu App Review/Advanced Access cho `pages_messaging`, `pages_manage_metadata`, `pages_read_engagement`, `pages_show_list` và quyền phát sinh sau này.
- [ ] Chuẩn bị privacy policy URL, terms URL, data deletion instructions/callback, icon, mô tả use case và tài khoản/Page thử nghiệm cho reviewer.
- [ ] Tuân thủ cửa sổ nhắn tin 24 giờ, message tag/private reply và chính sách Messenger Platform; không dùng tag sai mục đích để gửi quảng cáo.
- [ ] Webhook phải xác thực chữ ký, chống trùng, giới hạn tần suất, không lưu payload thừa và có nhật ký không chứa token/nội dung nhạy cảm.
- [ ] App secret chỉ ở relay; Page token mã hoá/lưu Keychain phía app hoặc vault phía relay, có xoay/thu hồi và xoá khi ngắt kết nối.
- [ ] Relay phải xác thực từng thiết bị/khách hàng, phân quyền theo Page, chống rò chéo shop, có audit log và quy trình thu hồi credential.
- [ ] Không tự động hoá Facebook cá nhân/Messenger cá nhân trong bản thương mại khi chưa có đánh giá riêng về điều khoản, mã hoá đầu-cuối, checkpoint và quyền riêng tư.
- [ ] Theo dõi thay đổi Graph API version, chính sách nền tảng và lịch hết hạn quyền/token.

## 6. Nghị định 13/2023/NĐ-CP và dữ liệu cá nhân tại Việt Nam

Cần xác định vai trò của đơn vị vận hành và từng shop: bên kiểm soát, bên xử lý, hoặc đồng kiểm soát đối với từng luồng dữ liệu.

### 6.1. Bản đồ dữ liệu và căn cứ xử lý

- [ ] Lập data map: chủ thể, loại dữ liệu, nguồn, mục đích, căn cứ xử lý, nơi lưu, bên nhận, quốc gia xử lý, thời gian lưu, biện pháp bảo mật và cách xoá.
- [ ] Phân loại dữ liệu cá nhân cơ bản/nhạy cảm; đặc biệt rà soát nội dung tin nhắn, vị trí, danh bạ, ảnh, giọng nói, dữ liệu trẻ em và thông tin tài chính.
- [ ] Chỉ thu thập tối thiểu cho CRM/hộp thư/automation; tắt thu thập không cần thiết theo mặc định.
- [ ] Có cơ chế đồng ý riêng, rõ mục đích cho tiếp thị/chiến dịch; lưu bằng chứng đồng ý gồm thời gian, nguồn, nội dung/phiên bản thông báo và phạm vi.
- [ ] Tôn trọng rút đồng ý/opt-out ngay trong hàng đợi và chiến dịch đang chờ; không gửi sau khi khách yêu cầu dừng.
- [ ] Thông báo quyền riêng tư dễ hiểu trước thu thập: đơn vị xử lý, mục đích, loại dữ liệu, bên nhận, chuyển nước ngoài, thời gian lưu, quyền của chủ thể và kênh liên hệ.

### 6.2. Quyền của chủ thể dữ liệu

- [ ] Quy trình tiếp nhận/xác minh/xử lý yêu cầu biết, truy cập, chỉnh sửa, rút đồng ý, hạn chế, phản đối và xoá dữ liệu.
- [ ] SLA nội bộ, người phụ trách, mẫu phản hồi, nhật ký xử lý và cách xử lý yêu cầu liên quan dữ liệu do shop kiểm soát.
- [ ] Xuất dữ liệu cho chủ thể/shop ở định dạng dùng được, không kèm token/cookie/khoá bí mật.
- [ ] Xoá dữ liệu đồng bộ ở app, relay, hàng đợi, sao lưu do đơn vị vận hành kiểm soát và nhà cung cấp xử lý phụ khi áp dụng.
- [ ] Hướng dẫn xoá dữ liệu công khai và trong app khớp nhau; không bắt người dùng gửi mật khẩu/OTP/token để yêu cầu xoá.

### 6.3. Hồ sơ đánh giá và chuyển dữ liệu

- [ ] Lập/cập nhật hồ sơ đánh giá tác động xử lý dữ liệu cá nhân theo Nghị định 13, lưu tại đơn vị và sẵn sàng cung cấp khi cơ quan có thẩm quyền yêu cầu.
- [ ] Nếu dữ liệu chuyển ra ngoài Việt Nam qua AI, proxy, relay, cloud, APNs hoặc nhà cung cấp nước ngoài: lập hồ sơ đánh giá tác động chuyển dữ liệu cá nhân ra nước ngoài, xác định bên nhận/quốc gia/biện pháp bảo vệ và nghĩa vụ thông báo theo quy định hiện hành.
- [ ] Ký điều khoản xử lý dữ liệu với relay/cloud/AI/proxy/support tool; giới hạn mục đích, bảo mật, xử lý phụ, xoá/trả dữ liệu và thông báo sự cố.
- [ ] Rà soát dữ liệu trẻ em, dữ liệu nhạy cảm và trường hợp cần đồng ý riêng/đánh giá bổ sung.
- [ ] Đào tạo nhân sự hỗ trợ: không xin mật khẩu/OTP/cookie/token, không tải danh sách khách lên công cụ chưa duyệt, nguyên tắc tối thiểu quyền truy cập.

### 6.4. Bảo mật và sự cố

- [ ] Mã hoá khi truyền/lưu, Keychain cho bí mật, phân quyền, nhật ký truy cập, sao lưu mã hoá, kiểm thử khôi phục và xoá an toàn.
- [ ] Kế hoạch ứng phó sự cố: phát hiện, cô lập, thu hồi token/khoá, đánh giá phạm vi, thông báo cơ quan/chủ thể khi thuộc trường hợp phải thông báo, khắc phục và hậu kiểm.
- [ ] Diễn tập sự cố rò token Page, cookie Zalo, khoá AI, relay credential và tệp sao lưu.
- [ ] Chính sách lưu giữ/xoá tự động cho tin nhắn, nhật ký, job terminal, payload webhook, token thiết bị và bản sao lưu.

## 7. AI, proxy và nhà cung cấp phụ

- [ ] Danh sách nhà cung cấp AI/proxy/cloud/relay, quốc gia xử lý, dữ liệu gửi, thời gian lưu của nhà cung cấp và lựa chọn không huấn luyện nếu có.
- [ ] Cảnh báo khi dùng gateway AI tuỳ chỉnh: nội dung và API key được gửi tới endpoint đó.
- [ ] Không gửi dữ liệu khách không cần thiết vào prompt; che/thu gọn số điện thoại, địa chỉ, thông tin thanh toán khi không cần.
- [ ] Kiểm tra đầu ra AI về giá, tồn kho, chính sách, nội dung cấm và chuyển người thật khi không chắc.
- [ ] Proxy: nguồn hợp pháp, quốc gia/IP, nhật ký của nhà cung cấp, không dùng proxy để né giới hạn nền tảng hoặc che giấu lạm dụng.
- [ ] Có nút ngắt AI/proxy/relay, xoay khoá và xoá cấu hình/bí mật.

## 8. App Store, ký app và phân phối

- [ ] Xác định kênh phân phối hợp pháp: App Store, TestFlight, enterprise hay sideload; không hứa push/extension khi ký ESign chưa chứng minh entitlement.
- [ ] Privacy Nutrition Labels, PrivacyInfo.xcprivacy, required-reason APIs, export compliance/mã hoá và age rating khớp hành vi thật.
- [ ] Nếu app tạo tài khoản, có xoá tài khoản trong app theo yêu cầu nền tảng; nếu chỉ kết nối tài khoản bên thứ ba, hướng dẫn ngắt/xoá dữ liệu rõ ràng.
- [ ] Kiểm tra entitlements sau ký: Push, App Group, Keychain sharing, associated domains, background modes và extension.
- [ ] Không thu thập dữ liệu qua SDK/bên thứ ba ngoài khai báo; inventory SDK và privacy manifest của từng SDK.
- [ ] Chuẩn bị tài khoản demo, ghi chú reviewer, video luồng Fanpage/CRM và giải thích kết nối không chính thức khi cần.

## 9. Thương mại, thanh toán và hỗ trợ

- [ ] Điều khoản bán hàng: giá, thuế, gia hạn, hoàn tiền, giới hạn dịch vụ, SLA, ngừng dịch vụ và trách nhiệm dữ liệu.
- [ ] Không bán cam kết doanh thu, không khoá nick, phân phối tin hoặc khả năng né chính sách nền tảng.
- [ ] Hoá đơn/chứng từ, bảo vệ người tiêu dùng, quảng cáo và khuyến mại theo thị trường bán.
- [ ] Kênh hỗ trợ, thời gian phản hồi, quy trình khiếu nại và leo thang sự cố dữ liệu.
- [ ] Kế hoạch ngừng dịch vụ: thông báo trước, xuất dữ liệu, xoá relay/token và duy trì nghĩa vụ mã nguồn GPL.

## 10. Bằng chứng nghiệm thu pháp lý

- [ ] Bản điều khoản/quyền riêng tư trong app khớp URL công khai và có số phiên bản/ngày hiệu lực.
- [ ] Ảnh/video onboarding cảnh báo Zalo, consent campaign, opt-out, xoá nick/khách, ngắt Fanpage và xoá dữ liệu.
- [ ] Kiểm thử yêu cầu xoá dữ liệu đầu-cuối trên app + relay + sao lưu do vận hành kiểm soát.
- [ ] Kiểm thử thu hồi Page token, khoá AI, proxy password, relay credential và cookie Zalo.
- [ ] Gói mã nguồn GPL tương ứng với IPA phát hành đã kiểm tra checksum và khả năng build lại.
- [ ] Hồ sơ Meta App Review, quyền được cấp và ngày hết hạn/điều kiện duy trì.
- [ ] Hồ sơ Nghị định 13, data map, danh sách nhà cung cấp phụ và đánh giá chuyển dữ liệu nước ngoài.
- [ ] Biên bản rà soát cuối của chủ dự án/luật sư, danh sách rủi ro còn chấp nhận và người phê duyệt phát hành.

## 11. Việc cần chủ dự án cung cấp/chốt

1. Pháp nhân/cá nhân vận hành, địa chỉ, email hỗ trợ và người phụ trách dữ liệu.
2. Tên thương mại cuối, kênh phân phối/ký app và thị trường bán.
3. URL điều khoản, quyền riêng tư, xoá dữ liệu và hỗ trợ.
4. Meta App/Fanpage, trạng thái business verification/App Review.
5. Relay/cloud/AI/proxy sẽ dùng thật và quốc gia xử lý dữ liệu.
6. Thời gian lưu tin nhắn/nhật ký/sao lưu và SLA xử lý yêu cầu dữ liệu.
7. Phương thức cung cấp mã nguồn GPL cho bản phát hành.
