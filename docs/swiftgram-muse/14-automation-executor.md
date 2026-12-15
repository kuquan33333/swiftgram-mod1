# 14 — Automation Executor (thực thi quyết định automation)

Trạng thái: đã code trong staging, chưa push, chưa build IPA, chưa test iPhone thật.

## Vấn đề trước đây

`SGBusinessCoordinator.handleInbound` chỉ trả quyết định
(ignore / fixedRule / aiReply / humanHandoff); cả Zalo listener lẫn
Facebook poll đều bỏ qua quyết định (`_ = coordinator.handleInbound(...)`).
Rules đã lưu cũng không được nạp vào coordinator. Kết quả: automation
không bao giờ gửi được tin nào.

## Kiến trúc

- `Swiftgram/SGBusinessApp/Sources/AutomationExecutor.swift`
  (`SGAutomationExecutor`): nhận sự kiện đã chuẩn hoá + summary + customer
  + consent + route, gọi coordinator lấy quyết định, rồi thực thi:
  - `fixedRule`: render template `{ten}/{tên}/{name}`, tách bong bóng.
  - `aiReply`: gọi AI provider (config + khoá Keychain + catalog đã lưu);
    `needsHuman` → handoff kèm draft, không gửi.
  - `humanHandoff`: tạo việc + thông báo + nhật ký.
  - `ignore`: chỉ ghi nhật ký.
- `AutomationWiring.swift`: sender thật. Mọi bong bóng đi qua job queue
  bền vững của từng kênh, không gửi thẳng transport:
  - Zalo: `SGZaloWebClient.enqueueSend` (metadata automation) + drain loop
    nền tôn trọng spacing 8–25s/circuit/trần của client.
  - Facebook: `enqueueSend`/`enqueuePrivateReply` (comment giữ đúng
    conversation khách) + trần automation nguyên tử trong SQLite
    (`facebook-automation`, theo rateLimiter coordinator) + drain Graph.
  - Kênh chưa hỗ trợ (Telegram/personal): fail-closed → handoff.
- Route tường minh: `.zalo(isGroup)`, `.facebookMessage`,
  `.facebookPrivateReply(commentID)`, `.unsupported`. Comment không bị
  suy diễn thành tin thường.

## An toàn nhiều lớp

1. Coordinator quyết định lần đầu: kill switch, automation/platform off,
   tài khoản không gửi được, self/bot/system, tin cũ/tương lai, manual
   takeover, giờ làm việc (nay đã truyền working hours + phút trong ngày),
   consent/opt-out, keyword, AI.
2. Executor chống lặp/cooldown/trần theo hội thoại trước khi gọi AI:
   cooldown 12s, cửa sổ lặp 10 phút, tối đa 4 reply/hội thoại/cửa sổ.
   Trạng thái persist trong `safety_state` (SQLite), restart không reset.
3. Kiểm tra lại kill switch/automation/platform/tài khoản/takeover/
   consent/opt-out sau khi AI trả lời, trước khi xếp job.
4. Idempotency theo platform+tài khoản+hội thoại+tin đến+nguồn+chỉ số
   bong bóng; job queue từng kênh lo claim/retry/unknown.
5. Echo của chính automation (vân tay nội dung) không kích hoạt manual
   takeover; tin người thật gửi tay ghi takeover ngay.
6. AI không tự trả lời trong nhóm Zalo (`group-ai-disabled`); keyword
   trong nhóm vẫn chạy với các trần trên.
7. Xếp job lỗi một phần/toàn bộ → handoff kèm phần draft chưa gửi,
   không báo thành công giả.

## Handoff + nhật ký

- Việc handoff persist trong `safety_state`, gộp theo hội thoại+lý do
  trong 30 phút (quá cửa sổ mới thông báo lại), giữ draft, đặt
  `nextFollowUpAt` cho khách, đánh dấu summary `needsReply`.
- Thông báo local `automation_handoff` mở đúng hội thoại+tài khoản;
  chống trùng theo task+số lần thông báo. Không chiếm delegate thông
  báo của Swiftgram gốc.
- Nhật ký automation bền vững, trần 500 mục: quyết định, hành động,
  lý do, job IDs, handoff ID, preview ngắn. Không ghi key/token/cookie.

## Sửa kèm

- Rules nạp vào coordinator lúc khởi động và mỗi lần UI lưu rules.
- Facebook poll: tạo/gắn customer theo PSID, consent records, inbox
  summary, route comment/private-reply (trước đây customer luôn nil).
- Keyword matching bỏ dấu + ranh giới từ ("gia" khớp "giá", không khớp
  giữa từ khác); sự kiện timestamp tương lai >5 phút bị bỏ qua.
- `SGShopCatalog` thành Codable; app lưu/đọc catalog + working hours
  (`saveShopCatalog`/`saveWorkingHours`) — UI nhập catalog/giờ làm việc
  vẫn cần làm ở lượt UI.
- Zalo/Facebook `enqueueSend` nhận metadata; private reply nhận
  conversationID thật.

## Kiểm chứng (Linux, Swift 6.2.1, warnings-as-errors)

- Mock tests executor: 12/12 (`AutomationExecutorTests`): keyword Zalo,
  AI bong bóng Facebook, private reply, handoff+dedupe+thông báo,
  takeover vs automation echo, cooldown/lặp, enqueue lỗi/một phần,
  kill switch giữa lúc AI chạy, ngoài giờ làm việc, AI trong nhóm,
  restart giữ state/task/log.
- Module đã chạm (Core/AI/Zalo/Facebook): 123/123 tests pass.
- Parse 65/65 file Swift; preflight OK (63 file, 10 module).

## Chưa chứng minh / việc còn lại

- Chưa typecheck iOS SDK/Bazel cho `SGBusinessApp` (wiring/UI/push),
  chưa build Codemagic, chưa test iPhone/Zalo/Facebook thật.
- UI: màn hình việc handoff + nhật ký automation, nhập catalog/giờ làm
  việc; hiện mới có API `openHandoffTasks()`/`automationLog()`.
- Drain Zalo/Facebook chỉ chạy khi app còn sống; iOS đóng băng/vuốt xoá
  vẫn cần relay như đã ghi ở tài liệu trước.
- Consent qua từ khoá khách tự đăng ký/huỷ vẫn chưa có.
