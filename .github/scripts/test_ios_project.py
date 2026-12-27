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


if __name__ == "__main__":
    unittest.main()
