"""Synthetic tests only. Never read a developer's Firebase configuration."""

import json
from pathlib import Path
import tempfile
import unittest

from prepare_beta_defines import prepare


class BetaDefinesTest(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.source = Path(scratch.name) / "google-services.json"
        self.output = Path(scratch.name) / "beta-defines.json"
        self.key = "AIza" + "x" * 35
        self.client = {
            "client_info": {
                "mobilesdk_app_id": "1:330479406942:android:ffdd9eb90c5537cbd9c9cf",
                "android_client_info": {"package_name": "app.watchparty.watch_party.beta"},
            },
            "api_key": [{"current_key": self.key}],
        }
        self.config = {
            "project_info": {"project_id": "watch-party-beta-f3678", "project_number": "330479406942"},
            "client": [self.client],
        }

    def write_source(self):
        self.source.write_text(json.dumps(self.config))
        self.source.chmod(0o600)

    def test_private_output_contains_only_flutter_settings(self):
        self.write_source()
        prepare(self.source, self.output)
        self.assertEqual(self.output.stat().st_mode & 0o777, 0o600)
        self.assertEqual(json.loads(self.output.read_text()), {
            "WP_ANDROID_BETA": "true", "WP_BETA_FIREBASE_API_KEY": self.key,
        })
        with self.assertRaises(FileExistsError):
            prepare(self.source, self.output)

    def test_wrong_identity_and_ambiguous_keys_never_write(self):
        info = self.client["client_info"]
        for obj, field, invalid in [
            (self.config["project_info"], "project_id", "another-project"),
            (self.config["project_info"], "project_number", "7"),
            (info, "mobilesdk_app_id", "another-app"),
            (info["android_client_info"], "package_name", "app.watchparty.watch_party"),
            (self.config, "client", [self.client, self.client]),
            (self.client, "api_key", []),
            (self.client, "api_key", self.client["api_key"] * 2),
            (self.client, "api_key", [{"current_key": "bad"}]),
        ]:
            with self.subTest(field=field):
                original = obj[field]
                obj[field] = invalid
                self.write_source()
                with self.assertRaises(ValueError):
                    prepare(self.source, self.output)
                self.assertFalse(self.output.exists())
                obj[field] = original

    def test_rejects_shared_input_and_output_in_checkout(self):
        self.write_source()
        self.source.chmod(0o644)
        with self.assertRaises(ValueError):
            prepare(self.source, self.output)
        self.source.chmod(0o600)
        with self.assertRaises(ValueError):
            prepare(self.source, Path(__file__).resolve().with_name("beta-defines.json"))
        self.assertFalse(self.output.exists())
