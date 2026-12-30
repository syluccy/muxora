#!/usr/bin/env python3
"""Bundle pinned command-line tools without modifying the local Homebrew tree."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
VENDOR = ROOT / ".build/vendor"
WORK = ROOT / ".build/bundle"
APP = ROOT / "dist/Muxora.app/Contents"
HELPERS = APP / "Helpers"
LIBS = APP / "Frameworks"
NOTICES = APP / "Resources/ThirdParty"
LOCK = ROOT / "scripts/vendor-lock.json"


def run(*args):
    subprocess.run(args, check=True)


def fetch(entry):
    name = entry["name"]
    target = VENDOR / (name + (".dmg" if name == "mkv" else ".tgz"))
    artifact = target
    if not target.exists():
        artifact = target.with_suffix(".partial")
        headers = ["-H", "Authorization: Bearer QQ=="] if entry["url"].startswith("https://ghcr.io/") else []
        run("curl", "-fsSL", "--retry", "3", "--proto", "=https", *headers, "-o", artifact, entry["url"])
    if hashlib.sha256(artifact.read_bytes()).hexdigest() != entry["sha256"]:
        raise ValueError(f"SHA-256 mismatch: {artifact}")
    if artifact != target:
        artifact.replace(target)
    return target


def locate(root, filename):
    options = [path for path in root.rglob(filename) if path.is_file() and not path.name.startswith("._")]
    if len(options) != 1:
        raise ValueError(f"Expected one {filename}, found {options}")
    return options[0]


def notices(root, name):
    copied = 0
    for file in root.rglob("*"):
        if any(part.startswith(".") or ":" in part for part in file.relative_to(root).parts):
            continue
        title = file.name.lower().split(".")[0].split("-")[0]
        if title in {"license", "licence", "copying", "copyright", "notice", "authors", "patents"} and file.is_file():
            if root not in file.resolve().parents:
                raise ValueError(f"Unexpected notice symlink: {file}")
            target = NOTICES / name / file.relative_to(root)
            target.parent.mkdir(exist_ok=True, parents=True)
            shutil.copyfile(file, target)
            copied += 1
    if not copied:
        raise ValueError(f"No license notices found for {name}")


def install_notices(work):
    for name in ("LICENSE", "THIRD_PARTY_NOTICES.md"):
        target = NOTICES.parent / name
        if target.is_symlink():
            raise ValueError(f"Refusing to replace a linked notice: {target}")
        shutil.copyfile(ROOT / name, target)
    extra = ROOT / "Resources/ThirdParty"
    for source in extra.rglob("*"):
        relative = source.relative_to(extra)
        if any(part.startswith(".") or ":" in part for part in relative.parts):
            continue
        if source.is_symlink():
            raise ValueError(f"Unexpected notice symlink: {source}")
        if source.is_file():
            target = NOTICES / relative
            target.parent.mkdir(exist_ok=True, parents=True)
            shutil.copyfile(source, target)
    for license_name in ("COPYING.GPLv2", "COPYING.GPLv3", "COPYING.LGPLv2.1", "COPYING.LGPLv3"):
        shutil.copyfile(locate(work / "ffmpeg", license_name), NOTICES / "mkv" / license_name)
    (NOTICES / "mkv/Qt.txt").write_text(
        "MKVToolNix 104.0 includes Qt Core 6.11.2 by The Qt Company and contributors.\n"
        "GPL-2.0-only option. See COPYING.GPLv2 and ../Qt for further notices.\n"
        "https://www.qt.io/licensing/  https://code.qt.io/cgit/qt/qtbase.git/\n")
    shutil.copyfile(LOCK, NOTICES / LOCK.name)


def extract(work):
    archives = {e["name"]: fetch(e) for e in json.loads(LOCK.read_text())}
    for name, archive in archives.items():
        if name == "mkv":
            continue
        directory = work / name
        directory.mkdir()
        run("tar", "-xzf", archive, "-C", directory)
        if name != "7zz":
            notices(directory, name)
    mkv = work / "mkv"
    mkv.mkdir()
    sevenzip = work / "7zz/sevenzip/26.06_1/libexec/7zz"
    run(sevenzip, "x", "-y", "-bd", "-o" + str(mkv), archives["mkv"],
        "MKVToolNix.app/Contents/MacOS/mkvpropedit",
        "MKVToolNix.app/Contents/MacOS/libs/libQt6Core.6.11.2.dylib",
        "COPYING.txt", "README.txt", "README.macOS.txt")
    notices(mkv, "mkv")
    for name in ("README.txt", "README.macOS.txt"):
        shutil.copyfile(mkv / name, NOTICES / "mkv" / name)
    install_notices(work)


def bundle(work):
    libraries = {}
    for file in work.rglob("*.dylib"):
        if file.is_file() and not file.name.startswith("._"):
            libraries.setdefault(file.name, set()).add(file.resolve())
    libraries["libQt6Core.6.dylib"] = {locate(work / "mkv", "libQt6Core.6.11.2.dylib")}
    installed = {}

    def install(source, target):
        source = source.resolve(strict=True)
        if work not in source.parents:
            raise ValueError(f"Unexpected symlink: {source}")
        if target in installed:
            if installed[target] != source:
                raise ValueError(f"Conflicting library: {target}")
            return
        installed[target] = source
        shutil.copyfile(source, target)
        target.chmod(0o755)
        lines = subprocess.check_output(["otool", "-L", target], text=True).splitlines()[1:]
        dependencies = [line.strip().split(" (compatibility version")[0] for line in lines if line.startswith("\t")]
        changes = []
        if target.parent == LIBS:
            changes.extend(["-id", "@rpath/" + target.name])
            dependencies = dependencies[1:]  # LC_ID_DYLIB precedes dependencies
        for dep in dependencies:
            if dep.startswith(("/usr/lib/", "/System/Library/")):
                continue
            name = Path(dep).name
            options = libraries.get(name, set())
            if len(options) > 1:
                options = {path for path in options if ("mkv" in path.relative_to(work).parts) == ("mkv" in source.relative_to(work).parts)}
            if len(options) != 1:
                raise ValueError(f"Cannot resolve {dep} for {target}: {options}")
            install(next(iter(options)), LIBS / name)
            changes.extend(["-change", dep, "@loader_path/../Frameworks/" + name])
        if changes:
            run("install_name_tool", *changes, target)
        run("codesign", "--force", "--sign", "-", target)

    for name in ("ffmpeg", "ffprobe", "mkvpropedit"):
        root = work / ("mkv" if name == "mkvpropedit" else "ffmpeg")
        install(locate(root, name), HELPERS / name)
        run(HELPERS / name, "--version" if name == "mkvpropedit" else "-version")


if __name__ == "__main__":
    if not (APP / "MacOS/Muxora").is_file():
        raise SystemExit("Run scripts/build.sh first.")
    if APP.resolve() != APP:
        raise SystemExit("Refusing to modify a linked bundle.")
    for generated in (HELPERS, LIBS, NOTICES):
        if generated.resolve() != generated:
            raise SystemExit(f"Refusing to replace a linked directory: {generated}")
        if generated.exists():
            shutil.rmtree(generated)
    for path in (VENDOR, WORK, HELPERS, LIBS, NOTICES):
        path.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=WORK) as directory:
        extract(Path(directory))
        bundle(Path(directory))
