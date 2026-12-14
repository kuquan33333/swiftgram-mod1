# Swiftgram Business Suite — hồ sơ nâng cấp

Ngày lập: 2026-12-14. Nhánh duy nhất để phát triển: `upgrade/business-suite`. Baseline bất biến: `ba70f1b1fcca46cd8b0c4f5fbf0f6da923c0caca` (main). Đây là **đặc tả và audit Phase 0**, không phải phần mềm đã hoàn thành. Không đổi main, không merge, không tạo tag release, không chạy Actions giữa các phase. Mọi quyết định thay đổi phạm vi phải cập nhật bộ docs này.

## Mục tiêu
Một ứng dụng iOS native: Messenger hiện tại + Công cụ (Account, Proxy, CRM, Group, Content, Story, Campaign, Bot, AI, Automation, Task, Analytics). Local-first, không bắt buộc VPS, dùng các quyền/API Telegram chính thức; cloud tùy chọn cho Business Bot cần chạy độc lập điện thoại. Chỉ xử lý tài khoản chính chủ/ủy quyền, dữ liệu được phép, người nhận đồng ý; không khai thác session, thu thập khách lạ để quảng cáo, tăng tương tác giả hoặc né hạn chế tài khoản. Không cam kết bất kỳ proxy nào chống khóa acc.

## Tài liệu có thứ tự ưu tiên
1. [Audit và bằng chứng](01-audit.md) — baseline, điểm tích hợp, hạn chế.
2. [Đặc tả sản phẩm](02-product.md) — phạm vi, UI, tiêu chí nghiệm thu.
3. [Kiến trúc và dữ liệu](03-architecture.md) — module, storage, contract, task engine.
4. [Tài khoản, proxy và bảo mật](04-security.md) — migration, quyền, dữ liệu.
5. [Automation và AI](05-automation.md) — foreground, extension, Telegram Business, cloud.
6. [Lộ trình thi công](06-roadmap.md) — dependency, phase, quy tắc commit.
7. [Test và phát hành](07-test-release.md) — local tests, backlog native, một lượt Actions cuối.
8. [Sổ tiến độ](08-status.md) — sự thật đã làm, chưa làm, blocker và evidence.
9. [Master checklist](12-master-checklist.md) — requirement matrix, lỗi đã biết, thứ tự triển khai.
10. [Handover](13-handover.md) — trạng thái hiện tại và việc tiếp theo.
11. [Test ledger](14-test-ledger.md) — kết quả test chạy thật.
12. [Decisions](15-decisions.md) — quyết định đã chốt.

## Quy tắc
- Trước mỗi phase đọc docs này, CLAUDE.md và code tương ứng tại HEAD; không giả định API signature chưa kiểm chứng.
- Chỉ commit thay đổi liên quan trên nhánh nâng cấp, giữ nguyên main; không force push. Mỗi phase có evidence test và danh sách deferred.
- Không ghi pass khi chỉ đọc code, parse hoặc dùng mock. Không bỏ qua lỗi native. Đợt Actions cuối chỉ chạy sau khi mọi gate có thể thực hiện tại môi trường hiện tại đã đạt.
- Khi docs và code mâu thuẫn: audit lại và cập nhật docs, không tự sửa ngoài phạm vi.
