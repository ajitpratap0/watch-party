"""Run on macOS with the Command Line Tools, without signing or a live group."""

import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest


IOS = Path(__file__).resolve().parents[2]
PROJECT = Path("Runner.xcodeproj/project.pbxproj")
GROUP = "group.test.invalid.syncroom"
GROUP_KEY = "com.apple.security.application-groups"


def objects(path):
    return json.loads(subprocess.check_output(
        ["plutil", "-convert", "json", "-o", "-", path / PROJECT]
    ))["objects"]


def target(graph, name):
    value, = (obj for obj in graph.values()
              if obj["isa"] == "PBXNativeTarget" and obj["name"] == name)
    return value


def configurations(graph, value):
    keys = graph[value["buildConfigurationList"]]["buildConfigurations"]
    return {graph[key]["name"]: graph[key]["buildSettings"] for key in keys}


def sources(graph, value):
    return {graph[graph[item]["fileRef"]]["path"]
            for phase in value["buildPhases"] if graph[phase]["isa"] == "PBXSourcesBuildPhase"
            for item in graph[phase]["files"]}


class NetflixShareTest(unittest.TestCase):
    def test_default_runner_is_independent(self):
        graph = objects(IOS)
        runner = target(graph, "Runner")
        self.assertEqual(runner["dependencies"], [])
        self.assertIn("NetflixShareStore.swift", sources(graph, runner))
        for phase in runner["buildPhases"]:
            self.assertNotEqual(str(graph[phase].get("dstSubfolderSpec")), "13")
        for config in configurations(graph, runner).values():
            self.assertNotIn("NETFLIX_SHARE_GROUP", config)
            if "CODE_SIGN_ENTITLEMENTS" in config:
                ent = plistlib.loads((IOS / config["CODE_SIGN_ENTITLEMENTS"]).read_bytes())
                self.assertNotIn(GROUP_KEY, ent)

    def test_explicit_opt_in(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for path in [PROJECT, Path("Runner/Runner.entitlements"), Path("NetflixShare/enable.py"),
                         Path("NetflixShare/Group.entitlements")]:
                (root / path).parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(IOS / path, root / path)
            command = [sys.executable, root / "NetflixShare/enable.py"]
            self.assertNotEqual(subprocess.run(command + ["untrusted;"], capture_output=True).returncode, 0)
            self.assertEqual((root / PROJECT).read_bytes(), (IOS / PROJECT).read_bytes())
            subprocess.run(command + [GROUP], check=True)
            enabled = (root / PROJECT).read_bytes()
            subprocess.run(command + [GROUP], check=True)
            self.assertEqual((root / PROJECT).read_bytes(), enabled)
            self.assertNotEqual(subprocess.run(command + [GROUP + ".other"], capture_output=True).returncode, 0)
            graph = objects(root)
            runner = target(graph, "Runner")
            extension = target(graph, "NetflixShare")
            self.assertEqual(extension["productType"], "com.apple.product-type.app-extension")
            self.assertEqual(sources(graph, extension), {"NetflixShareStore.swift", "ShareViewController.swift", "NetflixShareInput.swift"})
            self.assertEqual(graph[graph[runner["dependencies"][0]]["target"]], extension)
            embed = graph[runner["buildPhases"][0]]
            self.assertEqual(str(embed["dstSubfolderSpec"]), "13")
            self.assertEqual(graph[embed["files"][0]]["fileRef"], extension["productReference"])
            for app in [runner, extension]:
                configs = configurations(graph, app)
                self.assertEqual(set(configs), {"Debug", "Profile", "Release"})
                for name, settings in configs.items():
                    self.assertEqual(settings["NETFLIX_SHARE_GROUP"], GROUP)
                    info = plistlib.loads((IOS / settings["INFOPLIST_FILE"]).read_bytes())
                    self.assertEqual(info["NetflixShareGroup"], "$(NETFLIX_SHARE_GROUP)")
                    ent = plistlib.loads((root / settings["CODE_SIGN_ENTITLEMENTS"]).read_bytes())
                    self.assertEqual(ent.pop(GROUP_KEY), ["$(NETFLIX_SHARE_GROUP)"])
                    expected = {}
                    if app == runner and name == "Release":
                        expected = plistlib.loads((IOS / "Runner/Runner.entitlements").read_bytes())
                    self.assertEqual(ent, expected)
                    if app == extension:
                        self.assertEqual(settings["APPLICATION_EXTENSION_API_ONLY"], "YES")
                        self.assertEqual(info["NSExtension"]["NSExtensionPointIdentifier"], "com.apple.share-services")
                        self.assertEqual(info["NSExtension"]["NSExtensionPrincipalClass"],
                                         "$(PRODUCT_MODULE_NAME).ShareViewController")


if __name__ == "__main__":
    unittest.main()
