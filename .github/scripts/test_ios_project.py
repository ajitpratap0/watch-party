"""Check the real Runner target on macOS, without provisioning or signing."""

import json
from pathlib import Path
import plistlib
import subprocess
import sys
import unittest

import check_ios_candidate as guard


IOS = Path(__file__).resolve().parents[2] / "app/ios"


@unittest.skipUnless(sys.platform == "darwin", "Requires Apple's plutil")
class RunnerTest(unittest.TestCase):
    def test_runner_release_requests_push_and_the_invite_host(self):
        project = IOS / "Runner.xcodeproj/project.pbxproj"
        objects = json.loads(subprocess.check_output([
            "plutil", "-convert", "json", "-o", "-", project,
        ]))["objects"]
        runner, = (obj for obj in objects.values()
                   if obj["isa"] == "PBXNativeTarget" and obj["name"] == "Runner")
        configs = objects[runner["buildConfigurationList"]]["buildConfigurations"]
        release, = (objects[key]["buildSettings"] for key in configs
                    if objects[key]["name"] == "Release")
        self.assertEqual(release["PRODUCT_BUNDLE_IDENTIFIER"], guard.BUNDLE)
        self.assertEqual(release.get("CODE_SIGN_ENTITLEMENTS"), "Runner/Runner.entitlements")
        ent = plistlib.loads((IOS / release["CODE_SIGN_ENTITLEMENTS"]).read_bytes())
        self.assertEqual(ent, {
            "aps-environment": "production",
            "com.apple.developer.associated-domains": [
                "applinks:watch-party.watchparty-f3678.workers.dev",
            ],
        })

    def test_background_modes_for_messaging(self):
        info = plistlib.loads((IOS / "Runner/Info.plist").read_bytes())
        self.assertCountEqual(info.get("UIBackgroundModes", []), ["fetch", "remote-notification"])


class DictationPrivacyTest(unittest.TestCase):
    def test_microphone_purpose_covers_the_preview_without_background_capture(self):
        info = plistlib.loads((IOS / "Runner/Info.plist").read_bytes())
        self.assertNotIn("audio", info.get("UIBackgroundModes", []))
        purpose = info["NSMicrophoneUsageDescription"].lower()
        self.assertIn("voice", purpose)
        self.assertIn("draft", purpose)

    @unittest.skipUnless(sys.platform == "darwin", "Requires Apple's plutil")
    def test_audio_input_is_only_part_of_the_app_target(self):
        graph = json.loads(subprocess.check_output([
            "plutil", "-convert", "json", "-o", "-", IOS / "Runner.xcodeproj/project.pbxproj",
        ]))["objects"]
        owners = [
            obj["name"] for obj in graph.values() if obj["isa"] == "PBXNativeTarget"
            for phase in obj["buildPhases"] if graph[phase]["isa"] == "PBXSourcesBuildPhase"
            for item in graph[phase]["files"]
            if graph[graph[item]["fileRef"]]["path"] == "LocalDictation.swift"
        ]
        self.assertEqual(owners, ["Runner"])


if __name__ == "__main__":
    unittest.main()
