"""Check the compiled debug APK from app/ without logging SDK output."""

import os
from pathlib import Path
import re
import subprocess
from xml.etree import ElementTree


APK = Path("build/app/outputs/flutter-apk/app-debug.apk")
PRODUCTION_APP_ID = "1:487069065014:android:b0a61ad39cc3911d86dd97"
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
RESOURCE = re.compile(r"^[ \t]*resource[ \t]+(0x[\da-fA-F]{8})[ \t]+(\S+)", re.MULTILINE)
BACKUP_POLICIES = {
    "xml/backup_rules": "fullBackupContent",
    "xml/data_extraction_rules": "dataExtractionRules",
}
EXCLUSIONS = {
    ("file", "datastore/FlutterSharedPreferences.preferences_pb"),
    ("sharedpref", "com.google.android.gms.measurement.prefs.xml"),
    ("sharedpref", "com.google.firebase.crashlytics.xml"),
    ("sharedpref", "FirebasePerfSharedPrefs.xml"),
    ("file", ".com.google.firebase.crashlytics.files.v1"),
    ("file", ".crashlytics.v3"),
    ("database", "google_app_measurement_local.db"),
    ("database", "google_app_measurement.db"),
}


def resource_index(table):
    # Retain only resource IDs/names and the two policies' file entries.
    headers = []
    policies = {name: [] for name in BACKUP_POLICIES}
    current = None
    for line in table.splitlines():
        if match := RESOURCE.match(line):
            headers.append(match[0])
            current = policies.get(match[2])
        elif current is not None and line.lstrip().startswith("("):
            current.append(line.strip())
        else:
            current = None
    return "\n".join(headers), policies


def check_backup_references(app, table):
    # apkanalyzer can print @ref/0x... for a compiled XML reference.
    # Resolve it against this APK's table, never a hardcoded build ID.
    entries = RESOURCE.findall(table)
    for resource, key in BACKUP_POLICIES.items():
        ids = [value.lower() for value, name in entries if name == resource]
        if len(ids) != 1 or sum(value.lower() == ids[0] for value, _ in entries) != 1:
            raise SystemExit(f"Missing or ambiguous packaged policy for {key}.")
        ref = app.get(ANDROID + key, "")
        if ref != "@" + resource and ref.lower() not in ("@" + ids[0], "@ref/" + ids[0]):
            raise SystemExit(f"Unexpected packaged backup policy for {key}.")


def check_backup_contents(policies, read_xml):
    # Release builds can shorten paths. Only accept one default XML file per
    # referenced policy, so a device-specific override cannot go unchecked.
    for resource, entries in policies.items():
        match = re.fullmatch(
            r"\(\) \(file\) (res/(?:[\w-]+/)*[\w-]+\.xml) type=XML",
            entries[0] if len(entries) == 1 else "",
        )
        if not match:
            raise SystemExit("Missing or ambiguous packaged backup XML file.")
        try:
            root = ElementTree.fromstring(read_xml("/" + match[1]))
        except ElementTree.ParseError:
            raise SystemExit("Could not decode packaged backup XML.") from None
        groups = [root]
        if resource == "xml/data_extraction_rules":
            tags = sorted(node.tag for node in root)
            if root.tag != "data-extraction-rules" or tags != ["cloud-backup", "device-transfer"]:
                raise SystemExit("Unexpected packaged backup transfer groups.")
            groups = list(root)
        elif root.tag != "full-backup-content":
            raise SystemExit("Unexpected packaged legacy backup policy.")
        for group in groups:
            if (
                len(group) != len(EXCLUSIONS)
                or any(
                    node.tag != "exclude" or len(node) or set(node.attrib) != {"domain", "path"}
                    for node in group
                )
                or {(node.get("domain"), node.get("path")) for node in group} != EXCLUSIONS
            ):
                raise SystemExit("Unexpected packaged backup exclusions.")


def check_manifest(xml, table, *, isolated_beta=False):
    try:
        root = ElementTree.fromstring(xml)
    except ElementTree.ParseError:
        raise SystemExit("Could not decode the packaged manifest.") from None
    apps = root.findall("application")
    if root.tag != "manifest" or len(apps) != 1:
        raise SystemExit("Expected one application in the packaged manifest.")
    app = apps[0]
    check_backup_references(app, table)
    defaults = DEFAULTS + ("firebase_messaging_auto_init_enabled",) if isolated_beta else DEFAULTS
    for key in defaults:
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


def check_firebase_app_id(resources, expected=PRODUCTION_APP_ID):
    # Require one literal default and no configuration-specific overrides.
    # Never include resource values or the raw SDK output in diagnostics.
    count = 0
    values = []
    current = False
    for line in resources.splitlines():
        if match := RESOURCE.match(line):
            current = match[2] == "string/google_app_id"
            if current:
                count += 1
        elif current and line.lstrip().startswith("("):
            values.append(line.strip())
    if count != 1 or values != [f'() "{expected}"']:
        raise SystemExit("Unexpected or ambiguous packaged Firebase app ID.")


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
    resources = inspect_apk(tools[max(tools)], "dump", "resources")
    check_firebase_app_id(resources)
    table, policies = resource_index(resources)
    check_manifest(xml, table)
    check_resources(table)
    check_backup_contents(
        policies, lambda path: inspect_apk(analyzer, "resources", "xml", "--file", path)
    )


if __name__ == "__main__":
    main()
