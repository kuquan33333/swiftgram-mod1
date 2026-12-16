#!/usr/bin/env python3
"""Báo cáo thành phần IPA và rút gọn an toàn: bỏ Watch app + extension không cần cho chat/thông báo,
locale ngoài vi/en. Giữ NotificationService/Content. Không strip binary (tránh hỏng ký)."""
import os, sys, zipfile, collections

path = sys.argv[1] if len(sys.argv) > 1 else "build/artifacts/Swiftgram.ipa"
out = path.replace(".ipa", "-slim.ipa")
# GIỮ Share + NotificationService/Content: Share là đường chia sẻ file/tin từ
# app khác (Files, Safari...) vào Telegram; bỏ nó làm mất gửi file qua share sheet.
# Chỉ bỏ extension không liên quan chat/file/thông báo.
drop_ext = ("Watch", "Widget", "BroadcastUpload", "SiriIntents", "IntentsExtension")
keep_locale = ("vi.lproj", "en.lproj", "Base.lproj")

def keep(name):
    # Watch app nằm ở Payload/<App>.app/Watch/... (không phải PlugIns):
    # phải bỏ cả bundle này, không chỉ extension trong PlugIns.
    parts = name.split("/")
    if len(parts) >= 3 and parts[0] == "Payload" and parts[1].endswith(".app") and parts[2] == "Watch":
        return False
    if "/PlugIns/" in name:
        appex = next((part[:-6] for part in parts if part.endswith(".appex")), "")
        if any(appex == e or appex.endswith(e) for e in drop_ext):
            return False
    if ".lproj/" in name and not any(k in name for k in keep_locale):
        return False
    if name.endswith(".dSYM") or "/dSYMs/" in name:
        return False
    return True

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
if slim > 80:
    print(f"CẢNH BÁO: IPA slim {slim:.1f} MB vẫn vượt mục tiêu 80 MB. "
          "Telegram-iOS nền vốn lớn; cần cắt tính năng/thư viện gốc hoặc chấp nhận lớn hơn.")
else:
    print("IPA slim đạt mục tiêu <=80 MB")
