import hashlib
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from logosworship_app.tool.update_manifest import generate, parse_notes, version_from_pubspec

class UpdateManifestTest(unittest.TestCase):
    def test_version_and_notes(self):
        self.assertEqual(version_from_pubspec("version: 1.0.0+1\n"), ("1.0.0", 1))
        for unsafe in ("token=value", "C:/Users/local", "build/secret.jks", "ghp_abc", "비밀번호"):
            with self.subTest(unsafe=unsafe), self.assertRaises(ValueError):
                parse_notes("const Map<String, List<String>> kReleaseNotes = {'1.0.0': ['" + unsafe + "',],};")
        with self.assertRaises(ValueError):
            version_from_pubspec("version: bad+0")

    def test_merge_and_hash(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            app = root / "logosworship_app"
            core = app / "lib/core"
            core.mkdir(parents=True)
            (app / "pubspec.yaml").write_text("version: 1.1.0+2\n", encoding="utf-8")
            (core / "release_notes.dart").write_text(
                "const Map<String, List<String>> kReleaseNotes = {'1.1.0': ['새 기능',],};", encoding="utf-8")
            (root / "docs").mkdir()
            old = root / "docs/update.json"
            history = {"versionName": "1.0.0", "versionCode": 1,
                       "changelog": [{"version": "1.0.0", "changes": ["이전 기능"]}]}
            old.write_text(json.dumps(history), encoding="utf-8")
            apk = root / "signed.apk"
            payload = b"PK\x03\x04fixture"
            apk.write_bytes(payload)
            _, manifest, notes = generate(root, apk)
            self.assertEqual(len(manifest), 7)
            self.assertEqual(manifest["sha256"], hashlib.sha256(payload).hexdigest())
            self.assertEqual([row["version"] for row in manifest["changelog"]], ["1.1.0", "1.0.0"])
            self.assertIn("LogosWorship-1.1.0.apk", notes)
            history["changelog"][0]["changes"] = ["internal/path"]
            old.write_text(json.dumps(history), encoding="utf-8")
            with self.assertRaises(ValueError):
                generate(root, apk)
