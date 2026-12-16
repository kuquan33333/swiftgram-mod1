#!/usr/bin/env python3
"""Báo cáo thành phần IPA và rút gọn an toàn: bỏ Watch app + extension không cần cho chat/thông báo,
locale ngoài vi/en. Giữ Share + NotificationService/Content: Share là đường
chia sẻ file/tin từ app khác vào Telegram, Notification* là thông báo.
Không strip binary (tránh hỏng ký). Sau khi ghi tự verify: mọi appex
Share/Notification của IPA gốc phải còn trong IPA slim, mất là exit 1
(không lặng lẽ giao IPA hỏng)."""
import os, sys, zipfile, collections

path = sys.argv[1] if len(sys.argv) > 1 else "build/artifacts/Swiftgram.ipa"
out = path.replace(".ipa", "-slim.ipa")
# GIỮ Share + NotificationService/Content — kiểm tra giữ chạy TRƯỚC danh
# sách bỏ, nên appex tên chứa Share/Notification không bao giờ bị bỏ kể cả
# khi tên cũng khớp mẫu bỏ (vd ...Widget). Chỉ bỏ extension không liên
# quan chat/file/thông báo.
keep_ext_markers = ("Share", "Notification")
drop_ext = ("Watch", "Widget", "BroadcastUpload", "SiriIntents", "IntentsExtension")
keep_locale = ("vi.lproj", "en.lproj", "Base.lproj")

def keep(name):
    parts = name.split("/")
    if "/PlugIns/" in name:
        appex = next((part[:-6] for part in parts if part.endswith(".appex")), "")
        if any(marker in appex for marker in keep_ext_markers):
            return True
        if any(appex == e or appex.endswith(e) for e in drop_ext):
            return False
    # Watch app nằm ở Payload/<App>.app/Watch/... (không phải PlugIns):
    # phải bỏ cả bundle này, không chỉ extension trong PlugIns.
    if len(parts) >= 3 and parts[0] == "Payload" and parts[1].endswith(".app") and parts[2] == "Watch":
        return False
    # Locale so theo thành phần path nguyên vẹn, không so chuỗi con
    # (chuỗi con "en.lproj" khớp oan thư mục tên ...en.lproj khác).
    if any(part.endswith(".lproj") for part in parts) and not any(part in keep_locale for part in parts):
        return False
    if name.endswith(".dSYM") or "/dSYMs/" in name:
        return False
    return True

def appex_set(names):
    return {part for name in names for part in name.split("/") if part.endswith(".appex")}

zin = zipfile.ZipFile(path)
sizes = collections.Counter()
for i in zin.infolist():
    parts = i.filename.split("/")
    key = "/".join(parts[:3]) if len(parts) > 2 else i.filename
    sizes[key] += i.compress_size
print("Thành phần lớn nhất (nén):")
for k, v in sizes.most_common(15):
    print(f"  {v/1048576:8.1f} MB  {k}")

with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as zout:
    for i in zin.infolist():
        if keep(i.filename):
            zout.writestr(i, zin.read(i.filename))
orig = os.path.getsize(path) / 1048576
slim = os.path.getsize(out) / 1048576
print(f"IPA gốc {orig:.1f} MB -> slim {slim:.1f} MB")

# Verify read-back artifact cuối: extension gửi file/thông báo không được mất.
must_keep = {a for a in appex_set(zin.namelist())
             if any(marker in a for marker in keep_ext_markers)}
with zipfile.ZipFile(out) as zslim:
    missing = sorted(must_keep - appex_set(zslim.namelist()))
if missing:
    sys.exit(f"LỖI đóng gói: IPA slim làm mất extension {missing} — kiểm tra drop_ext trong scripts/slim-ipa.py")
print("Kiểm tra giữ Share/Notification trong IPA slim OK:", sorted(must_keep) or "(IPA gốc không có)")

if slim > 80:
    print(f"CẢNH BÁO: IPA slim {slim:.1f} MB vẫn vượt mục tiêu 80 MB. "
          "Telegram-iOS nền vốn lớn; cần cắt tính năng/thư viện gốc hoặc chấp nhận lớn hơn.")
else:
    print("IPA slim đạt mục tiêu <=80 MB")
