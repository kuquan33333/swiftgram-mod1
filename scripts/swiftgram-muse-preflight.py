#!/usr/bin/env python3
"""Preflight chống lặp lỗi Codemagic đã gặp ở ZolaKit/New Phim/Swiftgram.

Chạy trước build dài (vài giây, không cần Xcode/Bazel):
  python3 scripts/swiftgram-muse-preflight.py            # kiểm tra repo hiện tại
  python3 scripts/swiftgram-muse-preflight.py --self-test # tự chứng minh bắt được lỗi mẫu

Phạm vi quét Swift: CHỈ các module Muse dưới đây (+ SGSettingsUI chỉ kiểm
import-vs-dep vì đó là file upstream được sửa). Nhờ vậy chạy trong repo gốc
đầy đủ cũng không quét nhầm toàn bộ Telegram-iOS.

Giới hạn thật (không hứa quá): đây là kiểm tra tĩnh bằng pattern, KHÔNG thay
typecheck Bazel/Xcode. Không bắt chắc được: private xuyên file (chỉ cảnh báo
heuristic), sai tên trường/optional, API mới ngoài danh sách pattern, lỗi link
native, submodule hỏng nội dung. Những lớp đó vẫn cần test Linux
warnings-as-errors + log Codemagic thật.
"""
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile

MUSE_MODULES = [
    "SGBusinessCore", "SGBusinessStorage", "SGBusinessUI", "SGBusinessApp",
    "SGUnifiedInbox", "SGProxyManager", "SGZaloWeb", "SGFacebookPage",
    "SGAIEngine",
]
# File upstream Muse có sửa: chỉ kiểm import có dep tương ứng, không quét API/trùng tên.
LINK_ONLY_MODULES = ["SGSettingsUI"]
# PostboxImportCheck chỉ áp cho code Business MỚI của Muse. Module Swiftgram
# gốc (SGTranslate, SGTelegramUIExtensions, ChatControllerImplExtension, ...)
# import Postbox từ upstream và đã nằm trong AllowedImporters của repo gốc —
# quét cả Swiftgram/ sẽ flag oan và chết preflight (build 87eed7d, 16/12/2026).
POSTBOX_BUSINESS_MODULES = MUSE_MODULES + ["SGPeerInfoRows"]
# Module Muse phải được adapter SGBusinessApp link (trừ chính adapter).
ADAPTER_MUST_LINK = [m for m in MUSE_MODULES if m != "SGBusinessApp"]

SYSTEM_MODULES = {
    "Foundation", "FoundationNetworking", "SwiftUI", "UIKit", "AppKit",
    "XCTest", "SQLite3", "Security", "CFNetwork", "MessageUI", "WebKit",
    "Combine", "AVFoundation", "Photos", "PhotosUI", "UserNotifications",
    "CryptoKit", "Network", "Darwin", "Dispatch", "Observation", "os",
    "CoreGraphics", "CoreImage", "CoreLocation", "MapKit", "StoreKit", "AuthenticationServices",
    "UniformTypeIdentifiers", "QuickLook", "SafariServices", "Intents",
    "LocalAuthentication",
    "WidgetKit", "ActivityKit", "SwiftData", "CoreData", "BackgroundTasks",
}

# API SwiftUI/Foundation theo bản iOS giới thiệu. Chỉ pattern chắc chắn, ít false-positive.
# Deployment target lấy từ minimum_os_version trong BUILD (mặc định 15.0 nếu không thấy).
API_MIN_IOS = {
    "NavigationStack": 16, "navigationDestination": 16,
    "scrollContentBackground": 16, "ShareLink": 16, "NavigationSplitView": 16,
    "ContentUnavailableView": 17, "@Observable": 17, "symbolEffect": 17,
    "sensoryFeedback": 17, "PhaseAnimator": 17, "containerRelativeFrame": 17,
    "scrollTargetBehavior": 17, "scrollTransition": 17,
    "PhotosPicker": 16, "presentationDetents": 16,
    "scrollDismissesKeyboard": 16, "toolbarBackground": 16,
    "LabeledContent": 16, "ViewThatFits": 16,
    # MainActor.assumeIsolated chỉ có từ iOS 17 (đã dính ở
    # FanpageAuthPresenter, audit Lane A 16/12/2026).
    "assumeIsolated": 17, "withObservationTracking": 17,
}

SECRET_PATTERNS = [
    r"sk-ant-[A-Za-z0-9_-]{20,}",
    r"sk-[A-Za-z0-9]{32,}",
    r"AIza[A-Za-z0-9_-]{30,}",
    r"ghp_[A-Za-z0-9]{30,}",
    r"github_pat_[A-Za-z0-9_]{30,}",
    r"xox[bap]-[A-Za-z0-9-]{10,}",
    r"AKIA[A-Z0-9]{16}",
    r"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----",
    r"Bearer [A-Za-z0-9._-]{24,}",
]


def strip_comments_and_strings(text):
    """Bỏ comment dòng và chuỗi literal để quét API/khai báo không dính chữ trong comment."""
    text = re.sub(r'"""(?:.|\n)*?"""', '""', text)
    text = re.sub(r'"(?:\\.|[^"\\])*"', '""', text)
    text = re.sub(r"//[^\n]*", "", text)
    return text


def parse_build(text):
    """Trả (deps target names, glob patterns, minimum_os_versions). Bỏ dòng comment
    để dep bị comment-out (vd //Swiftgram/SGAPI cũ) không tính là đã link."""
    lines = [ln for ln in text.splitlines() if not ln.strip().startswith("#")]
    body = "\n".join(lines)
    deps = set()
    for raw in re.findall(r'"((?://|:)[^"]+)"', body):
        deps.add(raw.rsplit(":", 1)[-1].rsplit("/", 1)[-1])
    globs = re.findall(r'glob\(\s*\[([^\]]*)\]', body, re.S)
    patterns = []
    for g in globs:
        patterns += re.findall(r'"([^"]+)"', g)
    min_os = [float(v) for v in re.findall(r'minimum_os_version\s*=\s*"([0-9.]+)"', body)]
    return deps, patterns, min_os


def glob_to_regex(pattern):
    out, i = "", 0
    while i < len(pattern):
        if pattern.startswith("**/", i):
            out += "(?:.*/)?"; i += 3
        elif pattern.startswith("**", i):
            out += ".*"; i += 2
        elif pattern[i] == "*":
            out += "[^/]*"; i += 1
        else:
            out += re.escape(pattern[i]); i += 1
    return re.compile("^" + out + "$")


def strip_build_strings_and_comments(text):
    """BUILD là Starlark: comment chỉ bằng #. Bỏ chuỗi (dep "//Swiftgram/..."
    là chuỗi hợp lệ) và comment # trước khi quét comment // /* */ sai cú pháp
    (lỗi e6ff622: BUILD chứa // chết build sau ~17 giây)."""
    text = re.sub(r'"""(?:.|\n)*?"""', '""', text)
    text = re.sub(r"'''(?:.|\n)*?'''", "''", text)
    text = re.sub(r'"(?:\\.|[^"\\])*"', '""', text)
    text = re.sub(r"'(?:\\.|[^'\\])*'", "''", text)
    text = re.sub(r"#[^\n]*", "", text)
    return text


def parse_string_tuple(text, var_name):
    """Đọc tuple/list chuỗi gán cho var_name trong script Python (slim/inject)."""
    m = re.search(var_name + r"\s*=\s*[\(\[]([^\)\]]*)[\)\]]", text)
    if not m:
        return None
    return re.findall(r"'([^']+)'|\"([^\"]+)\"", m.group(1)) and [
        a or b for a, b in re.findall(r"'([^']+)'|\"([^\"]+)\"", m.group(1))]


