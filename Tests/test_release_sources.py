import hashlib
import json
from pathlib import Path
import tarfile
import tempfile
import unittest
from unittest.mock import patch

from scripts import release_sources as sources


class SourceTests(unittest.TestCase):
    def setUp(self):
        build = sources.ROOT / ".build"
        build.mkdir(exist_ok=True)
        tmp = tempfile.TemporaryDirectory(dir=build)
        self.addCleanup(tmp.cleanup)
        self.cache = Path(tmp.name)
        self.entry = {"name": "demo", "source": "https://example.org/demo.tar.gz",
                      "checksum": hashlib.sha256(b"expected").hexdigest()}
        cache = patch.object(sources, "CACHE", self.cache)
        cache.start()
        self.addCleanup(cache.stop)

    def test_missing_or_unsafe_pin_rejected_before_download(self):
        with patch.object(sources.subprocess, "run") as run:
            for override in ({"source": ""}, {"checksum": None}, {"source": "http://example.org/demo.tar.gz"},
                             {"source": "https://user@example.org/demo.tar.gz"}):
                with self.assertRaisesRegex(ValueError, "invalid pinned source"):
                    sources.fetch({**self.entry, **override})
            run.assert_not_called()

    def test_reject_corrupt_cache_and_symlink(self):
        path = self.cache / "demo.tar.gz"
        path.write_bytes(b"tampered")
        with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
            sources.fetch(self.entry)
        path.rename(self.cache / "target")
        path.symlink_to(self.cache / "target")
        with self.assertRaisesRegex(ValueError, "symlink"):
            sources.fetch(self.entry)

    def test_bad_download_not_cached(self):
        def download(command, check):
            Path(command[command.index("-o") + 1]).write_bytes(b"damaged")

        with patch.object(sources.subprocess, "run", side_effect=download):
            with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
                sources.fetch(self.entry)
        self.assertEqual(list(self.cache.iterdir()), [])

    def test_stale_app_lock_rejected_before_network(self):
        (self.cache / sources.LOCK.name).write_text("[]")
        with patch.object(sources, "NOTICES", self.cache), patch.object(sources, "fetch") as fetch:
            with self.assertRaisesRegex(ValueError, "matching third-party notices"):
                sources.collect(self.cache / "release.tar.gz")
            fetch.assert_not_called()

    def test_formula_requires_pinned_bottle_and_included_patch(self):
        bottle = self.cache / "demo.tgz"
        with tarfile.open(bottle, "w:gz") as archive:
            data = self.entry["checksum"].encode() + b"\n  patch do\n"
            sources.add_bytes(archive, "demo/1/.brew/demo.rb", data)
        with patch.object(sources, "VENDOR", self.cache):
            with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
                sources.formula({**self.entry, "sha256": "0" * 64})
            with self.assertRaisesRegex(ValueError, "Unbundled patch"):
                sources.formula({**self.entry, "sha256": hashlib.sha256(bottle.read_bytes()).hexdigest()})

    def test_manifest_covers_runtime_only_and_supplementary_sources(self):
        entries = json.loads(sources.LOCK.read_text())
        expected = {item["name"] for item in entries if not item.get("build_only")}
        expected.update({"qtbase", "libiconv", "gettext", "gmp", "zlib"})

        def offline(item):
            path = self.cache / sources.source_name(item)
            path.write_text(item["name"])
            return path

        output = self.cache / "release.tar.gz"
        notices = self.cache / "notices"
        notices.mkdir()
        (notices / sources.LOCK.name).write_bytes(sources.LOCK.read_bytes())
        for item in entries:
            if not item.get("build_only"):
                directory = notices / item["name"]
                directory.mkdir()
                (directory / "NOTICE").write_text("Notice text")
        with patch.object(sources, "fetch", side_effect=offline), \
                patch.object(sources, "formula", return_value=b"recipe"), \
                patch.object(sources, "NOTICES", notices):
            sources.collect(output)
        with tarfile.open(output) as archive:
            manifest = json.load(archive.extractfile("sources.json"))
            self.assertEqual({item["name"] for item in manifest}, expected)
            self.assertNotIn("7zz", expected)
            for item in manifest:
                member = archive.extractfile(f"sources/{sources.source_name(item)}")
                self.assertEqual(member.read().decode(), item["name"])
            self.assertIn("formulas/x264.rb", archive.getnames())
            self.assertNotIn("formulas/7zz.rb", archive.getnames())
            self.assertIn("ThirdParty/mkv/NOTICE", archive.getnames())
            self.assertTrue(all(m.isfile() and not (m.uid or m.gid or m.uname or m.gname)
                                for m in archive.getmembers()))
            self.assertIn("THIRD_PARTY_NOTICES.md", archive.getnames())
