#!/usr/bin/env python3
"""Read-only IPA size breakdown. No extraction, signing changes or resource removal."""
import argparse
import collections
import zipfile
from pathlib import Path

TARGET_BYTES = 80_000_000

def inspect(path):
    archive_bytes = path.stat().st_size
    with zipfile.ZipFile(path) as archive:
        entries = [entry for entry in archive.infolist() if not entry.is_dir()]
        roots = {entry.filename.split("/")[1] for entry in entries
                 if entry.filename.startswith("Payload/") and len(entry.filename.split("/")) > 2
                 and entry.filename.split("/")[1].endswith(".app")}
        if len(roots) != 1:
            raise ValueError("Expected exactly one main application in Payload")
        root = "Payload/" + next(iter(roots)) + "/"
        groups = collections.defaultdict(lambda: [0, 0])
        for entry in entries:
            if entry.filename.startswith(root):
                relative = entry.filename[len(root):]
                parts = relative.split("/")
                if parts[0] in ("Frameworks", "PlugIns", "Watch") and len(parts) > 1:
                    name = "/".join(parts[:2])
                else:
                    name = parts[0]
            else:
                name = "Outside main app"
            groups[name][0] += entry.compress_size
            groups[name][1] += entry.file_size
        print(f"IPA archive: {archive_bytes / 1_000_000:.2f} MB")
        print(f"Uncompressed entries: {sum(entry.file_size for entry in entries) / 1_000_000:.2f} MB")
        print("Largest components (compressed MB / uncompressed MB):")
        for name, (packed, raw) in sorted(groups.items(), key=lambda item: -item[1][0])[:25]:
            print(f"{packed / 1_000_000:9.2f} / {raw / 1_000_000:9.2f}  {name}")
        print("Largest files:")
        for entry in sorted(entries, key=lambda value: -value.compress_size)[:15]:
            print(f"{entry.compress_size / 1_000_000:9.2f} / {entry.file_size / 1_000_000:9.2f}  {entry.filename}")
        if archive_bytes > TARGET_BYTES:
            print("WARNING: IPA exceeds 80 MB target; review report before acceptance.")
        else:
            print("IPA meets 80 MB size target.")

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=Path)
    inspect(parser.parse_args().ipa)