def check(root):
    errors, warnings, infos = [], [], []
    swiftgram = root / "Swiftgram"
    modules = {}
    min_os_values = []

    for name in MUSE_MODULES + LINK_ONLY_MODULES:
        mod_dir = swiftgram / name
        build = mod_dir / "BUILD"
        if not build.exists():
            errors.append(f"Thiếu BUILD cho module {name} (file Swift sẽ không vào target)")
            continue
        deps, patterns, min_os = parse_build(build.read_text(errors="ignore"))
        min_os_values += min_os
        files = {}
        for p in sorted(mod_dir.rglob("*.swift")):
            files[p.relative_to(mod_dir).as_posix()] = p.read_text(errors="ignore")
        modules[name] = {"deps": deps, "patterns": patterns, "files": files, "dir": mod_dir}
        if name in MUSE_MODULES and not files:
            errors.append(f"Module {name} không có file Swift nào trong staging/repo")

    # swift_library khong co attr sdk_frameworks (loi Codemagic 2026-12-16):
    # framework SDK phai dung linkopts -framework.
    for build_file in sorted(root.rglob("BUILD")):
        if "sdk_frameworks" in build_file.read_text(errors="ignore"):
            errors.append(f"{build_file.relative_to(root)} dung sdk_frameworks - swift_library khong co attr nay, dung linkopts -framework")

    # PostboxImportCheck: chỉ code Business mới không được import Postbox
    # (dùng TelegramEngine wrappers). Upstream Swiftgram/TelegramUI import
    # Postbox hợp lệ; file đã khai trong submodules/Postbox/AllowedImporters.txt
    # cũng được phép, khớp đúng cổng PostboxImportCheck của repo gốc.
    allowed_importers = set()
    allowed_file = root / "submodules/Postbox/AllowedImporters.txt"
    if allowed_file.exists():
        for line in allowed_file.read_text(errors="ignore").splitlines():
            entry = line.strip()
            if entry and not entry.startswith("#"):
                allowed_importers.add(entry.lstrip("./"))
    postbox_candidates = set()
    for name in POSTBOX_BUSINESS_MODULES:
        mod_dir = swiftgram / name
        if mod_dir.exists():
            postbox_candidates.update(mod_dir.rglob("*.swift"))
    # File tích hợp Business nằm ngoài Swiftgram/ (vd TelegramUI/SGBusinessIntegration.swift)
    for swift_path in root.rglob("SGBusiness*.swift"):
        postbox_candidates.add(swift_path)
    for swift_path in sorted(postbox_candidates):
        rel_path = swift_path.relative_to(root).as_posix()
        if rel_path in allowed_importers:
            continue
        if re.search(r"^\s*(?:@\w+\s+)*import\s+Postbox\b",
                     swift_path.read_text(errors="ignore"), re.M):
            errors.append(f"{rel_path} import Postbox (PostboxImportCheck) - dung EnginePeer/TelegramEngine wrappers")
    min_ios = min(min_os_values) if min_os_values else 15.0
    if not min_os_values:
        errors.append("Không module nào khai minimum_os_version — deployment target không rõ")
    elif len(set(min_os_values)) != 1 or min_os_values[0] != 15.0:
        errors.append(f"minimum_os_version không nhất quán: {sorted(set(min_os_values))}, phải đồng nhất 15.0")

    # 1) Glob coverage: mọi file Swift phải được BUILD glob bao phủ
    for name, mod in modules.items():
        regexes = [glob_to_regex(p) for p in mod["patterns"]]
        for rel in mod["files"]:
            if not (rel.startswith("Sources/") or rel.startswith("Tests/")):
                errors.append(f"{name}/{rel}: nằm ngoài Sources/Tests, BUILD glob sẽ bỏ qua file này")
            elif not any(r.match(rel) for r in regexes):
                errors.append(f"{name}/{rel}: không glob nào trong {name}/BUILD bao phủ (lỗi file không vào target cũ)")

    # 2) Trùng khai báo top-level trong CÙNG module+target (khác module trùng tên là hợp lệ)
    decl_re = re.compile(
        r"^(?:public |internal |open )?(?:final )?(struct|class|enum|protocol|actor|typealias) ([A-Za-z_][A-Za-z0-9_]*)",
        re.M)
    for name in MUSE_MODULES:
        if name not in modules:
            continue
        for scope in ("Sources", "Tests"):
            seen = {}
            for rel, text in modules[name]["files"].items():
                if not rel.startswith(scope + "/"):
                    continue
                clean = strip_comments_and_strings(text)
                for m in decl_re.finditer(clean):
                    decl = m.group(2)
                    if decl in seen:
                        errors.append(
                            f"Trùng khai báo {decl} trong {name}/{scope}: {seen[decl]} và {rel} "
                            f"(lớp lỗi trùng decoder/khai báo cũ)")
                    seen[decl] = rel

    # 3) Import phải có dep trong BUILD của module đó
    import_re = re.compile(r"^(?:@testable |@_exported )?import ([A-Za-z_][A-Za-z0-9_]*)", re.M)
    for name, mod in modules.items():
        for rel, text in mod["files"].items():
            for imp in sorted(set(import_re.findall(text))):
                if imp in SYSTEM_MODULES or imp == name:
                    continue
                if imp not in mod["deps"]:
                    errors.append(
                        f"{name}/{rel} import {imp} nhưng {name}/BUILD không khai dep {imp} "
                        f"(module chưa link — build Bazel sẽ chết ở link/typecheck)")

    # 4) Adapter SGBusinessApp phải link đủ module Muse; SGSettingsUI link adapter+UI
    if "SGBusinessApp" in modules:
        for name in ADAPTER_MUST_LINK:
            if name not in modules["SGBusinessApp"]["deps"]:
                errors.append(f"{name} chưa được SGBusinessApp link vào app (dep bị thiếu hoặc bị comment-out)")
    if "SGSettingsUI" in modules:
        for name in ("SGBusinessApp", "SGBusinessUI"):
            if name not in modules["SGSettingsUI"]["deps"]:
                errors.append(f"SGSettingsUI/BUILD thiếu dep {name}: lối vào Business Suite sẽ không link")

    # 5) API mới hơn deployment target (pattern thận trọng, tôn trọng availability guard)
    for name in MUSE_MODULES:
        if name not in modules:
            continue
        for rel, text in modules[name]["files"].items():
            if rel.startswith("Tests/"):
                continue
            clean = strip_comments_and_strings(text)
            for api, ver in API_MIN_IOS.items():
                if ver <= min_ios:
                    continue
                if not re.search(r"(?<![A-Za-z0-9_])" + re.escape(api) + r"(?![A-Za-z0-9_])", clean):
                    continue
                if re.search(r"(?:#available|@available)\(iOS %d" % ver, text):
                    continue
                errors.append(
                    f"API iOS {ver} '{api}' trong {name}/{rel} nhưng deployment target là iOS {min_ios:g} "
                    f"và file không có availability guard (lỗi điều hướng iOS17/iOS16 cũ)")

    # 5b) API SwiftUI đã deprecated: build warnings-as-errors sẽ chết ở typecheck.
    # Chỉ bắt dạng modifier .accentColor( — Color.accentColor không dính.
    for name in MUSE_MODULES:
        if name not in modules:
            continue
        for rel, text in modules[name]["files"].items():
            if rel.startswith("Tests/"):
                continue
            clean = strip_comments_and_strings(text)
            for pat, repl in ((r"\.autocapitalization\(", ".textInputAutocapitalization(...)"),
                              (r"\.disableAutocorrection\(", ".autocorrectionDisabled(...)"),
                              (r"\.accentColor\(", ".tint(...)")):
                if re.search(pat, clean):
                    errors.append(
                        f"API deprecated '{pat[2:-2]}' trong {name}/{rel} — thay bằng {repl} "
                        f"(iOS 15, warnings-as-errors)")

    # 6) Bí mật ghi cứng + dấu vết merge conflict
    for name, mod in modules.items():
        for rel, text in mod["files"].items():
            for pat in SECRET_PATTERNS:
                if re.search(pat, text):
                    errors.append(f"Nghi bí mật ghi cứng ({pat[:18]}…) trong {name}/{rel}")
            if re.search(r"^(<{7}|={7}|>{7}) ", text, re.M):
                errors.append(f"Dấu vết merge conflict chưa giải quyết trong {name}/{rel}")

    # 6b) NSLock.lock()/unlock() trực tiếp trong thân async func: Swift
    # báo 'unavailable from asynchronous contexts', warnings-as-errors
    # biến thành lỗi biên dịch (đã dính PrivacyApp/ProviderWiring).
    # Chỉ bắt câu lệnh trực tiếp ở mức thụt thân hàm (closure đồng bộ
    # lồng bên trong thụt sâu hơn nên không dính false-positive).
    for name in MUSE_MODULES:
        if name not in modules:
            continue
        for rel, text in modules[name]["files"].items():
            lines = text.splitlines()
            for idx, line in enumerate(lines):
                if not re.search(r"\bfunc\b", line):
                    continue
                decl, j = line, idx
                while "{" not in decl and j + 1 < len(lines) and j - idx < 6:
                    j += 1
                    decl += " " + lines[j]
                if not (re.search(r"\)\s*async\b", decl) and "{" in decl):
                    continue
                indent = len(line) - len(line.lstrip())
                depth, started = 0, False
                for k in range(idx, len(lines)):
                    depth += lines[k].count("{") - lines[k].count("}")
                    if "{" in lines[k]:
                        started = True
                    if started and k > idx:
                        stmt = lines[k]
                        if (len(stmt) - len(stmt.lstrip()) == indent + 4
                                and not stmt.lstrip().startswith("//")
                                and re.search(r"\.(?:lock|unlock)\(\)", stmt)):
                            errors.append(
                                f"NSLock trực tiếp trong async func ở {name}/{rel}:{k + 1} "
                                f"('{stmt.strip()}') — Swift cấm lock/unlock trong ngữ cảnh async, "
                                f"warnings-as-errors sẽ chết biên dịch; khoá trong closure đồng bộ/helper")
                    if started and depth <= 0:
                        break

    # 7) Cảnh báo heuristic: private top-level bị file khác cùng module nhắc tới
    for name in MUSE_MODULES:
        if name not in modules:
            continue
        privates = {}
        for rel, text in modules[name]["files"].items():
            for m in re.finditer(
                    r"^(?:private|fileprivate) (?:final )?(?:struct|class|enum|protocol|actor|typealias|func) ([A-Za-z_][A-Za-z0-9_]*)",
                    text, re.M):
                if len(m.group(1)) >= 8:
                    privates.setdefault(m.group(1), set()).add(rel)
        for decl, owners in privates.items():
            for rel, text in modules[name]["files"].items():
                if rel in owners:
                    continue
                if re.search(r"(?<![A-Za-z0-9_])" + re.escape(decl) + r"(?![A-Za-z0-9_])",
                             strip_comments_and_strings(text)):
                    warnings.append(
                        f"Nghi private xuyên file: '{decl}' khai private ở {sorted(owners)[0]} "
                        f"nhưng {name}/{rel} có nhắc tới — kiểm tra tay (heuristic, không chặn build)")

    # 8) codemagic.yaml
    yaml_path = root / "codemagic.yaml"
    yaml_text = yaml_path.read_text(errors="ignore") if yaml_path.exists() else ""
    if not yaml_text:
        errors.append("Thiếu codemagic.yaml ở gốc repo")
    else:
        if re.search(r"^\t", yaml_text, re.M) or re.search(r"^ +\t", yaml_text, re.M):
            errors.append("codemagic.yaml có tab thụt dòng — YAML cấm tab, Codemagic sẽ từ chối file")
        errors += check_codemagic(yaml_text, warnings, root)
        if re.search(r'api_(?:id|hash)"?\s*:\s*"?[0-9a-fA-F]{8,}', yaml_text):
            errors.append("codemagic.yaml ghi cứng api_id/api_hash — phải dùng $TELEGRAM_API_ID/$TELEGRAM_API_HASH từ env")

    # 8a) BUILD comment // hoặc /* */: Starlark chỉ nhận comment #. Đây là
    # lỗi e6ff622 (build chết ~17 giây). Quét mọi BUILD Muse chạm tới
    # (Swiftgram/** + overlay TelegramUI) sau khi bỏ chuỗi/comment # để
    # dep "//Swiftgram/..." và URL trong comment không báo oan. Trong repo
    # gốc đầy đủ, BUILD upstream hợp lệ Starlark nên không báo oan.
    build_files = sorted((root / "Swiftgram").rglob("BUILD")) if (root / "Swiftgram").exists() else []
    telegramui = root / "submodules" / "TelegramUI"
    if telegramui.exists():
        build_files += sorted(telegramui.rglob("BUILD"))
    for build_path in build_files:
        stripped = strip_build_strings_and_comments(build_path.read_text(errors="ignore"))
        for lineno, line in enumerate(stripped.splitlines(), 1):
            if "//" in line or "/*" in line:
                rel = build_path.relative_to(root).as_posix()
                errors.append(
                    f"{rel}:{lineno} có comment // hoặc /* */ — BUILD/Starlark chỉ nhận "
                    f"comment # (lỗi e6ff622 chết build ~17 giây): {line.strip()[:80]}")
                break

    # 8a2) Slim: nội dung script, không chỉ tồn tại. drop_ext chứa
    # Share/Notification hoặc mất verify read-back là giao IPA mất gửi
    # file/thông báo; ngưỡng cảnh báo 80 MB phải còn.
    slim_path = root / "scripts" / "slim-ipa.py"
    if not slim_path.exists():
        errors.append("Thiếu scripts/slim-ipa.py — bước rút gọn IPA trong codemagic.yaml sẽ chết sau build dài")
    else:
        slim_text = slim_path.read_text(errors="ignore")
        try:
            compile(slim_text, str(slim_path), "exec")
        except SyntaxError as exc:
            errors.append(f"scripts/slim-ipa.py lỗi cú pháp Python: {exc}")
        drop_ext = parse_string_tuple(slim_text, "drop_ext")
        if drop_ext is None:
            errors.append("scripts/slim-ipa.py thiếu drop_ext — không kiểm chứng được slim bỏ extension nào")
        else:
            for kept in ("Share", "Notification", "NotificationService", "NotificationContent"):
                if kept in drop_ext:
                    errors.append(
                        f"scripts/slim-ipa.py drop_ext chứa '{kept}' — slim phải GIỮ Share/Notification "
                        f"(gửi file qua share sheet + thông báo), cấm bỏ")
        if "keep_ext_markers" not in slim_text or '"Share"' not in slim_text or '"Notification"' not in slim_text:
            errors.append("scripts/slim-ipa.py thiếu keep_ext_markers Share/Notification kiểm tra trước drop_ext")
        if "sys.exit" not in slim_text or "must_keep" not in slim_text:
            errors.append("scripts/slim-ipa.py thiếu verify read-back must_keep + sys.exit — "
                          "slim làm mất Share/Notification sẽ lặng lẽ giao IPA hỏng")
        for locale in ("vi.lproj", "en.lproj", "Base.lproj"):
            if locale not in slim_text:
                errors.append(f"scripts/slim-ipa.py thiếu locale giữ '{locale}' — slim sẽ bỏ ngôn ngữ cần thiết")
        if not re.search(r"slim\s*>\s*80", slim_text):
            errors.append("scripts/slim-ipa.py thiếu cảnh báo dung lượng slim >80 MB (mục tiêu IPA <=80 MB)")

    # Mọi script Python codemagic.yaml gọi phải tồn tại (thiếu là chết sau build dài).
    for script_rel in sorted(set(re.findall(r"scripts/[\w.-]+\.py", yaml_text))):
        if not (root / script_rel).exists():
            errors.append(f"codemagic.yaml gọi {script_rel} nhưng file không tồn tại trong repo/staging")

    # 8b) Face ID: PrivacyApp dùng LAContext nhưng staging/repo không có
    # Info.plist overlay của app gốc để khai NSFaceIDUsageDescription.
    # Điểm chèn chắc chắn là scripts/inject-alternate-icons.py (hậu xử lý
    # IPA, trước slim): thiếu khoá này iOS không hiện Face ID. Cổng này
    # chặn việc script bị sửa mất phần chèn/verify hoặc codemagic bỏ bước.
    inject_path = root / "scripts" / "inject-alternate-icons.py"
    if not inject_path.exists():
        errors.append("Thiếu scripts/inject-alternate-icons.py — không có điểm chèn "
                      "NSFaceIDUsageDescription/CFBundleAlternateIcons vào Info.plist IPA")
    else:
        inject_text = inject_path.read_text(errors="ignore")
        try:
            compile(inject_text, str(inject_path), "exec")
        except SyntaxError as exc:
            errors.append(f"scripts/inject-alternate-icons.py lỗi cú pháp Python: {exc}")
        if "CFBundleIcons~iphone" not in inject_text:
            errors.append("scripts/inject-alternate-icons.py thiếu CFBundleIcons~iphone — "
                          "iPhone đọc khoá ~iphone, chỉ chèn CFBundleIcons thì đổi biểu tượng sẽ bị iOS từ chối")
        # Danh sách ICONS trong inject phải khớp danh sách cổng biểu tượng
        # trong codemagic.yaml, lệch một tên là icon đó không đổi được.
        inject_icons = parse_string_tuple(inject_text, "ICONS")
        gate = re.search(r"required=\[([^\]]*)\]", yaml_text)
        gate_icons = [a or b for a, b in re.findall(r"'([^']+)'|\"([^\"]+)\"", gate.group(1))] if gate else []
        if not inject_icons:
            errors.append("scripts/inject-alternate-icons.py thiếu danh sách ICONS biểu tượng thay thế")
        elif gate_icons and inject_icons != gate_icons:
            errors.append(
                f"Danh sách biểu tượng lệch nhau: inject ICONS={inject_icons} nhưng cổng "
                f"codemagic.yaml required={gate_icons} — phải khớp từng tên")
        if "NSFaceIDUsageDescription" not in inject_text:
            errors.append("scripts/inject-alternate-icons.py thiếu NSFaceIDUsageDescription — "
                          "Face ID khoá Business Suite (LAContext) sẽ không hiện nếu Info.plist gốc thiếu khoá")
        if "FACE_ID_KEY" not in inject_text or "sys.exit" not in inject_text:
            errors.append("scripts/inject-alternate-icons.py thiếu verify read-back + sys.exit cho "
                          "NSFaceIDUsageDescription — chèn hỏng sẽ lặng lẽ giao IPA thiếu khoá Face ID")

    # 9) Path thuộc repo gốc: có thì kiểm, không có (staging) thì ghi rõ
    for rel in ("versions.json", "build_number_offset",
                "build-system/Make/Make.py", "build-system/Make/ImportCertificates.py",
                "build-system/fake-codesigning"):
        if not (root / rel).exists():
            infos.append(f"{rel}: không có trong staging — thuộc repo gốc, codemagic.yaml phải fail-fast nếu thiếu lúc build")
    versions = root / "versions.json"
    if versions.exists():
        import json
        try:
            data = json.loads(versions.read_text())
            for key in ("xcode", "app"):
                if key not in data:
                    errors.append(f"versions.json thiếu khoá '{key}' mà codemagic.yaml đọc")
        except Exception as exc:
            errors.append(f"versions.json không parse được JSON: {exc}")

    # 9b) Overlay TelegramUI/PeerInfoScreen (docs 20): file Muse gắn vào
    # module gốc phải có dep Business tương ứng trong BUILD overlay,
    # nếu không build Bazel chết ở import. Chỉ kiểm khi overlay có mặt.
    overlay_pairs = [
        ("submodules/TelegramUI/Sources/SGBusinessIntegration.swift",
         "submodules/TelegramUI/BUILD"),
        ("submodules/TelegramUI/Sources/TelegramRootController.swift",
         "submodules/TelegramUI/BUILD"),
        ("Swiftgram/SGPeerInfoRows/Sources/SGPeerInfoRows.swift",
         "submodules/TelegramUI/Components/PeerInfo/PeerInfoScreen/BUILD"),
    ]
    for src_rel, build_rel in overlay_pairs:
        src, build = root / src_rel, root / build_rel
        if not src.exists():
            continue
        if not build.exists():
            errors.append(f"{src_rel} có trong staging nhưng thiếu overlay {build_rel} "
                          f"để khai dep Business (build sẽ chết ở import)")
            continue
        build_deps, _, _ = parse_build(build.read_text(errors="ignore"))
        for imp in sorted(set(import_re.findall(src.read_text(errors="ignore")))):
            if imp.startswith("SG") and imp not in build_deps:
                errors.append(f"{src_rel} import {imp} nhưng {build_rel} không khai dep {imp}")

    total_files = sum(len(m["files"]) for m in modules.values())
    return errors, warnings, infos, total_files, min_ios


