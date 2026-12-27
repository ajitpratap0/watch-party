"""Run with python3 -B .github/scripts/test_check_android_telemetry.py."""

from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch
from xml.etree import ElementTree

import check_android_telemetry as guard


DEFAULTS = """
firebase_analytics_collection_enabled
firebase_crashlytics_collection_enabled
firebase_performance_collection_enabled
google_analytics_automatic_screen_reporting_enabled
google_analytics_adid_collection_enabled
google_analytics_default_allow_analytics_storage
google_analytics_default_allow_ad_storage
google_analytics_default_allow_ad_user_data
google_analytics_default_allow_ad_personalization_signals
""".split()
FLAGS = [
    f'<meta-data android:name="{key}" android:value="false"/>' for key in DEFAULTS
]
PLUGIN = "io.flutter.plugins.firebase.messaging.FlutterFirebaseMessaging"
MANIFEST = f"""
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
          package="synthetic">
  <uses-permission android:name="android.permission.INTERNET"/>
  <application android:fullBackupContent="@xml/backup_rules"
               android:dataExtractionRules="@xml/data_extraction_rules">
    {''.join(FLAGS)}
    <receiver android:name="{PLUGIN}Receiver"/>
    <provider android:name="{PLUGIN}InitProvider" android:exported="false"/>
  </application>
</manifest>
"""
APP_ID = "    resource 0x7f010000 string/google_app_id"
MAPPING_ID = "    resource 0x7f010001 string/com.google.firebase.crashlytics.mapping_file_id"


RULES = "    resource 0x7f120000 xml/backup_rules"
EXTRACTION = "    resource 0x7f120001 xml/data_extraction_rules"
TABLE = "\n".join((APP_ID, MAPPING_ID, RULES, EXTRACTION))
COMPILED = MANIFEST.replace("@xml/backup_rules", "@ref/0x7f120000").replace(
    "@xml/data_extraction_rules", "@ref/0x7f120001"
)


