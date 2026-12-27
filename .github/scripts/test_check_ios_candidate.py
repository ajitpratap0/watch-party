"""Run with python3 -B .github/scripts/test_check_ios_candidate.py."""

from contextlib import redirect_stderr
import io
from pathlib import Path
import plistlib
import subprocess
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import check_ios_candidate as guard


class CandidateTest(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.app = Path(temp.name) / "Synthetic Candidate.app"
        self.app.mkdir()
        (self.app / "Runner").write_bytes(b"synthetic")
        self.info = {
            "CFBundleExecutable": "Runner",
            "CFBundleIdentifier": "app.watchparty.watchParty",
            "CFBundleSupportedPlatforms": ["iPhoneOS"],
            "UIBackgroundModes": ["fetch", "remote-notification"],
            "FlutterDeepLinkingEnabled": False,
            "GIDClientID": "client.example.org",
            "GIDServerClientID": "server.example.org",
            "CFBundleURLTypes": [{"CFBundleURLSchemes": ["org.example.client"]}],
            "FIREBASE_ANALYTICS_COLLECTION_DEACTIVATED": True,
            "FirebaseAutomaticScreenReportingEnabled": False,
            "GOOGLE_ANALYTICS_IDFV_COLLECTION_ENABLED": False,
            "GOOGLE_ANALYTICS_DEFAULT_ALLOW_AD_PERSONALIZATION_SIGNALS": False,
            "FirebaseCrashlyticsCollectionEnabled": False,
            "firebase_performance_collection_deactivated": True,
        }
        self.ent = {
            "application-identifier": "ABCDE12345.app.watchparty.watchParty",
            "com.apple.developer.team-identifier": "ABCDE12345",
            "com.apple.developer.associated-domains": ["applinks:invite.example.org"],
            "aps-environment": "production",
            "get-task-allow": False,
        }
        mock = patch("subprocess.run")
        self.run_tool = mock.start()
        self.addCleanup(mock.stop)

    def check(self, *, team="ABCDE12345", origin="https://invite.example.org",
              info=None, ent=None, error=None):
        if info is None:
            info = plistlib.dumps(self.info, fmt=plistlib.FMT_BINARY)
        (self.app / "Info.plist").write_bytes(info)
        self.run_tool.side_effect = [
            error or subprocess.CompletedProcess([], 0),
            subprocess.CompletedProcess([], 0, stdout=(
                plistlib.dumps(self.ent) if ent is None else ent
            )),
            subprocess.CompletedProcess([], 0),
        ]
        guard.main(["--app", str(self.app), "--team-id", team, "--invite-origin", origin])

    def test_verifies_signature_before_reading_effective_entitlements(self):
        self.check(origin="https://INVITE.example.org/")
        verify, display, final = self.run_tool.call_args_list
        self.assertEqual(verify, final)
        for call in (verify, display):
            self.assertEqual(call.args[0][0], "/usr/bin/codesign")
            self.assertEqual(Path(call.args[0][-1]), self.app)
            self.assertTrue(call.kwargs["check"])
            self.assertTrue(call.kwargs["capture_output"])
            self.assertGreater(call.kwargs["timeout"], 0)
        for option in ("--verify", "--deep", "--strict", "--test-requirement"):
            self.assertIn(option, verify.args[0])
        self.assertIn("anchor apple generic", " ".join(map(str, verify.args[0])))
        self.assertEqual(display.args[0][1:-1], ["--display", "--entitlements", "-", "--xml"])
        del self.ent["get-task-allow"]
        self.check()

    def test_export_must_remain_stable_during_verification(self):
        info = self.app / "Info.plist"
        info.write_bytes(plistlib.dumps(self.info))

        def replace_after_verify(cmd, **kwargs):
            if "--display" in cmd:
                replacement = self.app / "replacement"
                replacement.write_bytes(info.read_bytes())
                replacement.replace(info)
                return subprocess.CompletedProcess(cmd, 0, stdout=plistlib.dumps(self.ent))
            return subprocess.CompletedProcess(cmd, 0)

        self.run_tool.side_effect = replace_after_verify
        with self.assertRaisesRegex(SystemExit, "changed"):
            guard.main(["--app", str(self.app), "--team-id", "ABCDE12345",
                        "--invite-origin", "https://invite.example.org"])

    def test_entitlements_and_packaged_defaults_must_match(self):
        for mapping in (self.info, self.ent):
            for key, value in list(mapping.items()):
                with self.subTest(key=key):
                    del mapping[key]
                    if key != "get-task-allow":
                        with self.assertRaises(SystemExit):
                            self.check()
                    if isinstance(value, bool):
                        for wrong in (not value, int(value)):
                            mapping[key] = wrong
                            with self.assertRaises(SystemExit):
                                self.check()
                    mapping[key] = value

    def test_rejects_wrong_identity_debug_and_lookalike_configuration(self):
        for key, value in (
            ("application-identifier", "ABCDE12345.app.watchparty.watchParty.other"),
            ("com.apple.developer.team-identifier", "ZZZZZ98765"),
            ("aps-environment", "development"),
            ("com.apple.developer.associated-domains", ["applinks:invite.example.org.evil"]),
            ("com.apple.developer.associated-domains", "applinks:invite.example.org"),
            ("CFBundleIdentifier", "app.watchparty.watchParty.RunnerTests"),
            ("CFBundleSupportedPlatforms", ["iPhoneSimulator"]),
            ("UIBackgroundModes", "remote-notification"),
            ("UIBackgroundModes", ["remote-notification"]),
            ("UIBackgroundModes", ["fetch"]),
            ("GIDClientID", ""),
            ("GIDServerClientID", " "),
            ("CFBundleURLTypes", [{"CFBundleURLSchemes": ["org.example.client.other"]}]),
            ("CFBundleURLTypes", [{"CFBundleURLSchemes": "org.example.client"}]),
        ):
            with self.subTest(key=key), patch.dict(
                self.ent if key in self.ent else self.info, {key: value}
            ), self.assertRaises(SystemExit):
                self.check()

    def test_flutter_debug_payload_is_rejected_even_without_debug_entitlement(self):
        assets = self.app / "Frameworks/App.framework/flutter_assets"
        assets.mkdir(parents=True)
        (assets / "kernel_blob.bin").touch()
        with self.assertRaises(SystemExit):
            self.check()

    def test_invalid_owner_inputs_stop_before_inspection(self):
        for origin in ("http://invite.example.org", "https://user@invite.example.org",
                       "https://invite.example.org/path", "https://invite.example.org?",
                       "https://invite.example.org#fragment", "https://invite.example.org:0",
                       "https://invite.example.org\n", "https://*"):
            with self.subTest(origin=origin), self.assertRaises(SystemExit):
                self.check(origin=origin)
        with self.assertRaises(SystemExit):
            self.check(team="invalid")
        self.app = self.app.rename(self.app.with_suffix(".ipa"))
        with self.assertRaises(SystemExit):
            self.check()
        self.run_tool.assert_not_called()

    def test_failure_does_not_expose_inputs_or_tool_output(self):
        for data in (
            b"", b"<plist><dict>synthetic", plistlib.dumps(["synthetic"]),
            b'<?xml version="1.0"?><plist><date>synthetic</date></plist>',
        ):
            for key in ("info", "ent"):
                with self.assertRaises(SystemExit) as caught:
                    self.check(**{key: data})
                self.assertNotIn("synthetic", str(caught.exception))
        for error in (OSError("synthetic"), subprocess.TimeoutExpired("synthetic", 1),
                      subprocess.CalledProcessError(1, "synthetic", stderr="synthetic")):
            self.run_tool.reset_mock()
            with self.assertRaises(SystemExit) as caught:
                self.check(error=error)
            self.assertNotIn("synthetic", str(caught.exception))
            self.assertEqual(self.run_tool.call_count, 1)

    def test_rejects_ambiguous_arguments_without_echoing_owner_input(self):
        args = [
            "--app", str(self.app), "--team-id", "ABCDE12345",
            "--invite-origin", "https://invite.example.org",
        ]
        for invalid in (
            ["--app", "/private/Other.app", *args],
            ["--team-id", "WRONG12345", *args],
            ["--invite-origin", "https://private.example.org", *args],
            [*args[:-2], "--invite", args[-1]],
            [*args, "--invte-origin", "https://private.example.org"],
        ):
            stderr = io.StringIO()
            with self.subTest(flag=invalid[-2]), redirect_stderr(stderr):
                with self.assertRaises(SystemExit) as caught:
                    guard.main(invalid)
                self.assertNotIn("private", str(caught.exception))
                self.assertEqual(stderr.getvalue(), "")
        self.run_tool.assert_not_called()


if __name__ == "__main__":
    unittest.main()
