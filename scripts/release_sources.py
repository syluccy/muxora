#!/usr/bin/env python3
"""Collect pinned upstream sources and the exact Homebrew bottle recipes."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import io
import json
from pathlib import Path
import re
import subprocess
import tarfile
import tempfile
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / ".build/sources"
VENDOR = ROOT / ".build/vendor"
LOCK = ROOT / "scripts/vendor-lock.json"
NOTICES = ROOT / "dist/Muxora.app/Contents/Resources/ThirdParty"
QT = {
    "name": "qtbase",
    "version": "6.11.2",
    "source": "https://download.qt.io/archive/qt/6.11/6.11.2/submodules/qtbase-everywhere-src-6.11.2.tar.xz",
    "checksum": "5b2e00eccaf5a4d8c14134ffa0ea8dfd0a35ae1ffc7f8d87fa4305a1ed23cf22",
}


def verify(path, expected):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    if digest.hexdigest() != expected:
        raise ValueError(f"SHA-256 mismatch: {path}")


def source_name(entry):
    url = entry.get("source", "")
    parts = urlsplit(url)
    name = Path(parts.path).name
    if (parts.scheme != "https" or not parts.hostname or parts.username is not None
            or not re.fullmatch(r"[\w.+-]+\.tar\.(gz|xz|bz2|lz)", name)
            or not re.fullmatch(r"[a-f0-9]{64}", entry.get("checksum") or "")):
        raise ValueError(f"Missing or invalid pinned source for {entry['name']}")
    return name


def fetch(entry):
    name = source_name(entry)
    CACHE.mkdir(parents=True, exist_ok=True)
    target = CACHE / name
    if target.is_symlink():
        raise ValueError(f"Unexpected source symlink: {target}")
    if target.exists():
        verify(target, entry["checksum"])
    else:
        with tempfile.TemporaryDirectory(dir=CACHE) as tmp:
            partial = Path(tmp) / name
            subprocess.run(["curl", "-q", "-fsSL", "--proto", "=https", "--retry", "3", "--retry-all-errors",
                            "--connect-timeout", "30", "--max-time", "1800",
                            "-o", partial, entry["source"]], check=True)
            verify(partial, entry["checksum"])
            partial.replace(target)
    return target


def formula(entry):
    name = entry["name"]
    bottle = VENDOR / f"{name}.tgz"
    verify(bottle, entry["sha256"])
    with tarfile.open(bottle, "r:gz") as archive:
        recipes = [item for item in archive if item.isfile() and item.name.endswith(f"/.brew/{name}.rb")]
        if len(recipes) != 1:
            raise ValueError(f"Expected one Homebrew formula in {bottle}")
        data = archive.extractfile(recipes[0]).read()
    pin = entry.get("source_revision") or entry["checksum"]
    if pin.encode() not in data:
        raise ValueError(f"Source pin missing in {name} formula")
    for patch in re.findall(rb"^\s*patch\b(.*)$", data, re.MULTILINE):
        if patch.strip() != b":DATA" or b"\n__END__\ndiff --git " not in data:
            raise ValueError(f"Unbundled patch in {name} formula")
    return data


def add_bytes(archive, name, data):
    member = tarfile.TarInfo(name)
    member.size = len(data)
    archive.addfile(member, io.BytesIO(data))


def add_file(archive, path, name):
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"Expected regular file: {path}")
    member = tarfile.TarInfo(name)
    member.size = path.stat().st_size
    if path.suffix == ".sh":
        member.mode = 0o755
    with path.open("rb") as stream:
        archive.addfile(member, stream)


def collect(output=None):
    entries = [item for item in json.loads(LOCK.read_text()) if not item.get("build_only")]
    sources = entries + [QT] + [source for item in entries for source in item.get("supplementary_sources", [])]
    if len({source_name(item).casefold() for item in sources}) != len(sources):
        raise ValueError("Duplicate source filename")
    if output is not None:
        app_lock = NOTICES / LOCK.name
        if (NOTICES.is_symlink() or app_lock.is_symlink() or not app_lock.is_file()
                or app_lock.read_bytes() != LOCK.read_bytes()):
            raise ValueError("Rebuild the app with matching third-party notices")
        for item in entries:
            directory = NOTICES / item["name"]
            if directory.is_symlink() or not any(path.is_file() for path in directory.rglob("*")):
                raise ValueError(f"Missing third-party notices for {item['name']}")
    with ThreadPoolExecutor(max_workers=4) as pool:
        paths = list(pool.map(fetch, sources))
    if output is None:
        return
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        pending = Path(tmp) / output.name
        with tarfile.open(pending, "w:gz", compresslevel=1) as archive:
            add_bytes(archive, "sources.json", (json.dumps(sources, indent=2) + "\n").encode())
            for path in paths:
                add_file(archive, path, f"sources/{path.name}")
            for entry in entries:
                if entry["url"].startswith("https://ghcr.io/v2/homebrew/core/"):
                    add_bytes(archive, f"formulas/{entry['name']}.rb", formula(entry))
            for name in ("Icon.swift", "build.sh", "bundle.py", "package.sh", "release.sh",
                         "release_sources.py", "test.sh", "verify_release.py", "vendor-lock.json"):
                add_file(archive, LOCK.parent / name, f"scripts/{name}")
            for name in ("LICENSE", "THIRD_PARTY_NOTICES.md"):
                add_file(archive, ROOT / name, name)
            for path in sorted(NOTICES.rglob("*")):
                if path.is_symlink() or not path.is_dir():
                    add_file(archive, path, f"ThirdParty/{path.relative_to(NOTICES)}")
        pending.replace(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, nargs="?")
    parser.add_argument("--fetch-only", action="store_true")
    args = parser.parse_args()
    if args.fetch_only == (args.output is not None):
        parser.error("Specify OUTPUT.tar.gz or --fetch-only")
    collect(args.output)