class PackagedDefaultsTest(unittest.TestCase):
    def test_packaged_backup_rules_must_be_attached(self):
        for name in ("backup_rules", "data_extraction_rules"):
            with self.subTest(name=name), self.assertRaises(SystemExit):
                guard.check_manifest(MANIFEST.replace("@xml/" + name, "false"), TABLE)

    def test_compiled_policy_ids_must_match_the_packaged_xml_resources(self):
        guard.check_manifest(COMPILED, TABLE)
        guard.check_manifest(COMPILED.replace("@ref/", "@"), TABLE)
        guard.check_manifest(MANIFEST, TABLE)
        for table in (
            TABLE.replace(RULES, ""),
            TABLE.replace(EXTRACTION, ""),
            TABLE.replace("0x7f120000", "0x7f120001"),
            TABLE.replace("xml/backup_rules", "string/backup_rules"),
            TABLE.replace("xml/backup_rules", "xml/backup_rules_other"),
            TABLE + "\n    resource 0x7f120000 xml/other",
            TABLE + "\n    resource 0x7f120002 xml/backup_rules",
        ):
            with self.subTest(table=table), self.assertRaises(SystemExit):
                guard.check_manifest(COMPILED, table)
        for ref in ("@ref/0x7f120001", "@ref/0x00000000", "@xml/other", "true", ""):
            with self.subTest(ref=ref), self.assertRaises(SystemExit):
                guard.check_manifest(COMPILED.replace("@ref/0x7f120000", ref), TABLE)

    def test_only_reporting_state_is_excluded_from_each_transfer_path(self):
        source = Path(__file__).resolve().parents[2] / "app/android/app/src/main"
        app = ElementTree.parse(source / "AndroidManifest.xml").find("application")
        expected = {
            ("file", "datastore/FlutterSharedPreferences.preferences_pb"),
            ("sharedpref", "com.google.android.gms.measurement.prefs.xml"),
            ("sharedpref", "com.google.firebase.crashlytics.xml"),
            ("sharedpref", "FirebasePerfSharedPrefs.xml"),
            ("file", ".com.google.firebase.crashlytics.files.v1"),
            ("file", ".crashlytics.v3"),
            ("database", "google_app_measurement_local.db"),
            ("database", "google_app_measurement.db"),
        }
        for attribute, name, root_tag in (
            ("fullBackupContent", "backup_rules", "full-backup-content"),
            ("dataExtractionRules", "data_extraction_rules", "data-extraction-rules"),
        ):
            self.assertEqual(app.get(guard.ANDROID + attribute), "@xml/" + name)
            rules = ElementTree.parse(source / f"res/xml/{name}.xml").getroot()
            self.assertEqual(rules.tag, root_tag)
            groups = [rules]
            if attribute == "dataExtractionRules":
                self.assertCountEqual([node.tag for node in rules], ["cloud-backup", "device-transfer"])
                groups = list(rules)
            for group in groups:
                with self.subTest(group=group.tag):
                    self.assertTrue(all(node.tag == "exclude" for node in group))
                    self.assertCountEqual(
                        [(node.get("domain"), node.get("path")) for node in group], expected
                    )

    @patch.dict("os.environ", {"ANDROID_HOME": "/sdk"})
    @patch("pathlib.Path.is_file", return_value=True)
    @patch("pathlib.Path.glob")
    @patch("subprocess.run")
    def test_valid_package_and_sdk_commands(self, run, glob, _is_file):
        latest = Path("/sdk/build-tools/36.0.1/aapt2")
        glob.return_value = [latest, Path("/sdk/build-tools/35.0.0/aapt2")]
        run.side_effect = [
            subprocess.CompletedProcess([], 0, stdout=data)
            for data in (COMPILED, TABLE)
        ]
        guard.main()
        analyzer = Path("/sdk/cmdline-tools/latest/bin/apkanalyzer")
        apk = Path("build/app/outputs/flutter-apk/app-debug.apk")
        self.assertEqual(
            [call.args[0] for call in run.call_args_list],
            [
                [analyzer, "manifest", "print", apk],
                [latest, "dump", "resources", "--no-values", apk],
            ],
        )
        for call in run.call_args_list:
            self.assertTrue(call.kwargs["capture_output"])
            self.assertTrue(call.kwargs["check"])

    def test_each_default_must_be_explicit_and_unambiguous(self):
        for flag in FLAGS:
            for replacement in (
                "",
                flag.replace("false", "true"),
                flag.replace("/>", ' android:resource="@bool/override"/>'),
                flag + flag,
                f"<activity>{flag}</activity>",
            ):
                with self.subTest(flag=flag, replacement=replacement):
                    with self.assertRaises(SystemExit):
                        guard.check_manifest(MANIFEST.replace(flag, replacement), TABLE)

    def test_denied_permissions_including_sdk_specific(self):
        for name in (
            "com.google.android.gms.permission.AD_ID",
            "android.permission.ACCESS_ADSERVICES_AD_ID",
            "android.permission.ACCESS_ADSERVICES_ATTRIBUTION",
        ):
            for tag in ("uses-permission", "uses-permission-sdk-23"):
                node = f'<{tag} android:name="{name}"/>'
                with self.subTest(name=name, tag=tag), self.assertRaises(SystemExit):
                    xml = MANIFEST.replace("<application ", node + "<application ")
                    guard.check_manifest(xml, TABLE)

    def test_provider_and_messaging_merge(self):
        provider = "com.google.firebase.provider.FirebaseInitProvider"
        init = f'<provider android:name="{provider}"/>'
        for xml in (
            MANIFEST.replace("</application>", init + "</application>"),
            MANIFEST.replace("MessagingReceiver", "OtherReceiver"),
            MANIFEST.replace("MessagingInitProvider", "OtherInitProvider"),
            MANIFEST.replace("<receiver ", '<receiver android:enabled="false" '),
            MANIFEST.replace("<provider ", '<provider android:enabled="false" '),
        ):
            with self.assertRaises(SystemExit):
                guard.check_manifest(xml, TABLE)

    def test_each_resource_requires_an_exact_string_entry(self):
        for required, other in ((APP_ID, MAPPING_ID), (MAPPING_ID, APP_ID)):
            for data in (
                "",
                required + "_other",
                required.replace("string/", "id/"),
                f'  () "{required}"',
            ):
                with self.assertRaises(SystemExit):
                    guard.check_resources(other + "\n" + data)

    def test_tool_failures_and_invalid_xml_do_not_echo_input(self):
        for error in (
            FileNotFoundError("synthetic"),
            subprocess.CalledProcessError(1, "synthetic", stderr="synthetic"),
        ):
            with patch("subprocess.run", side_effect=error):
                with self.assertRaises(SystemExit) as exc:
                    guard.inspect_apk("apkanalyzer", "manifest", "print")
            self.assertNotIn("synthetic", str(exc.exception))
        with self.assertRaises(SystemExit) as exc:
            guard.check_manifest("<synthetic>", TABLE)
        self.assertNotIn("synthetic", str(exc.exception))


if __name__ == "__main__":
    unittest.main()
