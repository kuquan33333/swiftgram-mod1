#!/usr/bin/env python3
"""Private CI-only compressed Bazel disk cache. A cache failure is a cold build, not a test pass."""
import argparse
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import sys
import tarfile
import tempfile

MAX_ARCHIVE = 2_650_000_000  # leave headroom below personal Codemagic 3 GB
MAX_EXPANDED = 12_000_000_000
DIGEST = re.compile(r"[0-9a-f]{64}")
PREFIX = re.compile(r"[0-9a-f]{2}")


def valid_entry(name, is_dir):
    p = PurePosixPath(name)
    parts = p.parts
    if p.is_absolute() or not parts or parts[0] not in ("ac", "cas"):
        return False
    if len(parts) == 1:
        return is_dir
    if len(parts) == 2:
        return is_dir and PREFIX.fullmatch(parts[1]) is not None
    return (len(parts) == 3 and not is_dir and
            PREFIX.fullmatch(parts[1]) is not None and
            DIGEST.fullmatch(parts[2]) is not None and parts[2][:2] == parts[1])


def restore(cache, archive_dir, fingerprint):
    archive = archive_dir / "cache.tar.gz"
    marker = archive_dir / "toolchain"
    if not archive.is_file() or not marker.is_file() or marker.read_text().strip() != fingerprint:
        print("Bazel cache: cold (no matching archive)")
        return
    if archive.stat().st_size > MAX_ARCHIVE:
        raise ValueError("cache archive exceeds size limit")
    if cache.exists():
        if not cache.is_dir() or any(cache.iterdir()):
            raise ValueError("refusing to overwrite existing cache directory")
        cache.rmdir()
    cache.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="sg-cache-restore-", dir=cache.parent) as tmp:
        stage = Path(tmp) / "cache"
        stage.mkdir(mode=0o700)
        seen = set()
        expanded = 0
        with tarfile.open(archive, "r:gz") as tf:
            for member in tf:
                if not (member.isdir() or member.isfile()) or not valid_entry(member.name, member.isdir()):
                    raise ValueError("invalid Bazel cache archive entry")
                if member.name in seen:
                    raise ValueError("duplicate cache archive entry")
                seen.add(member.name)
                expanded += member.size
                if expanded > MAX_EXPANDED:
                    raise ValueError("expanded cache exceeds size limit")
                tf.extract(member, path=stage, filter="data")
        stage.rename(cache)
    print(f"Bazel cache: restored {expanded:,} bytes")


def save(cache, archive_dir, fingerprint):
    archive_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    entries = []
    expanded = 0
    for kind in ("ac", "cas"):
        base = cache / kind
        if not base.is_dir() or base.is_symlink():
            continue
        for p in sorted(base.rglob("*")):
            rel = p.relative_to(cache).as_posix()
            if p.is_symlink() or not valid_entry(rel, p.is_dir()):
                continue
            if not p.is_dir() and not p.is_file():
                continue
            expanded += p.stat().st_size if p.is_file() else 0
            entries.append((p, rel))
    if not entries or expanded > MAX_EXPANDED:
        print("Bazel cache: no eligible cache or expanded size too large; preserving prior archive")
        return
    with tempfile.TemporaryDirectory(prefix="sg-cache-pack-", dir=archive_dir) as tmp:
        packed = Path(tmp) / "cache.tar.gz"
        with tarfile.open(packed, "w:gz", compresslevel=1, dereference=True) as tf:
            for p, rel in entries:
                tf.add(p, arcname=rel, recursive=False)
                if packed.stat().st_size > MAX_ARCHIVE:
                    print("Bazel cache: archive would exceed quota; preserving prior archive")
                    return
        size = packed.stat().st_size
        if size > MAX_ARCHIVE:
            print("Bazel cache: archive exceeds quota; preserving prior archive")
            return
        packed.chmod(0o600)
        marker = Path(tmp) / "toolchain"
        marker.write_text(fingerprint + "\n")
        marker.chmod(0o600)
        # Both files are private; an interrupted replacement with a different fingerprint
        # is prevented by deleting the old marker before publishing the archive.
        (archive_dir / "toolchain").unlink(missing_ok=True)
        os.replace(packed, archive_dir / "cache.tar.gz")
        os.replace(marker, archive_dir / "toolchain")
    print(f"Bazel cache: packed {expanded:,} bytes into {size:,} bytes")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("restore", "save"))
    parser.add_argument("cache", type=Path)
    parser.add_argument("archive_dir", type=Path)
    parser.add_argument("fingerprint")
    args = parser.parse_args()
    try:
        (restore if args.mode == "restore" else save)(args.cache, args.archive_dir, args.fingerprint)
    except (OSError, ValueError, tarfile.TarError, EOFError) as exc:
        print(f"WARNING: optional Bazel cache {args.mode} failed ({type(exc).__name__}); no test result changed", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
