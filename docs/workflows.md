# Running the Watch Party roadmap

[Product priorities and acceptance tests](product-roadmap.md) · [Release checklist](roadmap.md) · [Device evidence form](candidate-run.md)

Use one coordinator in the project chat and up to three independent agents. The coordinator owns the integration branch, the phone, the queue below and the final decision record. Each worker owns one isolated worktree or one disjoint set of files. The same briefs work in separate sessions opened on this project. A session must return its result to the coordinator before the queue can advance.

## Dispatch order

Read the IDs against the [roadmap](product-roadmap.md). This is a dated handoff, updated 25 December 2026. Refresh GitHub and the local checkout at the start of each round. There is no unattended scheduler.

| Queue | Owner | State at handoff | Next action | Stop or unblock condition |
|---|---|---|---|---|
| A1 | First session | [POCO retest passed after #122](device-results.md#poco-playback-and-setup-after-122) for link correction and invited-room recovery. | Repeat with TalkBack and an approved account pair on the next candidate. | Confirm announcement, retained input and separation after an account change. |
| B1 | Shared session | [#121](https://github.com/ajitpratap0/watch-party/pull/121) merged at `4f69331` | On two phones take the guest offline, replace the title, seek while paused and reconnect. | Compare the guest picture and both clocks before and after the first Play. |
| C1 | Beta readiness | The [candidate form](candidate-run.md) now separates permission recovery, shortcut removal, handoff and manual position checks. | Record a single signed app and Worker pair for each paired session. | Preserve the artifact digest, signer match and Worker version before comparing devices. |
| B2, B3, C2, C4 | Coordinator + beta readiness | Waiting for devices or provisioning | Schedule one paired run after C1. A natural native stall can also be checked on one phone. | Signed iPhone and second network for paired checks. C2 needs authorized signing setup. No real stall leaves B3 open. |
| A2, A3, A4 | First session | [TalkBack on the POCO](device-results.md#poco-preview-privacy-and-forget-after-127) followed keyboard focus from Join to Forget for both same-name shortcuts. | Run the [first-use tasks](product-roadmap.md#independent-usability-study) with independent participants. | Record spoken destination names, incorrect joins and any help needed. |
| B4, B5, B6 | Shared session | [Chat and handoff](../app/integration_server_test/chat_reconnect_e2e_test.dart) and [paired reports](../app/integration_server_test/companion_reports_e2e_test.dart) passed against a local Worker. | Reproduce the [disconnect checks](phone-test.md#5-private-beta-journeys) on phones. Transfer control while one guest device is offline, then change the title from that device. | Compare all three screens and transcripts. Two phones can cover the report refresh. Capacity still needs eight participants. |
| C3, C5 | Beta readiness | [POCO after #128](device-results.md#poco-notification-privacy-after-128) confirmed permission, registration, generic simulated banners and preview routing. Production lacked the sender binding at deployment. | After provisioning, test arrival, visible lock-screen text and taps with the app open, backgrounded and closed. Check the first permission request on a clean test install. | Record permission, registration, Worker acceptance and observed delivery separately. C5 waits for an approved install destination. |
| D1, D2, D4 | Trust and lifecycle | [Invite visibility](architecture.md#who-can-see-a-room) is documented. Account retention, room access and expiry remain open. | [Both Android builds](device-results.md#poco-preview-privacy-and-forget-after-127) passed on the updated Worker. Check visible invite text separately from delivery and review room access. | Design approval before changes to identity, room access, retention or expiry. |
| D3 | Coordinator | [#119](https://github.com/ajitpratap0/watch-party/pull/119) and [#116](https://github.com/ajitpratap0/watch-party/pull/116) merged before [#124](https://github.com/ajitpratap0/watch-party/pull/124). | Retain the signed APK digest and Worker version. Check the next clean install on a separate test device. | Preserve existing user data on the POCO. |

**Suggested next round.** Use two phones to check guest playback after reconnect (B1) and compare historical and refreshed companion reports (B5). For the handoff with two devices on one guest account (B4), add a third client. Run the independent first-use tasks in parallel. Keep related changes in one PR.

## How to start a session

Give the worker the common instructions below followed by one assignment. Fill in the actual base and ID. If another branch already covers that ID, review its exact head first.

> Work in ajitpratap0/watch-party at the coordinator-supplied base SHA. Read project guidance, docs/product-roadmap.md and docs/workflows.md. Take only the assigned ID. Record the branch and files you own. Other people are working here. Preserve their changes. Reproduce the behavior, write the smallest useful failing test, then fix only the agreed behavior. Run focused tests and return the diff and evidence. For research, return observations with provenance. For design, return options, risks and a recommendation for approval. Keep voice latency parked. Do not publish, merge, deploy, operate devices or change credentials from a worker session.

### A · First session

> Own setup, Home, Friends entry points and their tests for the assigned task. Check account changes, a slow response, duplicate taps, accessibility and interrupted navigation. Preserve code hiding and account isolation. For A1, run the two tests below and use the exact device script. For A2, record which mode people expected before pressing a tile. Keep authentication and room protocol changes out of this assignment.

From `app/` after A1 is available, run `flutter test test/create_video_validation_test.dart test/invited_room_history_test.dart`.

**A1 phone retest.** Record the installed build in the [run sheet](candidate-run.md). Use an authorized test account and a unique room name. Leave voice off.

1. Enter `https://youtu.be/short` in YouTube setup. Try Invite and Launch separately. Expect an audible validation announcement with TalkBack enabled, visible correction, preserved input and no room. Confirm a supported link works, then check blank input separately.
2. Choose Netflix, enter a show and a unique name, tap Invite twice quickly and keep the test code private. Dismiss once and go Back before Launch. Check Home and Friends for one matching shortcut.
3. Restart, choose the shortcut and compare the preview with the original code. The show still needs to be shared when the host first enters. Verify no duplicate room is created. Do not send a real invitation.
4. On an approved test account pair only, switch accounts and check that both lists are clear. Record what actually ran. Delete private notes containing codes before sharing results.

### B · Shared session

> For B1 review the existing PR against its actual base. Trace old position timeout, late callback, replacement picture, initial seek and first Play. Separate simulated renderer coverage from observed device behavior. For B4 use the local chat and handover suites to exercise lost echo, server rejection, dropped transport and target departure. Own only party_session.dart, the relevant party_screen.dart controls and related tests for an approved change. B5 owns companion_room.dart and companion tests. Stop before protocol, durable transcript or membership changes.

Start with `app/test/party_player_retry_test.dart`, `app/test/session_reconnect_test.dart` and the applicable files in [integration_server_test](../app/integration_server_test/). Coordinate one local emulator run with the owner of the integration branch.

### C · Beta readiness

> Own release evidence, push/profile UX or signed-device checks according to the ID. For C3 test denial, permission changes outside the app, delayed token responses and account replacement. Inspect push_test.dart, push_account_test.dart and push_ownership_e2e_test.dart before adding cases. Keep real delivery, acceptance and registration distinct. For C1, C2 and C4 return the run sheet with missing prerequisites. Do not provision or sign builds without authorization.

### D · Trust, lifecycle and maintenance

> For D1, D2 or D4 return a short decision memo. Name the user, data, actors, existing behavior, safer default, alternative, migration and rollback risks, and an executable acceptance scenario. For D3, independently compare dependency heads, CI logs, lockfiles and upgrade behavior. Do not combine competing lockfile updates. No destructive action or external policy claim belongs in an exploratory pass.

## Monitor from the coordinator chat

1. **At dispatch**, record the ID, owner, exact SHA, branch, files and next checkpoint. Ask each agent to report when a test first reproduces a failure, when it passes and when blocked. Keep at most three worker assignments active. Use an available slot for independent review.
2. **At each report**, verify the evidence against the same revision. Track local tests, PR CI, physical checks and human observations separately. When a head changes, recalculate the diff and reopen the affected checks. A blocked hardware run does not prevent code review.
3. **At integration**, inspect the complete base-to-head diff. Merge overlapping patches in the coordinator tree only. Exercise combined paths, especially delayed storage and account changes. Run the [documented gates](development.md) for affected components, including local integration when appropriate. One grouped PR per coherent outcome. Include Summary, Test Plan and Breaking Changes.
4. **After publication**, check the exact head and CI until terminal. Inspect failures individually. Record skipped jobs and unresolved reviews. Merge or deploy only when that action is authorized. A merged candidate needs a fresh build and its own evidence.
5. **Close the round** with a dated update here or in the PR. Remove only clean worktrees created for this round after preserving their work. Keep the next unblocked task and any owner decision explicit.

Use GitHub or these read-only commands with the actual PR number in `PR`.

```sh
gh pr list --repo ajitpratap0/watch-party --state open --json number,title,isDraft,headRefOid
gh pr view "$PR" --repo ajitpratap0/watch-party --json baseRefOid,headRefOid,reviewDecision,mergeStateStatus
gh pr checks "$PR" --repo ajitpratap0/watch-party --watch --interval 30
```

**Return format** · ID and owner · base and head · observed failure or question · file scope · test before and after · outstanding device or human check · blocker · next action.

## First run of this workflow

Three agents reviewed entry, shared sessions and beta readiness on `f09cad9`. Two isolated patches covered the two A1 failures. The third agent delivered the run sheet and then reviewed the combined patch. Review exposed a second Invite during a delayed save and a late edit during Launch. Both additional tests failed first. The coordinator integrated the fixes and retested them. The [POCO observations](product-roadmap.md#what-happened-on-the-phone) apply to the original main build only.
