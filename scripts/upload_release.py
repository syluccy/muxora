#!/usr/bin/env python3
"""Upload a locally prepared build only to an approved existing release."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess

REPO = "github.com/syluccy/muxora"


def run(*args):
    return subprocess.check_output(args, text=True).strip()


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(path):
    sha = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            sha.update(chunk)
    return sha.hexdigest()


def verify_assets(folder, version, receipt, head):
    names = [f"Muxora-{version}-arm64.pkg", "Muxora-ThirdParty-Sources.tar.gz", "THIRD_PARTY_NOTICES.md"]
    assets = [folder / name for name in names + ["SHA256SUMS.txt"]]
    require(folder.resolve() == folder.absolute() and set(folder.iterdir()) == set(assets),
            "Unexpected release directory or files")
    for path in assets:
        require(path.is_file() and not path.is_symlink() and path.stat().st_size, f"Invalid asset: {path}")
    require(receipt.read_text() == f"{head} {digest(assets[-1])}\n", "Rebuild from this clean commit")
    expected = "".join(f"{digest(path)}  {path.name}\n" for path in assets[:-1])
    require(assets[-1].read_text() == expected, "Asset checksum mismatch")
    return assets


def verify_remote(tag, head, assets):
    ref = f"refs/tags/{tag}"
    refs = run("git", "ls-remote", "--tags", f"https://{REPO}.git", ref, ref + "^{}")
    tags = {name: sha for sha, name in (line.split() for line in refs.splitlines())}
    require(tags.get(ref + "^{}", tags.get(ref)) == head, "Remote tag missing or differs from HEAD")
    release = json.loads(run("gh", "release", "view", tag, "--repo", REPO, "--json", "tagName,isDraft,assets"))
    require(release["tagName"] == tag and not release["isDraft"], "Expected an existing published release")
    existing = {item["name"] for item in release["assets"]}
    require(not existing.intersection(path.name for path in assets), "Refusing to replace assets")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--approved-tag", required=True)
    tag = parser.parse_args().approved_tag
    os.chdir(Path(__file__).resolve().parents[1])
    version = plistlib.loads(Path("Resources/Info.plist").read_bytes())["CFBundleShortVersionString"]
    require(re.fullmatch(r"\d+\.\d+\.\d+", version) and tag == "v" + version, "Wrong tag")
    require(not run("git", "status", "--porcelain"), "Dirty checkout")
    head = run("git", "rev-parse", "HEAD")
    files = verify_assets(Path("dist/release") / version, version, Path(f".build/release-{version}.txt"), head)
    verify_remote(tag, head, files)
    subprocess.run(["gh", "release", "upload", tag, "--repo", REPO, *files], check=True)
