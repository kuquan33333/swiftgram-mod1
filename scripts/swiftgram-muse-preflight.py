#!/usr/bin/env python3
"""Preflight chống lặp lỗi Codemagic đã gặp ở ZolaKit/New Phim.
Chạy trước build dài: kiểm tra rẻ, fail nhanh trong vài giây.
"""
import pathlib, re, sys

root = pathlib.Path(__file__).resolve().parent.parent
errors = []

swift_files = sorted((root / "Swiftgram").rglob("*.swift"))
texts = {p: p.read_text(errors="ignore") for p in swift_files}

# 1) Trùng khai báo public cùng tên (lớp lỗi trùng decoder/ID file cũ)
seen = {}
for p, t in texts.items():
    for m in re.finditer(r"^public (?:final )?(?:struct|class|enum|protocol) ([A-Za-z0-9_]+)", t, re.M):
        name = m.group(1)
        if name in seen and seen[name] != p:
            errors.append(f"Trùng khai báo {name}: {seen[name]} và {p}")
        seen[name] = p

# 2) API iOS 17+ trong khi nền hỗ trợ thấp hơn (lỗi điều hướng iOS17/iOS16 cũ)
ios17 = ["NavigationStack", "navigationDestination", "ContentUnavailableView", "@Observable", "scrollContentBackground"]
for p, t in texts.items():
    if "SGSettingsUI" in str(p):
        continue
    for api in ios17:
        if api in t:
            errors.append(f"API mới {api} trong {p}: kiểm tra deployment target/availability")

# 3) Module mới phải có BUILD và được adapter link (lỗi file không vào target cũ)
adapter_build = (root / "Swiftgram/SGBusinessApp/BUILD").read_text() if (root / "Swiftgram/SGBusinessApp/BUILD").exists() else ""
for module in ["SGBusinessCore","SGBusinessStorage","SGBusinessUI","SGUnifiedInbox","SGProxyManager","SGZaloWeb","SGFacebookPage","SGAIEngine"]:
    if not (root / f"Swiftgram/{module}/BUILD").exists():
        errors.append(f"Thiếu BUILD cho {module}")
    if module not in adapter_build:
        errors.append(f"{module} chưa được SGBusinessApp link vào app")

# 4) Bí mật không được ghi cứng
for p, t in texts.items():
    if re.search(r"(sk-[A-Za-z0-9]{20,}|AIza[A-Za-z0-9_-]{20,}|xox[bap]-[A-Za-z0-9-]{10,})", t):
        errors.append(f"Nghi bí mật ghi cứng trong {p}")

# 5) codemagic.yaml phải fail rõ khi thiếu Xcode/secrets, có cache
yaml = (root / "codemagic.yaml").read_text() if (root / "codemagic.yaml").exists() else ""
for needle in ["TELEGRAM_API_ID", "Xcode_", "cache_paths"]:
    if needle not in yaml:
        errors.append(f"codemagic.yaml thiếu kiểm tra {needle}")

if errors:
    print("PREFLIGHT FAIL:")
    for e in errors:
        print("-", e)
    sys.exit(1)
print(f"PREFLIGHT OK: {len(swift_files)} file Swift, không trùng khai báo, module đã link, không bí mật ghi cứng.")
