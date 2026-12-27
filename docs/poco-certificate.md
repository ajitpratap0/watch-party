# Check the POCO phone-test certificate

**Hold for review.** This manual [workflow](../.github/workflows/poco-certificate.yml) answers one question. Does the historical phone-test keystore contain the public certificate seen on the POCO at the `watchparty-test` key entry?

The reference is SHA-256 of the DER-encoded leaf certificate from the installed app, independently recorded in [Android App Links configuration](../server/wrangler.jsonc). The APK file digest and the public-key digest are different values. Reconfirm the reference if the installed app changes.

## What a run can establish

| Result | Meaning |
| --- | --- |
| `MATCH` | The key entry has the expected certificate. This does not prove the private key can be recovered or used. |
| `MISMATCH` | The alias, entry type or certificate differs. Stop the upgrade. |
| `UNAVAILABLE` | The inputs are missing or unreadable. Stop and review custody privately. |
| Blocked, failed or skipped | No conclusion. Never treat an absent result as approval. |

Every result stops here. There is no signing, build, release, device operation or follow-on job. A future APK would still need independent package, version, signature and file checks. Preserve the installed app and its data.

## Owner decisions before any run

1. Review the exact workflow revision. Protect `main` and require review of workflow changes. Check write access and bypass settings separately. The workflow can check that GitHub reports the branch as protected. It cannot evaluate the strength of every rule.
2. Configure the `poco-certificate` [environment](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/control-deployments) for **protected branches only**, with exactly one named user as a required reviewer. Prevent self-review and administrative bypass. The dispatcher must be a different person. No credentials belong in this environment.
3. Check the repository-level names `ANDROID_TEST_KEYSTORE_B64` and `ANDROID_TEST_KEYSTORE_PASSWORD` and their expected change dates using [metadata only](https://docs.github.com/en/rest/actions/secrets#get-a-repository-secret). Stop on a missing or unexpectedly replaced input. Do not paste, duplicate or rotate them for this check. [Repository secrets are resolved at queue time](https://docs.github.com/en/actions/reference/security/secrets#when-github-actions-reads-secrets). These guards limit this workflow, not other workflows with repository access.
4. After approval, use repository variables `POCO_CERT_REVIEWER_ID` (the independent user’s numeric GitHub ID) and `POCO_CERT_REVIEWED_SHA` (the exact 40-character reviewed tip of main containing the workflow). Leave the SHA unset while on hold. The reviewer should verify the workflow revision and requester before approving each fresh dispatch.

## How the check stops unsafe runs

- The first job checks the canonical repository, protected main, reviewed commit and live environment rules before referencing the environment. It rejects reruns and runner debug mode.
- A separate job requests approval without a deployment object. The final job runs on a fresh GitHub-hosted runner without an environment, so an environment-level override cannot replace the repository inputs.
- Before reading the inputs, the final job repeats the checks and verifies the [run’s approval history](https://docs.github.com/en/rest/actions/workflow-runs#get-the-review-history-for-a-workflow-run) against the environment ID and reviewer. Missing or ambiguous records, rate limits and API failures stop the job. Do not relax checks to work around an unavailable review record.
- Only the last step receives the two inputs. It loads the store in memory and compares the certificate without requesting the private key. No checkout, third-party action, artifact, cache or workflow output is used. The workflow and its status are public. Keep debug logging off.

## Offline review

Run from the repository root with Ruby, Python 3 and JDK 17. The existing CI test discovery includes both new files. No keystore or GitHub access is needed.

```sh
actionlint .github/workflows/*.yml
ruby .github/scripts/check_ci.rb
python3 -B -m unittest discover -s .github/scripts -p 'test_check_*.py'
```

The tests substitute GitHub metadata and use a public JDK certificate with inert bytes in synthetic stores. Only a temporary test copy uses the fixture fingerprint for the success case. These tests cannot verify the historical key or GitHub’s live approval record.