def check_codemagic(yaml_text, warnings, root=None):
    errors = []
    data = None
    try:
        import yaml
    except ImportError:
        warnings.append("Không có PyYAML ở máy này: codemagic.yaml chỉ kiểm cấu trúc bằng pattern, "
                        "chưa parse YAML thật. Chạy preflight ở máy dev có PyYAML trước khi push.")
        yaml = None
    if yaml is not None:
        class UniqueLoader(yaml.SafeLoader):
            pass

        def no_dup_keys(loader, node, deep=False):
            mapping = {}
            for key_node, value_node in node.value:
                key = loader.construct_object(key_node, deep=deep)
                if key in mapping:
                    raise ValueError(f"trùng khoá YAML '{key}' ở dòng {key_node.start_mark.line + 1}")
                mapping[key] = loader.construct_object(value_node, deep=deep)
            return mapping

        UniqueLoader.add_constructor(yaml.resolver.BaseResolver.DEFAULT_MAPPING_TAG, no_dup_keys)
        try:
            data = yaml.load(yaml_text, Loader=UniqueLoader)
        except Exception as exc:
            errors.append(f"codemagic.yaml không parse được bằng parser YAML thật: {exc}")
            return errors

    if isinstance(data, dict):
        workflows = data.get("workflows") or {}
        if "swiftgram-muse-ipa" not in workflows:
            errors.append("codemagic.yaml thiếu workflow 'swiftgram-muse-ipa'")
            wf = {}
        else:
            wf = workflows["swiftgram-muse-ipa"] or {}
        env = wf.get("environment") or {}
        # Không ghim environment.xcode thì Codemagic cấp ảnh mặc định mới hơn,
        # máy có thể không có đúng Xcode theo versions.json (27.1) và build
        # chết ngay ở bước chọn Xcode. Ghim phải là CHUỖI có dấu nháy:
        # xcode: 27.1 không nháy là float YAML (27.10 sẽ thành 27.1).
        if not isinstance(env.get("xcode"), str) or env.get("xcode") != "27.1":
            errors.append('codemagic.yaml: environment.xcode phải ghim chuỗi "27.1" có dấu nháy khớp versions.json '
                          "(không ghim sẽ nhận ảnh máy mặc định; không nháy là float YAML)")
        # versions.json có mặt (repo gốc/Codemagic) thì pin phải khớp thật,
        # không chỉ khớp hằng số 27.1 trong preflight này.
        if root is not None and (root / "versions.json").exists():
            import json
            try:
                pinned = str(json.loads((root / "versions.json").read_text()).get("xcode") or "")
                if pinned and pinned != str(env.get("xcode") or ""):
                    errors.append(
                        f"codemagic.yaml: environment.xcode={env.get('xcode')!r} lệch versions.json "
                        f"xcode={pinned!r} — ảnh máy Codemagic sẽ không có đúng Xcode, build chết ở bước chọn Xcode")
            except Exception:
                pass  # lỗi parse versions.json đã báo ở mục 9
        if "telegram_api" not in (env.get("groups") or []):
            errors.append("codemagic.yaml: environment.groups thiếu nhóm 'telegram_api' (nơi chứa TELEGRAM_API_ID/HASH)")
        if not (env.get("vars") or {}).get("BUILD_CONFIG"):
            errors.append("codemagic.yaml: environment.vars thiếu BUILD_CONFIG")
        # Triggering: hiện build thủ công (không khai triggering). Nếu sau
        # này khai, chỉ nhận event Codemagic thật và push phải giới hạn
        # nhánh swiftgram-muse — push nhánh khác tự build tốn 1-2 giờ/máy.
        triggering = wf.get("triggering") or {}
        events = triggering.get("events") or []
        for event in events:
            if event not in ("push", "pull_request", "tag"):
                errors.append(
                    f"codemagic.yaml: triggering.events chứa '{event}' không đúng schema Codemagic "
                    f"(chỉ push/pull_request/tag; workflow_dispatch là của GitHub, build tay từ giao diện Codemagic)")
        if "push" in events:
            patterns = triggering.get("branch_patterns") or []
            pattern_text = " ".join(str(p.get("pattern") if isinstance(p, dict) else p) for p in patterns)
            if "swiftgram-muse" not in pattern_text:
                errors.append("codemagic.yaml: triggering push thiếu branch_patterns giới hạn 'swiftgram-muse' "
                              "— mọi push sẽ tự kích build dài")
        cache_paths = [str(p) for p in ((wf.get("cache") or {}).get("cache_paths") or [])]
        if not any("bazel" in p for p in cache_paths):
            errors.append("codemagic.yaml: cache.cache_paths thiếu cache Bazel (build lạnh rất lâu)")
        for p in cache_paths:
            if "ci-configuration" in p or "TELEGRAM" in p:
                errors.append(f"codemagic.yaml: cache_paths chứa '{p}' — cấm cache file chứa secret")
        artifacts = [str(a) for a in (wf.get("artifacts") or [])]
        if not any(a.endswith("build/artifacts/Swiftgram.ipa") for a in artifacts):
            errors.append("codemagic.yaml: artifacts thiếu …/build/artifacts/Swiftgram.ipa (khớp --outputBuildArtifactsPath)")
        if not any(a.endswith("build/artifacts/Swiftgram-slim.ipa") for a in artifacts):
            errors.append("codemagic.yaml: artifacts thiếu …/build/artifacts/Swiftgram-slim.ipa (IPA rút gọn để cài ESign)")
        if not any(a.endswith("build.log") for a in artifacts):
            errors.append("codemagic.yaml: artifacts thiếu build.log (cần log để sửa đúng lớp lỗi)")
        for a in artifacts:
            if "ci-configuration" in a:
                errors.append(f"codemagic.yaml: artifacts chứa '{a}' — file này chứa TELEGRAM_API_HASH, cấm xuất artifact")
        instance = str(wf.get("instance_type") or "")
        if not instance.startswith("mac_"):
            errors.append(f"codemagic.yaml: instance_type='{instance}' phải là máy mac_* (build iOS/Bazel cần macOS+Xcode)")
        # Build thật đã chạy ~55 phút mới qua thư viện nặng; trần 60 phút
        # sẽ giết build ở đoạn cuối. Trần Codemagic là 120.
        duration = wf.get("max_build_duration") or 0
        if not isinstance(duration, int) or duration < 90 or duration > 120:
            errors.append(f"codemagic.yaml: max_build_duration={duration} phải là số nguyên 90..120 phút "
                          f"(build thật ~55 phút qua thư viện nặng, trần thấp sẽ giết build cuối đoạn; trần Codemagic 120)")
        # bash -n từng script block: lỗi cú pháp shell phải chết ở preflight
        # vài giây, không chết giữa build Codemagic sau khi đã tốn máy.
        bash = shutil.which("bash")
        if bash:
            for step in wf.get("scripts") or []:
                script = step.get("script") if isinstance(step, dict) else None
                if not script:
                    continue
                proc = subprocess.run([bash, "-n"], input=script, capture_output=True, text=True)
                if proc.returncode != 0:
                    errors.append(
                        f"codemagic.yaml: script '{step.get('name', '?')}' lỗi cú pháp bash: "
                        f"{proc.stderr.strip()[:200]}")

    # Quét pattern trên dòng code (bỏ dòng comment) để comment giải thích
    # không báo oan, và needle trong comment không tính là đã có cổng.
    code_text = "\n".join(
        ln for ln in yaml_text.splitlines() if not ln.strip().startswith("#"))
    if "workflow_dispatch" in code_text:
        errors.append("codemagic.yaml còn workflow_dispatch — sai schema Codemagic")
    # Mọi dạng bật xtrace đều log lệnh đã expand secret: set -x, set -eux,
    # set -o xtrace, bash -x. Chỉ set +x (tắt) là được phép.
    if re.search(r"\bset\s+-[a-zA-Z]*x[a-zA-Z]*\b", code_text) or re.search(r"\bset\s+-o\s+xtrace\b", code_text) \
            or re.search(r"\b(?:bash|sh)\s+-[a-zA-Z]*x[a-zA-Z]*\b", code_text):
        errors.append("codemagic.yaml có bật xtrace (set -x/set -eux/bash -x) — sẽ log secrets đã expand, phải bỏ")
    script_count = len(re.findall(r"^\s*script: \|", yaml_text, re.M))
    pipefail_count = len(re.findall(r"^\s*set -euo pipefail\s*$", yaml_text, re.M))
    if pipefail_count < script_count:
        errors.append(f"codemagic.yaml: chỉ {pipefail_count}/{script_count} script có set -euo pipefail")
    # In secret ra log mọi dạng: echo/printf biến secret, printenv/env/set
    # trần (dump toàn bộ env), cat file cấu hình chứa api_hash.
    if re.search(r"(?:echo|printf)[^\n]*\$\{?TELEGRAM_API_(?:ID|HASH)", code_text):
        errors.append("codemagic.yaml echo/printf giá trị secret TELEGRAM_API_* — cấm log secrets")
    if re.search(r"^\s*(?:printenv|env|set)\s*$", code_text, re.M):
        errors.append("codemagic.yaml có printenv/env/set trần — dump toàn bộ biến môi trường gồm secret ra log")
    if re.search(r"\bcat\s+(?!>)[^\n]*ci-configuration\.json", code_text):
        errors.append("codemagic.yaml cat ci-configuration.json — file chứa TELEGRAM_API_HASH, cấm in ra log")
    # Cổng kiểm biến rỗng dưới set -u phải dùng ${VAR:-}: biến chưa đặt mà
    # viết "$VAR" trần thì shell abort "unbound variable" trước thông báo
    # hướng dẫn (thiếu env group telegram_api là dính đúng lớp này).
    if re.search(r'\[\s+-[nz]\s+"\$(?:CM_BRANCH|TELEGRAM_API_ID|TELEGRAM_API_HASH|BUILD_CONFIG)"\s+\]', code_text):
        errors.append('codemagic.yaml kiểm rỗng bằng "$VAR" trần dưới set -u — phải dùng ${VAR:-} '
                      "để cổng fail-fast in được hướng dẫn thay vì abort unbound variable")
    for var in ("CM_BRANCH", "TELEGRAM_API_ID", "TELEGRAM_API_HASH"):
        if "${" + var + ":-}" not in code_text:
            errors.append(f"codemagic.yaml thiếu dạng an toàn ${{{var}:-}} cho cổng kiểm biến dưới set -u")
    required = [
        ("TELEGRAM_API_ID", "kiểm tra env TELEGRAM_API_ID"),
        ("TELEGRAM_API_HASH", "kiểm tra env TELEGRAM_API_HASH"),
        ("swiftgram-muse-preflight.py", "chạy preflight này ngay đầu build"),
        ("CM_BRANCH", "kiểm tra không build sai nhánh (CM_BRANCH phải là swiftgram-muse)"),
        ("versions.json", "đọc pin Xcode/app từ versions.json"),
        ("Xcode-${XCODE_VERSION}.app", "tìm Xcode đúng tên Codemagic đặt (Xcode-27.1.app, dấu gạch ngang)"),
        ("Xcode_${XCODE_VERSION}.app", "tìm Xcode dạng tên gạch dưới trên máy khác"),
        ("xcode-select", "chọn Xcode đúng bản"),
        ("xcodebuild -version", "in/verify phiên bản Xcode đã chọn"),
        ("git submodule update --init --recursive", "cập nhật submodule đệ quy"),
        ("build-system/Make/ImportCertificates.py", "import fake codesigning"),
        ("build-system/Make/Make.py", "build bằng Make.py của Swiftgram"),
        ("--outputBuildArtifactsPath", "đường dẫn artifact IPA rõ ràng"),
        ("test -f build/artifacts/Swiftgram.ipa", "fail rõ nếu không ra IPA"),
        ("build_number_offset", "đọc build_number_offset của repo gốc"),
        ("xcodebuild -downloadComponent MetalToolchain", "tải Metal Toolchain tách riêng của Xcode 27 trước build"),
        ("metal --version", "fail-fast nếu Metal Toolchain chưa sẵn sàng"),
        ("/usr/local/bin/ccache", "shim ccache cho genrule td (PATH hẹp, lỗi build ecd2404)"),
        ("/usr/local/bin/sysctl", "shim sysctl cho genrule td (PATH hẹp, lỗi build ecd2404)"),
        ("scripts/inject-alternate-icons.py", "chèn CFBundleAlternateIcons + NSFaceIDUsageDescription vào Info.plist IPA trước slim"),
        ("scripts/slim-ipa.py", "chạy bước rút gọn IPA sau build"),
        ("Swiftgram-slim.ipa", "liệt kê IPA rút gọn trong artifacts"),
        ("CFBundleIcons~iphone", "cổng biểu tượng gộp cả khoá CFBundleIcons~iphone, không chỉ CFBundleIcons"),
        ("/usr/sbin/sysctl", "shim sysctl chuyển khoá khác hw.ncpu cho sysctl thật, không echo 4 cho mọi khoá"),
        ("ccache shim", "shim ccache phân loại --version/-s, không exec thành lệnh"),
        ("chmod +x /usr/local/bin/ccache /usr/local/bin/sysctl", "shim ccache/sysctl phải executable"),
        ("umask 077", "file cấu hình chứa secret tạo với quyền chặt"),
        ("chmod 600 build-system/ci-configuration.json", "ci-configuration.json chứa api_hash phải chmod 600"),
        ("NSFaceIDUsageDescription", "verify Face ID trong IPA slim cuối, không chỉ trong inject"),
        ("must_keep", "cổng hậu slim so appex Share/Notification gốc vs slim, không đoán tên cứng"),
        ("BUILD_NUMBER_OFFSET", "validate build_number_offset là số trước khi cộng build number"),
    ]
    for needle, why in required:
        if needle not in code_text:
            errors.append(f"codemagic.yaml thiếu '{needle}' — cần để {why}")
    # || true nuốt lỗi ở bước trọng yếu: build/extension/Face ID hỏng mà
    # workflow vẫn xanh. (downloadComponent Metal được phép || true vì
    # ngay sau có metal --version fail-fast verify thật.)
    for critical, why in (
            (r"slim-ipa\.py[^\n]*\|\|\s*true", "slim hỏng sẽ lặng lẽ mất IPA rút gọn"),
            (r"inject-alternate-icons\.py[^\n]*\|\|\s*true", "IPA thiếu NSFaceIDUsageDescription/biểu tượng sẽ lặng lẽ được giao"),
            (r"metal --version[^\n]*\|\|\s*true", "Metal Toolchain chưa sẵn sàng vẫn build dài rồi chết muộn"),
            (r"xcode-select[^\n]*\|\|\s*true", "chọn Xcode hỏng vẫn build sai toolchain"),
            (r"git submodule update[^\n]*\|\|\s*true", "submodule thiếu vẫn build rồi chết muộn"),
            (r"ImportCertificates\.py[^\n]*\|\|\s*true", "fake codesigning hỏng vẫn build"),
            (r"swiftgram-muse-preflight\.py[^\n]*\|\|\s*true", "preflight fail vẫn build dài"),
            (r"Make\.py[^\n]*\|\|\s*true", "build Bazel fail vẫn báo xanh")):
        if re.search(critical, code_text):
            errors.append(f"codemagic.yaml: '{critical.split('[')[0]}' còn '|| true' nuốt lỗi — {why}")
    # Thứ tự bước: cổng rẻ/toolchain trước build dài, inject trước slim.
    order_pairs = [
        ("swiftgram-muse-preflight.py", "python3 -u build-system/Make/Make.py", "preflight phải chạy trước build Bazel dài"),
        ("xcode-select", "xcodebuild -downloadComponent MetalToolchain", "chọn Xcode xong mới tải Metal Toolchain của bản đó"),
        ("xcodebuild -downloadComponent MetalToolchain", "metal --version", "tải Metal Toolchain xong phải verify metal --version"),
        ("metal --version", "python3 -u build-system/Make/Make.py", "verify Metal Toolchain trước build Bazel"),
        ("/usr/local/bin/ccache", "python3 -u build-system/Make/Make.py", "shim ccache/sysctl phải đặt trước build Bazel (genrule td)"),
        ("git submodule update --init --recursive", "python3 -u build-system/Make/Make.py", "submodule phải init trước build"),
    ]
    for first, second, why in order_pairs:
        first_at, second_at = code_text.find(first), code_text.find(second)
        if first_at != -1 and second_at != -1 and first_at > second_at:
            errors.append(f"codemagic.yaml: '{first}' phải đứng trước '{second}' — {why}")
    inject_at = code_text.find("scripts/inject-alternate-icons.py")
    slim_at = code_text.find("scripts/slim-ipa.py")
    if inject_at != -1 and slim_at != -1 and inject_at > slim_at:
        errors.append("codemagic.yaml: inject-alternate-icons.py phải chạy TRƯỚC slim-ipa.py "
                      "(slim tạo IPA từ bản đã chèn NSFaceIDUsageDescription/biểu tượng)")
    if yaml_text.count("exit 1") < 3:
        errors.append("codemagic.yaml: các cổng fail-fast (secrets/Xcode/nhánh) phải exit 1 rõ ràng, không chạy tiếp build dài")
    return errors


