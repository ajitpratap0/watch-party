# Running the Watch Party roadmap

[Product priorities and acceptance tests](product-roadmap.md) · [Release checklist](roadmap.md) · [Device evidence form](candidate-run.md)

Use one coordinator in the project chat and up to three independent agents. The coordinator owns the integration branch, the phone, the queue below and the final decision record. Each worker owns one isolated worktree or one disjoint set of files. The same briefs work in separate sessions opened on this project. A session must return its result to the coordinator before the queue can advance.

## Dispatch order

Read the IDs against the [product roadmap](product-roadmap.md). The following
queue builds on [`ba993c8`](https://github.com/ajitpratap0/watch-party/commit/ba993c842b92a94f121a900c1ab7044ff1c80721)
on 27 December 2026. Check current main and the [open PRs](https://github.com/ajitpratap0/watch-party/pulls)
before assigning work. The coordinator schedules each run. Start with the
[private Android beta](roadmap.md#private-android-beta-entry). Collect
signed iOS and cross-platform results in the next round.

| Priority and owner | Scope and dependencies | Return to the coordinator |
|---|---|---|
| P0 · Diagnostics privacy | Review the [reporting controls](deployment.md#optional-firebase-reporting) and the packaged Android defaults. Run synthetic opt-in, failure and withdrawal cases. | Link the CI package inspection and [device evidence](candidate-run.md#optional-sharing). Keep reports private. Close this gate only after verifying SDK behavior on the signed candidate. |
| P0 · Room privacy | A1, A3 and account changes. Review Profile → Back → room entry while sign-out is pending. Exercise failure, same-user refresh, replacement and return to the original account. | Old sockets, sheets and delayed actions cannot act for a new account. New entry works after failure. Confirm local cues across Home, Friends, Join and Room. Error text omits codes and server details. |
| P0 · Playback | B1–B3 and B5. Review clock calibration and native player retry in parallel with privacy. The coordinator integrates shared room files after the privacy change. | Check paused controls before the first clock sample and moving positions afterwards. Cover late reads, failed commands, handover and title changes. Preserve the 600-sample tests. A genuine stall still needs a phone. |
| P0 · Build and Worker | C1, C2 and D3. Check the current [workflow](../.github/workflows/ci.yml), migration rehearsal, lockfiles and public outputs. Compare the old and replacement app against the candidate Worker. | CI links for the exact revision, signed-build prerequisites, deployment identity and rollback compatibility. Keep production credentials and installable APKs out of public CI. |
| P0 · Invite delivery | C3 and C4 after signed candidates are available. Use consenting recipients and an approved account pair. | Record permission, registration, sender acceptance, observed arrival, visible text and tap destination separately. Cover foreground, background, cold start and account replacement. The POCO lock-screen trial is paused. A drawer entry after unlock cannot verify locked visibility or routing. |
| P1 · First use and capacity | A2, A4, B6 and C5. Start the [first-use study](product-roadmap.md#independent-usability-study) after setup settles. Test the install path only after a channel exists. | Four of five new hosts predict mode and locked settings. Check keyboard and screen-reader use, large text, install fallback and return to the intended room. Verify eight seats, one account on two devices and a ninth join after departure. |
| Owner decisions | D2 and D4 need a room authority and expiry decision. D1 storage work, B4 chat recovery, the next locked-screen notification trial and voice join latency are on hold. | Record current behavior and unresolved risk. Resume each paused item only on an explicit decision. No test result waives a missing release gate. |

## Merge train

1. **Choose the next change.** Group changes by outcome and rollback boundary. Read all commits and the full diff from the actual merge base. Give each shared file one integration owner.
2. **Check the gate.** From the repository root run `ruby .github/scripts/check_ci.rb` with Ruby, Bash and jq available. Run `python3 -B -m unittest discover -s .github/scripts -p 'test_*.py'` for the candidate checks. The Runner project checks need macOS. Synthetic fixtures exercise the tools without using signing credentials.
3. **Verify the PR.** Inspect the exact head, test merge revision, check results, unresolved review threads and artifacts. All mandatory jobs must succeed. Only a pull request whose iOS filter returned false may skip the unsigned build. A missing result, cancellation or unexpected skip stops the train.
4. **Integrate in order.** Mark a reviewed draft ready and merge the checked head when authorized. If the base moved, inspect the new combined tree and run the affected checks again. Never override a required review or merge a changed head on an old result.
5. **Verify main.** Link the push run and record the resulting revision. Inspect Android steps and artifact names. A failed main build blocks the next merge. Repair or revert the responsible change through a reviewed PR, then retest.
6. **Hand off the candidate.** Use the [release sequence](roadmap.md#release-decision-and-sequence) and [evidence form](candidate-run.md). A merge alone never signs, deploys or distributes a build.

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
