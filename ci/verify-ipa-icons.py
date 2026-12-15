#!/usr/bin/env python3
"""Validate alternate-icon declarations and packaged PNG resources in a QA IPA."""
import argparse
import plistlib
import re
import zipfile
from pathlib import Path, PurePosixPath


def verify(ipa, source):
    expected = sorted(p.stem for p in source.glob("SG*.alticon") if p.is_dir())
    if not expected:
        raise ValueError("No alternate icon source directories found")
    with zipfile.ZipFile(ipa) as archive:
        names = set(archive.namelist())
        plists = [n for n in names if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)]
        if len(plists) != 1:
            raise ValueError("Expected exactly one application Info.plist")
        plist = plistlib.loads(archive.read(plists[0]))
        root = str(PurePosixPath(plists[0]).parent) + "/"
        root_files = {n[len(root):] for n in names if n.startswith(root) and "/" not in n[len(root):]}
        for family in ("CFBundleIcons", "CFBundleIcons~ipad"):
            alternates = plist.get(family, {}).get("CFBundleAlternateIcons", {})
            for icon in expected:
                entry = alternates.get(icon)
                if not isinstance(entry, dict):
                    raise ValueError(f"{family}: missing alternate icon {icon}")
                files = entry.get("CFBundleIconFiles", [])
                if not isinstance(files, list) or not files:
                    raise ValueError(f"{family}: missing icon files for {icon}")
                for name in files:
                    base = name.removesuffix(".png")
                    if not any(f in root_files for f in (base + ".png", base + "@2x.png", base + "@3x.png", base + "~ipad.png", base + "@2x~ipad.png")):
                        raise ValueError(f"{family}: missing packaged image {name} for {icon}")
        print(f"PASS: {len(expected)} alternate icon declarations for iPhone/iPad and packaged images")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=Path)
    parser.add_argument("--source", type=Path, default=Path("Telegram/Telegram-iOS"))
    args = parser.parse_args()
    verify(args.ipa, args.source)