def run(root):
    errors, warnings, infos, total_files, min_ios = check(root)
    for info in infos:
        print(f"INFO: {info}")
    for warn in warnings:
        print(f"CẢNH BÁO: {warn}")
    if errors:
        print("PREFLIGHT FAIL:")
        for err in errors:
            print("-", err)
        return 1
    print(f"PREFLIGHT OK: {total_files} file Swift trong {len(MUSE_MODULES) + len(LINK_ONLY_MODULES)} module "
          f"(deployment target iOS {min_ios:g}), không trùng khai báo cùng module, import đều có dep, "
          f"glob bao phủ đủ, không bí mật ghi cứng, BUILD không comment //, slim giữ Share/Notification, "
          f"cổng NSFaceIDUsageDescription/biểu tượng + codemagic.yaml (Xcode/Metal/shim/triggering/secret) đủ cổng fail-fast.")
    if warnings:
        print(f"({len(warnings)} cảnh báo heuristic ở trên — kiểm tra tay, không chặn build.)")
    return 0


def self_test(root):
    """Tạo bản sao tạm NGOÀI staging, cố tình gây từng lớp lỗi, chứng minh preflight fail đúng."""
    def mutate_clean(_dst):
        pass

    def mutate_dup(dst):
        p = dst / "Swiftgram/SGBusinessCore/Sources/Policy.swift"
        p.write_text(p.read_text() + "\npublic struct SGPlatform {}\n")

    def mutate_unlinked(dst):
        p = dst / "Swiftgram/SGBusinessApp/BUILD"
        p.write_text(p.read_text().replace('"//Swiftgram/SGZaloWeb:SGZaloWeb",', "# đã gỡ dep để test"))

    def mutate_bad_yaml(dst):
        p = dst / "codemagic.yaml"
        p.write_text(p.read_text() + "\nworkflows: [chưa đóng ngoặc\n")

    def mutate_missing_env(dst):
        p = dst / "codemagic.yaml"
        p.write_text(p.read_text().replace("TELEGRAM_API_HASH", "TELEGRAM_HASH_DA_DOI_TEN"))

    def mutate_glob_gap(dst):
        p = dst / "Swiftgram/SGZaloWeb/Extra.swift"
        p.write_text("import Foundation\npublic struct SGExtraOutsideSources {}\n")

    def mutate_no_metal(dst):
        p = dst / "codemagic.yaml"
        p.write_text(p.read_text().replace("xcodebuild -downloadComponent MetalToolchain", "echo bo qua metal"))

    def mutate_deprecated_api(dst):
        p = dst / "Swiftgram/SGBusinessCore/Sources/Policy.swift"
        p.write_text(p.read_text() + '\nlet sgDeprecatedProbe = Text("").autocapitalization(.none)\n')

    def mutate_no_face_id(dst):
        p = dst / "scripts/inject-alternate-icons.py"
        p.write_text(p.read_text().replace("NSFaceIDUsageDescription", "NSFaceIDDaGoBo"))

    def mutate_no_inject_step(dst):
        p = dst / "codemagic.yaml"
        p.write_text(p.read_text().replace(
            "python3 scripts/inject-alternate-icons.py build/artifacts/Swiftgram.ipa",
            "echo bo qua inject"))

    def mutate_nslock_async(dst):
        p = dst / "Swiftgram/SGBusinessCore/Sources/Policy.swift"
        p.write_text(p.read_text() + (
            "\npublic final class SGNSLockAsyncProbe: @unchecked Sendable {\n"
            "    private let lock = NSLock()\n"
            "    public func probe() async {\n"
            "        lock.lock()\n"
            "        lock.unlock()\n"
            "    }\n"
            "}\n"))

    def mutate_postbox_business_module(dst):
        p = dst / "Swiftgram/SGBusinessCore/Sources/Policy.swift"
        p.write_text("import Postbox\n" + p.read_text())

    def mutate_postbox_integration(dst):
        p = dst / "submodules/TelegramUI/Sources/SGBusinessIntegration.swift"
        p.write_text("import Postbox\n" + p.read_text())

    def mutate_postbox_upstream_swiftgram(dst):
        # Module Swiftgram gốc import Postbox là upstream hợp lệ, không flag oan.
        p = dst / "Swiftgram/SGTranslate/Sources/SGTranslate.swift"
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text("import Postbox\npublic struct SGTranslateUpstreamProbe {}\n")

    def mutate_postbox_allowed_importer(dst):
        # Dùng file tích hợp (ngoài kiểm import-vs-dep của module) để tách
        # đúng cổng Postbox: đã khai AllowedImporters thì không flag.
        p = dst / "submodules/TelegramUI/Sources/SGBusinessIntegration.swift"
        p.write_text("import Postbox\n" + p.read_text())
        allowed = dst / "submodules/Postbox/AllowedImporters.txt"
        allowed.parent.mkdir(parents=True, exist_ok=True)
        allowed.write_text(
            "# fixture\nsubmodules/TelegramUI/Sources/SGBusinessIntegration.swift\n")

    def mutate_build_slash_comment(dst):
        p = dst / "Swiftgram/SGBusinessCore/BUILD"
        p.write_text(p.read_text() + "\n// comment kieu Swift, Starlark khong nhan\n")

    def mutate_xcode_unquoted(dst):
        p = dst / "codemagic.yaml"
        p.write_text(p.read_text().replace('xcode: "27.1"', "xcode: 27.1"))

    def mutate_versions_mismatch(dst):
        (dst / "versions.json").write_text('{"xcode": "26.0", "app": "1.0"}\n')

    def mutate_duration_low(dst):
        p = dst / "codemagic.yaml"
        p.write_text(p.read_text().replace("max_build_duration: 120", "max_build_duration: 60"))

    def mutate_triggering_dispatch(dst):
        p = dst / "codemagic.yaml"
        p.write_text(p.read_text().replace(
            "    environment:",
            "    triggering:\n      events:\n        - workflow_dispatch\n    environment:", 1))

    def mutate_triggering_push_unscoped(dst):
        p = dst / "codemagic.yaml"
        p.write_text(p.read_text().replace(
            "    environment:",
            "    triggering:\n      events:\n        - push\n    environment:", 1))

    def mutate_env_group_wrong(dst):
        p = dst / "codemagic.yaml"
        p.write_text(p.read_text().replace("- telegram_api", "- telegram"))

    def mutate_xtrace(dst):
        p = dst / "codemagic.yaml"
        p.write_text(p.read_text().replace("set -euo pipefail", "set -euxo pipefail", 1))

    def mutate_printf_secret(dst):
        p = dst / "codemagic.yaml"
        p.write_text(p.read_text().replace(
            'case "${TELEGRAM_API_ID:-}" in',
            'printf "%s" "$TELEGRAM_API_HASH"\n          case "${TELEGRAM_API_ID:-}" in', 1))

    def mutate_bare_set_u(dst):
        p = dst / "codemagic.yaml"
        p.write_text(p.read_text().replace('[ -n "${CM_BRANCH:-}" ]', '[ -n "$CM_BRANCH" ]', 1))

    def mutate_metal_verify_swallowed(dst):
        p = dst / "codemagic.yaml"
        p.write_text(p.read_text().replace(
            "xcrun -sdk iphoneos metal --version",
            "xcrun -sdk iphoneos metal --version || true", 1))

    def mutate_sysctl_shim_no_passthrough(dst):
        p = dst / "codemagic.yaml"
        p.write_text(p.read_text().replace('exec /usr/sbin/sysctl "$@"', "echo 4", 1))

    def mutate_slim_drops_share(dst):
        p = dst / "scripts/slim-ipa.py"
        p.write_text(p.read_text().replace(
            'drop_ext = ("Watch"', 'drop_ext = ("Share", "Watch"', 1))

    def mutate_inject_icon_mismatch(dst):
        p = dst / "scripts/inject-alternate-icons.py"
        p.write_text(p.read_text().replace("'SGBlack'", "'SGBlackX'", 1))

    def mutate_artifact_secret(dst):
        p = dst / "codemagic.yaml"
        p.write_text(p.read_text().replace(
            "- /Users/Shared/telegram-ios/build.log",
            "- /Users/Shared/telegram-ios/build.log\n      - /Users/Shared/telegram-ios/build-system/ci-configuration.json", 1))

    def mutate_bash_syntax(dst):
        p = dst / "codemagic.yaml"
        p.write_text(p.read_text().replace(
            "test -f build/artifacts/Swiftgram.ipa", "if [ ; then", 1))

    def mutate_inject_after_slim(dst):
        p = dst / "codemagic.yaml"
        text = p.read_text()
        text = text.replace("scripts/inject-alternate-icons.py", "scripts/TAM-INJECT.py")
        text = text.replace("scripts/slim-ipa.py", "scripts/inject-alternate-icons.py")
        text = text.replace("scripts/TAM-INJECT.py", "scripts/slim-ipa.py")
        p.write_text(text)

    cases = [
        ("bản sạch phải PASS", mutate_clean, 0, "PREFLIGHT OK"),
        ("trùng khai báo cùng module phải FAIL", mutate_dup, 1, "Trùng khai báo SGPlatform"),
        ("module chưa link phải FAIL", mutate_unlinked, 1, "SGZaloWeb"),
        ("YAML sai phải FAIL", mutate_bad_yaml, 1, "không parse được"),
        ("thiếu tham chiếu env TELEGRAM_API_HASH phải FAIL", mutate_missing_env, 1, "TELEGRAM_API_HASH"),
        ("file Swift ngoài glob phải FAIL", mutate_glob_gap, 1, "ngoài Sources/Tests"),
        ("thiếu bước Metal Toolchain phải FAIL", mutate_no_metal, 1, "MetalToolchain"),
        ("API deprecated autocapitalization phải FAIL", mutate_deprecated_api, 1, "API deprecated"),
        ("mất NSFaceIDUsageDescription trong inject phải FAIL", mutate_no_face_id, 1, "NSFaceIDUsageDescription"),
        ("codemagic bỏ bước inject Face ID/biểu tượng phải FAIL", mutate_no_inject_step, 1, "inject-alternate-icons.py"),
        ("NSLock trực tiếp trong async func phải FAIL", mutate_nslock_async, 1, "NSLock trực tiếp trong async func"),
        ("comment // trong BUILD phải FAIL", mutate_build_slash_comment, 1, "comment //"),
        ("import Postbox trong module Business phải FAIL", mutate_postbox_business_module, 1, "import Postbox (PostboxImportCheck)"),
        ("import Postbox trong SGBusinessIntegration phải FAIL", mutate_postbox_integration, 1, "SGBusinessIntegration.swift import Postbox"),
        ("import Postbox module Swiftgram gốc phải PASS", mutate_postbox_upstream_swiftgram, 0, "PREFLIGHT OK"),
        ("import Postbox đã khai AllowedImporters phải PASS", mutate_postbox_allowed_importer, 0, "PREFLIGHT OK"),
        ("xcode không nháy (float YAML) phải FAIL", mutate_xcode_unquoted, 1, 'chuỗi "27.1"'),
        ("pin Xcode lệch versions.json phải FAIL", mutate_versions_mismatch, 1, "lệch versions.json"),
        ("max_build_duration 60 phải FAIL", mutate_duration_low, 1, "max_build_duration=60"),
        ("triggering workflow_dispatch phải FAIL", mutate_triggering_dispatch, 1, "workflow_dispatch"),
        ("triggering push không giới hạn nhánh phải FAIL", mutate_triggering_push_unscoped, 1, "branch_patterns"),
        ("env group sai tên telegram phải FAIL", mutate_env_group_wrong, 1, "telegram_api"),
        ("set -euxo pipefail (xtrace) phải FAIL", mutate_xtrace, 1, "xtrace"),
        ("printf secret phải FAIL", mutate_printf_secret, 1, "cấm log secrets"),
        ("kiểm rỗng $CM_BRANCH trần dưới set -u phải FAIL", mutate_bare_set_u, 1, "unbound variable"),
        ("metal --version || true phải FAIL", mutate_metal_verify_swallowed, 1, "Metal Toolchain chưa sẵn sàng"),
        ("shim sysctl không passthrough phải FAIL", mutate_sysctl_shim_no_passthrough, 1, "/usr/sbin/sysctl"),
        ("slim drop_ext chứa Share phải FAIL", mutate_slim_drops_share, 1, "drop_ext chứa 'Share'"),
        ("ICONS inject lệch cổng codemagic phải FAIL", mutate_inject_icon_mismatch, 1, "lệch nhau"),
        ("artifacts chứa ci-configuration.json phải FAIL", mutate_artifact_secret, 1, "cấm xuất artifact"),
        ("lỗi cú pháp bash trong script phải FAIL", mutate_bash_syntax, 1, "lỗi cú pháp bash"),
        ("inject chạy sau slim phải FAIL", mutate_inject_after_slim, 1, "TRƯỚC slim-ipa.py"),
    ]
    failures = 0
    with tempfile.TemporaryDirectory(prefix="sg-preflight-selftest-") as tmp:
        for idx, (label, mutate, want_code, want_text) in enumerate(cases):
            dst = pathlib.Path(tmp) / f"case{idx}"
            (dst / "scripts").mkdir(parents=True)
            shutil.copytree(root / "Swiftgram", dst / "Swiftgram")
            if (root / "submodules").exists():
                shutil.copytree(root / "submodules", dst / "submodules")
            shutil.copy2(root / "codemagic.yaml", dst / "codemagic.yaml")
            if (root / "scripts/slim-ipa.py").exists():
                shutil.copy2(root / "scripts/slim-ipa.py", dst / "scripts/slim-ipa.py")
            if (root / "scripts/inject-alternate-icons.py").exists():
                shutil.copy2(root / "scripts/inject-alternate-icons.py",
                             dst / "scripts/inject-alternate-icons.py")
            shutil.copy2(pathlib.Path(__file__).resolve(), dst / "scripts/swiftgram-muse-preflight.py")
            mutate(dst)
            proc = subprocess.run(
                [sys.executable, str(dst / "scripts/swiftgram-muse-preflight.py")],
                capture_output=True, text=True)
            ok = proc.returncode == want_code and want_text in proc.stdout
            print(f"SELF-TEST {'PASS' if ok else 'FAIL'}: {label} "
                  f"(exit={proc.returncode}, chờ {want_code}, chứa '{want_text}')")
            if not ok:
                failures += 1
                print(proc.stdout)
                print(proc.stderr)
    if failures:
        print(f"SELF-TEST FAIL: {failures}/{len(cases)} ca không đúng kỳ vọng")
        return 1
    print(f"SELF-TEST OK: {len(cases)}/{len(cases)} ca đúng kỳ vọng (fixture tạm ngoài staging, đã xoá).")
    return 0


if __name__ == "__main__":
    root = pathlib.Path(__file__).resolve().parent.parent
    if "--self-test" in sys.argv[1:]:
        sys.exit(self_test(root))
    sys.exit(run(root))
