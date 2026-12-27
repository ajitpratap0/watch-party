"""Check the compiled debug APK from app/ without logging SDK output."""

import os
from pathlib import Path
import re
import subprocess
from xml.etree import ElementTree


APK = Path("build/app/outputs/flutter-apk/app-debug.apk")
ANDROID = "{http://schemas.android.com/apk/res/android}"
NAME = ANDROID + "name"
DEFAULTS = (
    "firebase_analytics_collection_enabled",
    "firebase_crashlytics_collection_enabled",
    "firebase_performance_collection_enabled",
    "google_analytics_automatic_screen_reporting_enabled",
    "google_analytics_adid_collection_enabled",
    "google_analytics_default_allow_analytics_storage",
    "google_analytics_default_allow_ad_storage",
    "google_analytics_default_allow_ad_user_data",
    "google_analytics_default_allow_ad_personalization_signals",
)
DENIED = {
    "com.google.android.gms.permission.AD_ID",
    "android.permission.ACCESS_ADSERVICES_AD_ID",
    "android.permission.ACCESS_ADSERVICES_ATTRIBUTION",
}
MESSAGING = "io.flutter.plugins.firebase.messaging.FlutterFirebaseMessaging"


def check_backup_references(app, table):
    # apkanalyzer can print @ref/0x... for a compiled XML reference.
    # Resolve it against this APK's table, never a hardcoded build ID.
    entries = re.findall(
        r"^[ \t]*resource[ \t]+(0x[\da-fA-F]{8})[ \t]+(\S+)", table, re.MULTILINE
    )
    for key, resource in (
        ("fullBackupContent", "xml/backup_rules"),
        ("dataExtractionRules", "xml/data_extraction_rules"),
    ):
        ids = [value.lower() for value, name in entries if name == resource]
        if len(ids) != 1 or sum(value.lower() == ids[0] for value, _ in entries) != 1:
            raise SystemExit(f"Missing or ambiguous packaged policy for {key}.")
        ref = app.get(ANDROID + key, "")
        if ref != "@" + resource and ref.lower() not in ("@" + ids[0], "@ref/" + ids[0]):
            raise SystemExit(f"Unexpected packaged backup policy for {key}.")


def check_manifest(xml, table):
    try:
        root = ElementTree.fromstring(xml)
    except ElementTree.ParseError:
        raise SystemExit("Could not decode the packaged manifest.") from None
    apps = root.findall("application")
    if root.tag != "manifest" or len(apps) != 1:
        raise SystemExit("Expected one application in the packaged manifest.")
    app = apps[0]
    check_backup_references(app, table)
    for key in DEFAULTS:
        flags = [node for node in app.findall("meta-data") if node.get(NAME) == key]
        if (
            len(flags) != 1
            or flags[0].get(ANDROID + "value") != "false"
            or ANDROID + "resource" in flags[0].attrib
        ):
            raise SystemExit(f"Expected one disabled application default for {key}.")
    for node in root:
        if node.tag.startswith("uses-permission") and node.get(NAME) in DENIED:
            raise SystemExit("Packaged manifest requests an advertising permission.")
    if any(
        node.get(NAME) == "com.google.firebase.provider.FirebaseInitProvider"
        for node in app.findall("provider")
    ):
        raise SystemExit("Unexpected automatic Firebase initialization.")
    for tag, suffix in (("receiver", "Receiver"), ("provider", "InitProvider")):
        name = MESSAGING + suffix
        nodes = [node for node in app.findall(tag) if node.get(NAME) == name]
        if len(nodes) != 1 or nodes[0].get(ANDROID + "enabled", "true") != "true":
            raise SystemExit(f"Expected an enabled Flutter messaging {tag}.")
    return root


def check_resources(table):
    names = re.findall(
        r"^[ \t]*resource[ \t]+0x[\da-fA-F]+[ \t]+string/(\S+)", table, re.MULTILINE
    )
    if "google_app_id" not in names:
        raise SystemExit("Missing Firebase app ID string resource.")
    if "com.google.firebase.crashlytics.mapping_file_id" not in names:
        raise SystemExit("Missing Crashlytics mapping ID string resource.")


def inspect_apk(tool, *args):
    try:
        return subprocess.run(
            [tool, *args, APK],
            check=True,
            capture_output=True,
            encoding="utf-8",
            timeout=90,
        ).stdout
    except (OSError, subprocess.SubprocessError, UnicodeError):
        raise SystemExit(f"APK inspection failed with {Path(tool).name}.") from None


def main():
    if not APK.is_file():
        raise SystemExit("Missing Flutter debug APK.")
    sdk = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
    if not sdk:
        raise SystemExit("Android SDK location unavailable.")
    analyzer = Path(sdk) / "cmdline-tools/latest/bin/apkanalyzer"
    # Hosted runners have multiple Build Tools versions. Prefer the newest stable one.
    tools = {
        tuple(map(int, path.parent.name.split("."))): path
        for path in Path(sdk).glob("build-tools/*/aapt2")
        if re.fullmatch(r"\d+\.\d+\.\d+", path.parent.name)
    }
    if not tools:
        raise SystemExit("Android SDK Build Tools missing aapt2.")
    xml = inspect_apk(analyzer, "manifest", "print")
    table = inspect_apk(tools[max(tools)], "dump", "resources", "--no-values")
    check_manifest(xml, table)
    check_resources(table)


if __name__ == "__main__":
    main()
