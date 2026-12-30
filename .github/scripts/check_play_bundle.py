"""Check a release App Bundle against Google Play's upload rules. Never sign or upload.

Run from app/ after `flutter build appbundle --release`. Reads the bundle's
native libraries and the merged release manifest that Gradle leaves behind.
"""

import argparse
import json
from pathlib import Path
import re
import struct
import zipfile
from xml.etree import ElementTree


ANDROID = "{http://schemas.android.com/apk/res/android}"
PACKAGE = "app.watchparty.watch_party"
# Google Play, new apps and updates since 31 August 2026.
MIN_TARGET_SDK = 36
# Google Play requires 16 KB page support in 64-bit native libraries.
PAGE = 16 * 1024
BUNDLE = Path("build/app/outputs/bundle/release/app-release.aab")
LEDGER = Path(__file__).with_name("play_permissions.json")
PT_LOAD = 1


def load_alignments(data):
    """Alignment of each loadable segment in a 64-bit little-endian ELF file."""
    if data[:6] != b"\x7fELF\x02\x01":
        raise SystemExit("Expected 64-bit little-endian native libraries.")
    offset = struct.unpack_from("<Q", data, 32)[0]
    size, count = struct.unpack_from("<HH", data, 54)
    headers = (offset + i * size for i in range(count))
    return [
        struct.unpack_from("<Q", data, at + 48)[0]
        for at in headers
        if struct.unpack_from("<I", data, at)[0] == PT_LOAD
    ]


def check_native_libraries(bundle):
    with zipfile.ZipFile(bundle) as archive:
        names = [n for n in archive.namelist() if re.fullmatch(r"base/lib/(arm64-v8a|x86_64)/[^/]+\.so", n)]
        if not any("/arm64-v8a/" in name for name in names):
            raise SystemExit("Expected 64-bit ARM libraries in the bundle.")
        bad = [n for n in names if not (a := load_alignments(archive.read(n))) or min(a) < PAGE]
    if bad:
        raise SystemExit("Not built for 16 KB pages: " + ", ".join(sorted(bad)))
    return len(names)


def check_manifest(xml, ledger):
    root = ElementTree.fromstring(xml)
    if root.get("package") != PACKAGE:
        raise SystemExit("Unexpected package in the release manifest.")
    sdk = root.find("uses-sdk")
    target = int(sdk.get(ANDROID + "targetSdkVersion", "0")) if sdk is not None else 0
    if target < MIN_TARGET_SDK:
        raise SystemExit(f"Google Play needs targetSdkVersion {MIN_TARGET_SDK} or higher, found {target}.")
    app = root.find("application")
    if app is None or any(app.get(ANDROID + flag, "false") != "false" for flag in ("debuggable", "testOnly")):
        raise SystemExit("Expected a non-debuggable, non-test-only application.")
    # Libraries can add permissions too, so compare the merged list.
    found = {
        node.get(ANDROID + "name").replace("${applicationId}", PACKAGE)
        for node in root
        if node.tag.startswith("uses-permission")
    }
    if missing := sorted(found - ledger.keys()):
        raise SystemExit(
            "New Android permissions need a Play Console answer. Add each one, with the reason "
            f"people will be given, to .github/scripts/{LEDGER.name}: " + ", ".join(missing)
        )
    return target, sorted(found)


def find_manifest(root=Path("build/app/intermediates")):
    # Gradle plugin versions differ in the folder names around the variant.
    found = [
        path
        for path in root.glob("merged_manifest/release/**/AndroidManifest.xml")
    ] or list(root.glob("merged_manifests/release/**/AndroidManifest.xml"))
    if len(found) != 1:
        raise SystemExit(f"Expected one merged release manifest, found {len(found)}.")
    return found[0]


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bundle", type=Path, default=BUNDLE)
    parser.add_argument("--manifest", type=Path)
    args = parser.parse_args(argv)
    if not args.bundle.is_file():
        raise SystemExit("Missing release App Bundle.")
    manifest = args.manifest or find_manifest()
    target, permissions = check_manifest(manifest.read_text(encoding="utf-8"), json.loads(LEDGER.read_text()))
    count = check_native_libraries(args.bundle)
    print(f"PASS targetSdk={target} nativeLibraries={count} permissions={len(permissions)}")


if __name__ == "__main__":
    main()
