"""Run with python3 -B .github/scripts/test_check_play_bundle.py."""

import json
from pathlib import Path
import struct
import tempfile
import unittest
import zipfile

import check_play_bundle as guard


def elf(*alignments):
    header = b"\x7fELF\x02\x01" + bytes(26) + struct.pack("<Q", 64) + bytes(14)
    header += struct.pack("<HH", 56, len(alignments)) + bytes(6)
    return header + b"".join(struct.pack("<II5QQ", 1, 0, 0, 0, 0, 0, 0, a) for a in alignments)


def manifest(target=36, package=guard.PACKAGE, permission="android.permission.INTERNET", app=""):
    return f"""<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="{package}">
      <uses-sdk android:minSdkVersion="24" android:targetSdkVersion="{target}"/>
      <uses-permission android:name="{permission}"/>
      <application {app}/></manifest>"""


class PlayBundleTest(unittest.TestCase):
    ledger = json.loads(guard.LEDGER.read_text())

    def bundle(self, files):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        path = Path(temp.name) / "app.aab"
        with zipfile.ZipFile(path, "w") as archive:
            for name, data in files.items():
                archive.writestr(name, data)
        return path

    def test_accepts_a_current_release(self):
        self.assertEqual(guard.check_manifest(manifest(), self.ledger), (36, ["android.permission.INTERNET"]))
        path = self.bundle({"base/lib/arm64-v8a/a.so": elf(16384, 65536), "base/lib/armeabi-v7a/a.so": b"32-bit"})
        self.assertEqual(guard.check_native_libraries(path), 1)

    def test_rejects_old_target_wrong_package_and_debug_builds(self):
        for xml in (manifest(target=35), manifest(package="other"), manifest(app='android:debuggable="true"')):
            with self.assertRaises(SystemExit):
                guard.check_manifest(xml, self.ledger)

    def test_names_a_permission_without_a_play_answer(self):
        with self.assertRaisesRegex(SystemExit, "FOREGROUND_SERVICE_EXAMPLE"):
            guard.check_manifest(manifest(permission="android.permission.FOREGROUND_SERVICE_EXAMPLE"), self.ledger)

    def test_reads_the_manifest_that_ships(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            for folder in ("merged_manifest/release/a", "merged_manifest/release/b", "merged_manifests/release/c"):
                (root / folder).mkdir(parents=True)
                (root / folder / "AndroidManifest.xml").touch()
            self.assertEqual(guard.find_manifest(root).parent.name, "c")

    def test_rejects_small_page_or_missing_arm_libraries(self):
        for files in (
            {"base/lib/arm64-v8a/a.so": elf(16384, 4096)},
            {"base/lib/arm64-v8a/a.so": elf()},
            {"base/lib/x86_64/a.so": elf(16384)},
        ):
            with self.assertRaises(SystemExit):
                guard.check_native_libraries(self.bundle(files))


if __name__ == "__main__":
    unittest.main()
