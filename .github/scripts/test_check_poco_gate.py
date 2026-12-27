"""Exercise the manual workflow itself with an isolated environment and no network."""

import contextlib
import io
import json
import os
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch


WORKFLOW = Path(__file__).resolve().parents[1] / "workflows/poco-certificate.yml"
SHA = "f" * 40
NAME = "poco-certificate"


class CertificateGate(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # The existing CI guard uses Ruby's YAML parser. Allow the shared gate anchor.
        raw = subprocess.check_output(
            ["ruby", "-ryaml", "-rjson", "-e",
             "puts JSON.generate(YAML.safe_load(File.read(ARGV[0]), aliases: true))",
             str(WORKFLOW)], text=True,
        )
        cls.flow = json.loads(raw)
        cls.jobs = cls.flow["jobs"]
        cls.script = cls.jobs["preflight"]["steps"][0]["run"]

    def setUp(self):
        self.env = dict(
            GITHUB_EVENT_NAME="workflow_dispatch", GITHUB_REPOSITORY="ajitpratap0/watch-party",
            GITHUB_REPOSITORY_ID="1490151297", GITHUB_REF="refs/heads/main",
            GITHUB_REF_PROTECTED="true", GITHUB_SHA=SHA, GITHUB_WORKFLOW_SHA=SHA,
            GITHUB_RUN_ID="77", GITHUB_RUN_ATTEMPT="1", GITHUB_ACTOR_ID="42",
            GITHUB_JOB="certificate", REVIEWED_SHA=SHA, REVIEWER_ID="23",
        )
        self.branch = {"protected": True, "commit": {"sha": SHA}}
        self.rule = dict(type="required_reviewers", prevent_self_review=True,
                         reviewers=[{"type": "User", "reviewer": {"id": 23}}])
        self.policy = dict(protected_branches=True, custom_branch_policies=False)
        self.gate = dict(id=7, name=NAME, protection_rules=[self.rule],
                         deployment_branch_policy=self.policy)
        self.approval = dict(state="approved", user={"id": 23},
                             environments=[{"id": 7, "name": NAME}])
        self.records = [self.approval]
        self.http_status = 200

    def check(self, allowed=False, **inputs):
        inputs = self.env | inputs
        endpoints = {
            "/branches/main": self.branch,
            "/environments/" + NAME: self.gate,
            "/actions/runs/77/approvals": self.records,
        }
        seen = []
        log = io.StringIO()
        with patch.dict(os.environ, inputs, clear=True), \
             patch("http.client.HTTPSConnection") as connection, \
             contextlib.redirect_stdout(log), contextlib.redirect_stderr(log):
            client = connection.return_value
            def reply():
                method, path = client.request.call_args.args[:2]
                self.assertEqual(method, "GET")
                resource = path.removeprefix("/repos/ajitpratap0/watch-party")
                seen.append(resource)
                response = io.BytesIO(json.dumps(endpoints[resource]).encode())
                response.status = self.http_status
                return response
            client.getresponse.side_effect = reply
            try:
                exec(compile(self.script, str(WORKFLOW), "exec"), {})
                passed = True
            except SystemExit as exc:
                self.assertEqual(exc.code, "Certificate check blocked by policy.")
                passed = False
            self.assertEqual(passed, allowed, (inputs["GITHUB_JOB"], seen, log.getvalue()))
            if allowed:
                self.assertEqual(set(seen), set(endpoints) if inputs["GITHUB_JOB"] == "certificate"
                                 else {"/branches/main", "/environments/" + NAME})
                self.assertEqual(connection.call_args.args[0], "api.github.com")
        self.assertEqual(log.getvalue(), "")

    def test_redirect_denied_or_missing_metadata_is_not_approval(self):
        for code in (302, 403, 404, 429, 500):
            self.http_status = code
            for job in ("preflight", "certificate"):
                with self.subTest(code=code, job=job):
                    self.check(GITHUB_JOB=job)

    def test_reviewed_run_passes_both_checks(self):
        self.check(True, GITHUB_JOB="preflight")
        self.check(True)

    def test_wrong_or_unreviewed_context(self):
        for key, bad in dict(
            GITHUB_EVENT_NAME="pull_request", GITHUB_REPOSITORY="fork/watch-party",
            GITHUB_REPOSITORY_ID="1", GITHUB_REF="refs/tags/main", GITHUB_REF_PROTECTED="false",
            GITHUB_SHA="0"*40, GITHUB_WORKFLOW_SHA="1"*40, GITHUB_RUN_ATTEMPT="2",
            GITHUB_JOB="other", REVIEWED_SHA="", REVIEWER_ID="", GITHUB_ACTOR_ID="23",
            RUNNER_DEBUG="1",
        ).items():
            with self.subTest(key=key):
                self.check(**{key: bad})

    def test_branch_advances_or_loses_protection(self):
        self.branch["commit"]["sha"] = "a"*40
        self.check()
        self.branch = {"commit": {"sha": SHA}, "protected": False}
        self.check()

    def test_missing_or_weakened_environment_fails_before_and_after_approval(self):
        for gate in [None, {}, {"message": "SENSITIVE_FIXTURE"}, self.gate | {"protection_rules": []},
                     self.gate | {"deployment_branch_policy": None},
                     self.gate | {"deployment_branch_policy": self.policy | {"protected_branches": False}},
                     self.gate | {"protection_rules": [self.rule | {"prevent_self_review": False}]},
                     self.gate | {"protection_rules": [self.rule | {"reviewers": []}]}]:
            self.gate = gate
            for job in ("preflight", "certificate"):
                with self.subTest(job=job, gate=gate):
                    self.check(GITHUB_JOB=job)

    def test_approval_must_cover_this_environment_and_reviewer(self):
        for records in [[], [self.approval | {"state": "rejected"}],
                        [self.approval | {"user": {"id": 42}}],
                        [self.approval | {"user": {"id": 99}}],
                        [self.approval | {"environments": [{"id": 8, "name": NAME}]}],
                        [self.approval | {"environments": [{"id": 7, "name": "other"}]}],
                        [self.approval, self.approval]]:
            self.records = records
            with self.subTest(records=records):
                self.check()

    def test_dispatch_only_and_secret_step_is_last(self):
        self.assertEqual(set(self.flow), {"name", "on", "permissions", "env", "jobs"})
        self.assertEqual(self.flow["on"], {"workflow_dispatch": {}})
        self.assertEqual(self.flow["permissions"], {})
        self.assertEqual(set(self.jobs), {"preflight", "approval", "certificate"})
        self.assertEqual(self.flow["env"], {
            "REVIEWED_SHA": "${{ vars.POCO_CERT_REVIEWED_SHA }}",
            "REVIEWER_ID": "${{ vars.POCO_CERT_REVIEWER_ID }}",
        })
        pre = self.jobs["preflight"]
        approval = self.jobs["approval"]
        job = self.jobs["certificate"]
        self.assertEqual(approval["needs"], "preflight")
        self.assertEqual(approval["environment"], {"name": NAME, "deployment": False})
        self.assertEqual(approval["steps"], [{"run": "true"}])
        self.assertEqual(job["needs"], "approval")
        # Environment credentials must never shadow the historical repository inputs.
        self.assertNotIn("environment", job)
        self.assertNotIn("environment", pre)
        for name, value in self.jobs.items():
            allowed = {"runs-on", "timeout-minutes", "steps"}
            if name != "preflight":
                allowed.add("needs")
            if name == "approval":
                allowed.add("environment")
            self.assertEqual(set(value), allowed)
            self.assertEqual(value["runs-on"], "ubuntu-24.04")
            for step in value["steps"]:
                self.assertTrue(set(step) <= {"name", "shell", "run", "env"})
        self.assertEqual(len(pre["steps"]), 1)
        self.assertEqual(len(job["steps"]), 3)
        self.assertEqual(pre["steps"][0], job["steps"][0])
        self.assertEqual(pre["steps"][0]["shell"], "python")
        for step in job["steps"][:-1]:
            self.assertNotIn("env", step)
        self.assertEqual([s["shell"] for s in job["steps"][1:]], ["bash", "bash"])
        self.assertEqual(json.dumps(self.flow).count("secrets."), 2)
        last = job["steps"][-1]
        self.assertEqual(last["env"], {
            "STORE_B64": "${{ secrets.ANDROID_TEST_KEYSTORE_B64 }}",
            "STORE_PASSWORD": "${{ secrets.ANDROID_TEST_KEYSTORE_PASSWORD }}",
        })
        self.assertEqual(last["run"].strip(),
                         'exec "$JAVA_HOME_17_X64/bin/java" -XX:-UsePerfData -cp "$RUNNER_TEMP" CertificateCheck 2>/dev/null')


if __name__ == "__main__":
    unittest.main()
