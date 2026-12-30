import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from scripts import bundle


class NoticeTests(unittest.TestCase):
    def setUp(self):
        scratch = bundle.ROOT / ".build/notices"
        scratch.mkdir(parents=True, exist_ok=True)
        temp = tempfile.TemporaryDirectory(dir=scratch)
        self.addCleanup(temp.cleanup)
        self.work = Path(temp.name)
        self.dest = self.work / "Resources/ThirdParty"
        self.dest.mkdir(parents=True)
        target = patch.object(bundle, "NOTICES", self.dest)
        target.start()
        self.addCleanup(target.stop)

    def test_only_notices(self):
        root = self.work / "vendor"
        root.mkdir()
        for name in ("COPYING.txt:com.apple.provenance", "._LICENSE", "NOTICEREF_new.3ssl.gz"):
            (root / name).write_text("metadata")
        with self.assertRaises(ValueError):
            bundle.notices(root, "vendor")
        (root / "LICENSE-BSD2.md").write_text("notice")
        bundle.notices(root, "vendor")
        self.assertEqual(list((self.dest / "vendor").iterdir()), [self.dest / "vendor/LICENSE-BSD2.md"])

    def test_notice_coverage(self):
        root = self.work / "ffmpeg"
        root.mkdir()
        for suffix in ("GPLv2", "GPLv3", "LGPLv2.1", "LGPLv3"):
            (root / ("COPYING." + suffix)).write_text(suffix)
        bundle.install_notices(self.work)
        for name in ("LICENSE", "THIRD_PARTY_NOTICES.md"):
            self.assertEqual((self.dest.parent / name).read_bytes(), (bundle.ROOT / name).read_bytes())
        for name in ("Homebrew/LICENSE.txt", "Qt/Attributions.txt", "Qt/pcre2-LICENCE.md",
                     "mkv/Boost-1.0.txt", "mkv/COPYING.GPLv2", "mkv/COPYING.LGPLv3", "libvpx/PATENTS"):
            self.assertTrue((self.dest / name).read_text().strip(), name)
        index = (self.dest.parent / "THIRD_PARTY_NOTICES.md").read_text()
        for item in json.loads((self.dest / "vendor-lock.json").read_text()):
            if not item.get("build_only"):
                self.assertIn(item["version"], index)
