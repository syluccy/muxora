"""Validate the expanded component installer without installing it."""
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import xml.etree.ElementTree as ET


def require(condition, message):
    if not condition:
        raise ValueError(message)


def output(*args):
    return subprocess.check_output(args, text=True, stderr=subprocess.STDOUT)


def verify_binary(binary, frameworks):
    require(output("lipo", "-archs", binary).strip() == "arm64", f"Wrong CPU: {binary}")
    commands = output("otool", "-l", binary)
    minimum = re.search(r"\bminos ([\d.]+)", commands)
    require(minimum and re.search(r"\bplatform (1|MACOS)\s", commands)
            and tuple(map(int, minimum[1].split("."))) <= (15, 0, 0), f"Wrong OS: {binary}")
    dependencies = output("otool", "-L", binary).splitlines()[1:]
    if binary.parent == frameworks:
        require(dependencies[0].strip().split()[0] == "@rpath/" + binary.name, f"Bad ID: {binary}")
        dependencies = dependencies[1:]
    for line in dependencies:
        dep = line.strip().split(" (compatibility version")[0]
        if dep.startswith(("/usr/lib/", "/System/Library/")) and ".." not in Path(dep).parts:
            continue
        name = Path(dep).name
        require(dep == "@loader_path/../Frameworks/" + name and (frameworks / name).is_file(),
                f"Unresolved dependency in {binary}: {dep}")
    output("codesign", "--verify", "--strict", binary)
    require("Signature=adhoc" in output("codesign", "-dv", binary), f"Wrong signature: {binary}")


def verify(expanded):
    info = plistlib.loads(Path("Resources/Info.plist").read_bytes())
    metadata = ET.parse(expanded / "PackageInfo").getroot()
    require(metadata.get("identifier") == info["CFBundleIdentifier"]
            and metadata.get("version") == info["CFBundleShortVersionString"]
            and metadata.get("install-location") == "/", "Installer metadata mismatch")
    payload = expanded / "Payload"
    app = payload / "Applications/Muxora.app"
    for path in payload.rglob("*"):
        require(not path.is_symlink() and (path in (app.parent, app) or app in path.parents),
                f"Unexpected payload: {path}")
    contents = app / "Contents"
    require(plistlib.loads((contents / "Info.plist").read_bytes()) == info
            and info["LSMinimumSystemVersion"] == "15.0", "App metadata mismatch")
    for name in ("LICENSE", "THIRD_PARTY_NOTICES.md"):
        require((contents / "Resources" / name).read_bytes() == Path(name).read_bytes(),
                f"Stale notice: {name}")
    output("codesign", "--verify", "--deep", "--strict", app)
    frameworks = contents / "Frameworks"
    helpers = contents / "Helpers"
    require({p.name for p in helpers.iterdir()} == {"ffmpeg", "ffprobe", "mkvpropedit"},
            "Wrong helper set")
    for binary in [contents / "MacOS/Muxora", *helpers.iterdir(), *frameworks.iterdir()]:
        verify_binary(binary, frameworks)
    for helper in helpers.iterdir():
        output(helper, "--version" if helper.name == "mkvpropedit" else "-version")
    print("Verified installer metadata, notices, signatures, arm64, macOS and dependencies")


if __name__ == "__main__":
    verify(Path(sys.argv[1]))
