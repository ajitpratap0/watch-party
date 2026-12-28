"""Run with python3 -B .github/scripts/test_check_beta_apk.py."""

from contextlib import redirect_stderr, redirect_stdout
import hashlib
import io
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import check_beta_apk as guard
from test_check_android_telemetry import (
    APP_ID, BETA_VALUE, COMPILED, FLAGS, LEGACY, MAPPING_ID, MODERN, PRODUCTION_VALUE, TABLE,
)


PACKAGE = "app.watchparty.watch_party"
LAUNCHER = """<intent-filter>
  <action android:name="android.intent.action.MAIN"/>
  <category android:name="android.intent.category.LAUNCHER"/>
</intent-filter>"""
INVITE = """<intent-filter android:autoVerify="true">
  <action android:name="android.intent.action.VIEW"/>
  <category android:name="android.intent.category.DEFAULT"/>
  <category android:name="android.intent.category.BROWSABLE"/>
  <data android:scheme="https"/>
  <data android:host="watch-party.watchparty-f3678.workers.dev"/>
  <data android:pathPrefix="/j/"/>
</intent-filter>"""
ACTIVITY = f"""<activity android:name=".MainActivity" android:exported="true">
  {LAUNCHER}
  {INVITE}
</activity>"""
XML = COMPILED.replace(
    'package="synthetic"', f'package="{PACKAGE}" android:versionCode="42"'
).replace("</application>", ACTIVITY + "</application>")
BETA_PACKAGE = PACKAGE + ".beta"
BETA_HOST = "watch-party-beta.watchparty-f3678.workers.dev"
AUTO_INIT_OFF = '<meta-data android:name="firebase_messaging_auto_init_enabled" android:value="false"/>'
BETA_XML = XML.replace(
    f'package="{PACKAGE}"', f'package="{BETA_PACKAGE}"'
).replace(
    "<application ", '<application android:label="SyncRoom Beta" '
).replace(
    '".MainActivity"', f'"{PACKAGE}.MainActivity"'
).replace("watch-party.watchparty-f3678.workers.dev", BETA_HOST).replace(
    "</application>", AUTO_INIT_OFF + "</application>"
)
BETA_TABLE = TABLE.replace(PRODUCTION_VALUE, BETA_VALUE)
FINGERPRINT = "ab12" * 16
DN = "Signer #1 certificate DN: CN=Synthetic Internal"
DIGEST = f"Signer #1 certificate SHA-256 digest: {FINGERPRINT}"
CERT = f"{DN}\n{DIGEST}\nSigner #1 certificate SHA-1 digest: {'b' * 40}\n"
DATA = b"synthetic fixture only"


class BetaApkTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.apk = self.root / "private fixture.apk"
        self.apk.write_bytes(DATA)
        self.tools = self.root / "build-tools/36.0.1"
        self.analyzer = self.root / "cmdline-tools/latest/bin/apkanalyzer"
        self.analyzer.parent.mkdir(parents=True)
        self.analyzer.touch()
        for version in ("35.0.0", "36.0.1", "37.0.0-rc1"):
            directory = self.root / "build-tools" / version
            directory.mkdir(parents=True)
            for tool in ("aapt2", "apksigner"):
                (directory / tool).touch()
        env = patch.dict("os.environ", {"ANDROID_HOME": str(self.root)}, clear=True)
        env.start()
        self.addCleanup(env.stop)
        self.args = [
            "--apk",
            str(self.apk),
            "--signer-sha256",
            FINGERPRINT,
            "--version-code",
            "42",
            "--previous-version-code",
            "41",
        ]
        self.output = {
            "apksigner": CERT,
            "apkanalyzer": XML,
            "aapt2": TABLE,
            "/res/xml/backup_rules.xml": LEGACY,
            "/res/Ab.xml": MODERN,
        }
        runner = patch("subprocess.run", side_effect=self.run_sdk)
        self.run_mock = runner.start()
        self.addCleanup(runner.stop)

    def run_sdk(self, command, **kwargs):
        self.assertTrue(kwargs["check"])
        self.assertTrue(kwargs["capture_output"])
        self.assertGreater(kwargs["timeout"], 0)
        snapshot = Path(command[-1])
        self.assertNotEqual(snapshot, self.apk)
        self.assertEqual(snapshot.read_bytes(), DATA)
        key = command[-2] if command[1:3] == ["resources", "xml"] else Path(command[0]).name
        output = self.output[key]
        return subprocess.CompletedProcess(command, 0, stdout=output, stderr="private fixture")

    def reject(self, args=None):
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            with self.assertRaises(SystemExit) as exc:
                guard.main(self.args if args is None else args)
        self.assertNotEqual(exc.exception.code, 0)
        self.assertEqual(out.getvalue(), "")
        message = err.getvalue() + str(exc.exception)
        private_values = (
            "private fixture", str(self.root), "Synthetic Internal", FINGERPRINT, self.args[3]
        )
        for private in private_values:
            self.assertNotIn(private, message)

    def test_verified_artifact_and_commands(self):
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            guard.main(self.args)
        self.assertEqual(err.getvalue(), "")
        digest = hashlib.sha256(DATA).hexdigest()
        self.assertEqual(out.getvalue(), f"PASS package={PACKAGE} versionCode=42 sha256={digest}\n")
        commands = [call.args[0] for call in self.run_mock.call_args_list]
        snapshot = commands[0][-1]
        self.assertEqual(
            commands,
            [
                [self.tools / "apksigner", "verify", "--print-certs", snapshot],
                [self.analyzer, "manifest", "print", snapshot],
                [self.tools / "aapt2", "dump", "resources", snapshot],
                [self.analyzer, "resources", "xml", "--file", "/res/xml/backup_rules.xml", snapshot],
                [self.analyzer, "resources", "xml", "--file", "/res/Ab.xml", snapshot],
            ],
        )
        self.assertFalse(Path(snapshot).exists())
        self.assertEqual(self.apk.read_bytes(), DATA)

    def test_first_build_and_colon_separated_fingerprint(self):
        self.args[3] = ":".join(["AB", "12"] * 16)
        self.args[-1] = "0"
        self.output["apkanalyzer"] = XML.replace(
            "<application ",
            '<application android:debuggable="false" android:testOnly="false" ',
        )
        with redirect_stdout(io.StringIO()):
            guard.main(self.args)

    def test_isolated_beta_requires_explicit_selection_and_reports_actual_package(self):
        self.output.update(apkanalyzer=BETA_XML, aapt2=BETA_TABLE)
        self.reject()
        with redirect_stdout(io.StringIO()) as out, redirect_stderr(io.StringIO()) as err:
            guard.main(self.args + ["--isolated-beta"])
        self.assertEqual(err.getvalue(), "")
        digest = hashlib.sha256(DATA).hexdigest()
        self.assertEqual(
            out.getvalue(), f"PASS package={BETA_PACKAGE} versionCode=42 sha256={digest}\n"
        )

    def test_non_web_callback_does_not_override_isolated_invite_route(self):
        callback = (
            '<activity android:name=".Callback"><intent-filter>'
            '<data android:scheme="callback" android:host="other.example"/>'
            '</intent-filter></activity>'
        )
        self.output.update(
            apkanalyzer=BETA_XML.replace("</application>", callback + "</application>"),
            aapt2=BETA_TABLE,
        )
        with redirect_stdout(io.StringIO()):
            guard.main(self.args + ["--isolated-beta"])

    def test_production_rejects_staging_or_ambiguous_firebase_id(self):
        for table in (
            BETA_TABLE, TABLE.replace(PRODUCTION_VALUE, ""),
            TABLE.replace(PRODUCTION_VALUE, PRODUCTION_VALUE + "\n" + BETA_VALUE.replace("()", "(fr)")),
        ):
            with self.subTest(table=table):
                self.output["aapt2"] = table
                self.reject()

    def test_both_channels_reject_extra_cross_channel_web_filters_on_other_activities(self):
        beta_invite = INVITE.replace("watch-party.watchparty-f3678.workers.dev", BETA_HOST)
        for xml, table, extra, flags in (
            (XML, TABLE, beta_invite, []),
            (BETA_XML, BETA_TABLE, INVITE, ["--isolated-beta"]),
        ):
            other = f'<activity android:name=".Other">{extra}</activity>'
            with self.subTest(flags=flags):
                self.output.update(
                    apkanalyzer=xml.replace("</application>", other + "</application>"), aapt2=table
                )
                self.reject(self.args + flags)

    def test_isolated_beta_requires_explicit_disabled_messaging_auto_init(self):
        self.output["aapt2"] = BETA_TABLE
        for replacement in (
            "", AUTO_INIT_OFF.replace("false", "true"), AUTO_INIT_OFF * 2,
            AUTO_INIT_OFF.replace("/>", ' android:resource="@bool/override"/>'),
            f"<activity>{AUTO_INIT_OFF}</activity>",
        ):
            with self.subTest(replacement=replacement):
                self.output["apkanalyzer"] = BETA_XML.replace(AUTO_INIT_OFF, replacement)
                self.reject(self.args + ["--isolated-beta"])

    def test_isolated_beta_requires_matching_identity_and_only_staging_invites(self):
        self.output["aapt2"] = BETA_TABLE
        for xml in (
            XML,
            BETA_XML.replace(BETA_PACKAGE, PACKAGE),
            BETA_XML.replace(BETA_HOST, "watch-party.watchparty-f3678.workers.dev"),
            BETA_XML.replace("</activity>", INVITE + "</activity>"),
            BETA_XML.replace("https", "http"),
            BETA_XML.replace("<activity ", '<activity android:label="Watch Party" '),
            BETA_XML.replace("<intent-filter>", '<intent-filter android:label="Watch Party">'),
            BETA_XML.replace("SyncRoom Beta", "Watch Party"),
            BETA_XML.replace('android:label="SyncRoom Beta"', ""),
            BETA_XML.replace(f"{PACKAGE}.MainActivity", ".MainActivity"),
            BETA_XML.replace(f"{PACKAGE}.MainActivity", f"{BETA_PACKAGE}.MainActivity"),
        ):
            with self.subTest(xml=xml):
                self.output["apkanalyzer"] = xml
                self.reject(self.args + ["--isolated-beta"])

    def test_isolated_beta_requires_one_default_staging_firebase_id(self):
        self.output["apkanalyzer"] = BETA_XML
        for table in (
            TABLE,
            BETA_TABLE.replace(BETA_VALUE, '      () "1:123456789:android:0123456789abcdef"'),
            BETA_TABLE.replace(BETA_VALUE, '      () "private fixture"'),
            BETA_TABLE.replace("()", "(fr)", 1),
            BETA_TABLE.replace(BETA_VALUE, BETA_VALUE + '\n      (fr) "private fixture"'),
            BETA_TABLE + "\n    resource 0x7f010002 string/google_app_id\n" + BETA_VALUE,
        ):
            with self.subTest(table=table):
                self.output["aapt2"] = table
                self.reject(self.args + ["--isolated-beta"])

    def test_invalid_or_ambiguous_input_fails_before_tool_execution(self):
        for index, values in (
            (3, ["", "ab", "g" * 64, FINGERPRINT + ":", ":" + FINGERPRINT, "ab:" * 32]),
            (5, ["0", "-1", "+42", "042", "٤٢", "1.1", "2147483648", "9" * 5000]),
            (7, ["-1", "42", "43", "41 ", "forty", "041"]),
        ):
            for value in values:
                with self.subTest(index=index, value=value):
                    args = self.args.copy()
                    args[index] = value
                    self.reject(args)
        self.reject(self.args[:-2])
        self.reject(self.args + ["--private", "private fixture"])
        self.reject(self.args + ["--previous-version-code", "0"])
        self.reject(self.args + ["--isolated-beta", "--isolated-beta"])
        self.run_mock.assert_not_called()

    def test_phone_test_certificates_cannot_be_approved_for_beta(self):
        # The two public phone-test certificates registered for Android App Links.
        for pin in (
            "59:3C:8B:D4:21:F4:1B:44:6C:96:64:5E:06:C7:2D:E9:53:71:25:B4:EF:68:35:E8:E3:B2:FF:B2:92:74:B2:42",
            "DA:73:FE:98:5D:6C:8B:16:10:D8:84:59:53:E4:72:B2:6A:D0:D6:DD:A4:3E:07:1B:AF:C1:D7:E0:F1:06:8C:1C",
        ):
            digest = pin.replace(":", "").lower()
            self.output["apksigner"] = CERT.replace(FINGERPRINT, digest)
            for fingerprint in (pin, digest):
                with self.subTest(colon_separated=":" in fingerprint):
                    self.args[3] = fingerprint
                    self.reject()
                    self.reject(self.args + ["--isolated-beta"])
        self.run_mock.assert_not_called()

    def test_compiled_activity_and_combined_invite_data(self):
        xml = XML.replace('".MainActivity"', f'"{PACKAGE}.MainActivity"')
        xml = xml.replace(
            '<data android:scheme="https"/>\n  <data android:host=',
            '<data android:scheme="https" android:host=',
        )
        self.output["apkanalyzer"] = xml
        with redirect_stdout(io.StringIO()):
            guard.main(self.args)

    def test_requires_an_enabled_exported_launcher(self):
        restricted = LAUNCHER.replace(
            "</intent-filter>", '<data android:scheme="https"/></intent-filter>'
        )
        for xml in (
            XML.replace(ACTIVITY, ""),
            XML.replace(".MainActivity", ".OtherActivity"),
            XML.replace("<application ", '<application android:enabled="false" '),
            XML.replace("<activity ", '<activity android:enabled="false" '),
            XML.replace(ACTIVITY, ACTIVITY.replace('android:exported="true"', "")),
            XML.replace('android:exported="true"', 'android:exported="false"'),
            XML.replace(LAUNCHER, ""),
            XML.replace("<category ", "</intent-filter><intent-filter><category ", 1),
            XML.replace(LAUNCHER, restricted),
        ):
            with self.subTest(xml=xml):
                self.output["apkanalyzer"] = xml
                self.reject()

    def test_requires_the_verified_invite_route_on_the_same_activity(self):
        for invite in (
            "",
            INVITE.replace('android:autoVerify="true"', ""),
            INVITE.replace("android.intent.action.VIEW", "android.intent.action.SEND"),
            INVITE.replace("BROWSABLE", "OTHER"),
            INVITE.replace("DEFAULT", "OTHER"),
            INVITE.replace("https", "http"),
            INVITE.replace("watch-party.watchparty-f3678.workers.dev", "other.example"),
            INVITE.replace("/j/", "/"),
            INVITE.replace(
                "<data ", '</intent-filter><intent-filter android:autoVerify="true"><data ', 1
            ),
            INVITE.replace("</intent-filter>", '<data android:host="other.example"/></intent-filter>'),
            '</activity><activity android:name=".OtherActivity">' + INVITE,
        ):
            with self.subTest(invite=invite):
                self.output["apkanalyzer"] = XML.replace(INVITE, invite)
                self.reject()

    def test_reject_missing_duplicate_wrong_debug_or_ambiguous_signer(self):
        for report in (
            "",
            DN,
            DIGEST,
            CERT + CERT,
            CERT.replace(FINGERPRINT, "0" * 64),
            CERT.replace("SHA-256", "SHA-1"),
            CERT.replace("certificate SHA", "public key SHA"),
            CERT.replace("Synthetic Internal", "Android Debug, O=Android, C=US"),
            CERT.replace("Synthetic Internal", "dEbUg"),
            CERT.replace("Synthetic Internal", " "),
            CERT + "Signer #1 certificate SHA-256 digest:malformed",
            CERT + CERT.replace("#1", "#2"),
            CERT + DN.replace("#1", "#2"),
            CERT + DIGEST.replace("#1", "(minSdkVersion=33, maxSdkVersion=35)"),
            CERT.replace("Signer #1", "Source Stamp Signer"),
        ):
            with self.subTest(report=report):
                self.output["apksigner"] = report
                self.reject()

    def test_require_registered_package_expected_version_and_non_debug_application(self):
        for xml in (
            "<private fixture>",
            XML.replace(PACKAGE, PACKAGE + ".debug"),
            XML.replace("42", "43"),
            XML.replace('android:versionCode="42"', ""),
            XML.replace(
                "android:versionCode=", 'android:versionCodeMajor="1" android:versionCode='
            ),
            XML.replace("</manifest>", "<application/></manifest>"),
            XML.replace(FLAGS[0], ""),
        ):
            with self.subTest(xml=xml):
                self.output["apkanalyzer"] = xml
                self.reject()
        for flag in ("debuggable", "testOnly"):
            for value in ("true", "1", "@bool/override", ""):
                with self.subTest(flag=flag, value=value):
                    self.output["apkanalyzer"] = XML.replace(
                        "<application ", f'<application android:{flag}="{value}" '
                    )
                    self.reject()

    def test_reject_split_apks_and_bases_requiring_splits(self):
        for attribute in (
            'split="config.en"',
            'split=""',
            'configForSplit="feature"',
            'android:isFeatureSplit="true"',
            'android:isSplitRequired="true"',
            'android:isSplitRequired="@bool/override"',
            'android:requiredSplitTypes="base__abi,base__density"',
            'android:requiredSplitTypes=""',
        ):
            with self.subTest(attribute=attribute):
                self.output["apkanalyzer"] = XML.replace("<manifest ", f"<manifest {attribute} ")
                self.reject()
        for element in ('<uses-split android:name="feature"/>', "<uses-split/>"):
            with self.subTest(element=element):
                self.output["apkanalyzer"] = XML.replace("</manifest>", element + "</manifest>")
                self.reject()
        self.output["apkanalyzer"] = XML.replace(
            "<application ", '<application android:isSplitRequired="true" '
        )
        self.reject()

    def test_accept_standalone_abi_apk_without_required_splits(self):
        self.apk = self.apk.rename(self.root / "app-arm64-v8a-release.apk")
        self.args[1] = str(self.apk)
        self.args[5] = "2042"
        self.output["apkanalyzer"] = XML.replace(
            'android:versionCode="42"',
            'android:versionCode="2042" android:isFeatureSplit="false" '
            'android:isSplitRequired="false" android:splitTypes="base__abi"',
        )
        with redirect_stdout(io.StringIO()) as out:
            guard.main(self.args)
        self.assertIn(f"PASS package={PACKAGE} versionCode=2042 ", out.getvalue())

    def test_require_both_resources(self):
        for table in (APP_ID, MAPPING_ID):
            self.output["aapt2"] = TABLE.replace(table, "")
            self.reject()

    def test_reject_altered_backup_policy_even_when_manifest_ids_match(self):
        for path in ("/res/xml/backup_rules.xml", "/res/Ab.xml"):
            with self.subTest(path=path), patch.dict(self.output, {path: "<private fixture>"}):
                self.reject()

    def test_sdk_failure_does_not_disclose_input_or_diagnostics(self):
        for error in (
            FileNotFoundError("private fixture"),
            subprocess.TimeoutExpired("private fixture", 90),
            subprocess.CalledProcessError(
                1, "private fixture", output=CERT, stderr="private fixture"
            ),
            UnicodeError("private fixture"),
        ):
            self.run_mock.side_effect = error
            self.reject()
        with patch.dict("os.environ", {}, clear=True):
            self.reject()

    def test_invalid_file_fails_before_tool_execution(self):
        empty = self.root / "empty.apk"
        empty.touch()
        symlink = self.root / "alias.apk"
        symlink.symlink_to(self.apk)
        for path in (self.root / "missing.apk", self.root, empty, symlink):
            self.reject(["--apk", str(path), *self.args[2:]])
        self.run_mock.assert_not_called()

    def test_mutation_of_source_or_snapshot_during_inspection_is_rejected(self):
        for target in ("source", "snapshot"):

            def mutate(command, target=target, **kwargs):
                result = self.run_sdk(command, **kwargs)
                # Mutate after the final SDK read, before the identity checks.
                if command[-2] == "/res/Ab.xml":
                    path = self.apk if target == "source" else Path(command[-1])
                    path.chmod(0o600)
                    path.write_bytes(b"changed")
                return result

            with self.subTest(target=target):
                self.apk.write_bytes(DATA)
                self.run_mock.side_effect = mutate
                self.reject()

    def test_source_replacement_during_verification_fails_closed(self):
        def replace_source(command, **kwargs):
            result = self.run_sdk(command, **kwargs)
            if Path(command[0]).name == "apksigner":
                replacement = self.root / "replacement"
                replacement.write_bytes(b"different")
                replacement.replace(self.apk)
            return result

        self.run_mock.side_effect = replace_source
        self.reject()
        self.assertEqual(self.apk.read_bytes(), b"different")
        self.assertFalse(Path(self.run_mock.call_args.args[0][-1]).exists())


if __name__ == "__main__":
    unittest.main()
