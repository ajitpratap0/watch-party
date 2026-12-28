"""Check the isolated Android Worker's deployment boundary without Cloudflare access."""

import json
from pathlib import Path
import re
import unittest


SERVER = Path(__file__).resolve().parents[2] / "server"


class AndroidBetaWorkerTest(unittest.TestCase):
    def test_beta_resources_are_separate(self):
        beta = json.loads((SERVER / "wrangler.beta.json").read_text())
        source = (SERVER / "wrangler.jsonc").read_text()
        production = json.loads(re.sub(r"(?m)^\s*//.*$", "", source))
        self.assertEqual(beta["name"], "watch-party-beta")
        self.assertNotEqual(beta["name"], production["name"])
        self.assertNotIn("routes", beta)
        self.assertNotIn("route", beta)
        self.assertNotIn("env", beta)
        self.assertNotIn("services", beta)
        self.assertEqual(beta["durable_objects"], {
            "bindings": [{"name": "PartyRoom", "class_name": "PartyRoom"}],
        })
        self.assertEqual(beta["migrations"], production["migrations"])
        db, = beta["d1_databases"]
        self.assertEqual(db["binding"], "DB")
        self.assertEqual(db["database_name"], "watch-party-beta")
        self.assertEqual(db["migrations_dir"], "migrations")
        self.assertNotIn(db["database_id"], {
            entry["database_id"] for entry in production["d1_databases"]
        })

    def test_only_staging_identity_and_guest_features(self):
        beta = json.loads((SERVER / "wrangler.beta.json").read_text())
        self.assertEqual(beta["vars"], {
            "FIREBASE_PROJECT_ID": "watch-party-beta-f3678",
            "WP_ANDROID_BETA": "true",
            "ANDROID_BETA_CERT_SHA256": "0c454a366d9047102a72b1479c25342746de272536b3447b731621c3e1ba0bcf",
            "NOTIFY_FRIENDS_ON_START": "false",
        })


if __name__ == "__main__":
    unittest.main()
