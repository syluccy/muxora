"""Regression tests for the installer verification gate."""
from pathlib import Path
import unittest
from unittest.mock import patch

from scripts.verify_release import verify_binary


class ReleaseTests(unittest.TestCase):
    def check_binary(self, *, cpu="arm64", minimum="15.0", dependency="/usr/lib/libSystem.B.dylib",
                     signature="adhoc"):
        binary = Path("Contents/Helpers/ffprobe")
        with patch("scripts.verify_release.output", side_effect=[
                cpu, f"platform 1\n minos {minimum}", f"{binary}:\n\t{dependency}", "",
                f"Signature={signature}"]):
            verify_binary(binary, Path("Contents/Frameworks"))

    def test_system_library(self):
        self.check_binary()

    def test_incompatible_binary(self):
        for change in ({"cpu": "x86_64"}, {"minimum": "15.1"}, {"signature": "unsigned"}):
            with self.subTest(change), self.assertRaises(ValueError):
                self.check_binary(**change)

    def test_invalid_dependencies(self):
        for path in ("/opt/homebrew/lib/libopus.dylib", "@loader_path/../Frameworks/missing",
                     "/usr/lib/../../opt/local/lib/libopus.dylib"):
            with self.subTest(path), self.assertRaises(ValueError):
                self.check_binary(dependency=path)


class UploadTests(unittest.TestCase):
    @patch("scripts.upload_release.run")
    def test_remote(self, run):
        from scripts.upload_release import verify_remote
        tag = "v1.2.3"
        refs = "object refs/tags/v1.2.3\nhead refs/tags/v1.2.3^{}"
        release = '{"tagName":"v1.2.3","isDraft":false,"assets":[]}'
        run.side_effect = [refs, release]
        verify_remote(tag, "head", [Path("asset")])
        for responses in ([""], ["other refs/tags/v1.2.3"], [refs, release.replace("false", "true")],
                          [refs, release.replace("[]", '[{"name":"asset"}]')]):
            run.side_effect = responses
            with self.subTest(responses), self.assertRaises(ValueError):
                verify_remote(tag, "head", [Path("asset")])

    def test_assets(self):
        from scripts.upload_release import digest, verify_assets
        import tempfile
        with tempfile.TemporaryDirectory(dir=".") as directory:
            folder = Path(directory) / "assets"
            folder.mkdir()
            receipt = Path(directory) / "receipt"
            files = [folder / name for name in ("Muxora-1.2.3-arm64.pkg", "Muxora-ThirdParty-Sources.tar.gz",
                                                "THIRD_PARTY_NOTICES.md")]
            for path in files:
                path.write_text(path.name)
            sums = folder / "SHA256SUMS.txt"
            sums.write_text("".join(f"{digest(path)}  {path.name}\n" for path in files))
            receipt.write_text(f"head {digest(sums)}\n")
            self.assertEqual(verify_assets(folder, "1.2.3", receipt, "head"), files + [sums])
            with self.assertRaises(ValueError):
                verify_assets(folder, "1.2.3", receipt, "other")
            files[0].write_text("changed")
            with self.assertRaises(ValueError):
                verify_assets(folder, "1.2.3", receipt, "head")
            (folder / "extra").touch()
            with self.assertRaises(ValueError):
                verify_assets(folder, "1.2.3", receipt, "head")
