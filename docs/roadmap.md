# Release roadmap

[Project overview](../README.md) · [Phone checklist](phone-test.md) · [Device results](device-results.md)

For product work, see the [prioritized roadmap](product-roadmap.md) and
[agent assignments](workflows.md). Copy the [candidate run sheet](candidate-run.md)
to collect evidence against the release gates below.

**Can friends on different networks finish a watch party without losing
the scene or the conversation?** The next run needs a guest phone on a
second network. Check playback, handover and reconnects from both sides.

Voice join latency is **paused**. [PR #111](https://github.com/ajitpratap0/watch-party/pull/111)
records the last measurements. The two-second release target remains open.

## Next work in priority order

| Priority | Work | Next concrete action | Completion evidence |
|---|---|---|---|
| 1 | Establish guest playback and audible voice | Use an Android phone and an iPhone, one in India and one abroad. Run the [playback, voice and echo checks](phone-test.md). | Per-phone reports, timed controls and recovery, plus listening observations for mute, speech delay and echo. |
| 2 | Keep the guest in sync after a disconnect | While the guest is offline, switch titles and seek while paused. Reconnect the guest and press Play as host. | The new title, position and host match on both phones. Playback resumes from that position and missed chat stays out of the transcript. |
| 3 | Verify recovery from a real player stall | [Background return and manual rejoin passed on the POCO after #122](device-results.md#poco-playback-and-setup-after-122). If startup or a command stalls, use **Retry player** and compare the picture with the room clock. | Native video resumes at the room position. In-room retry keeps the session and unsent input. A restart allows manual rejoin. Record crash evidence if it fails. |
| 4 | Finish signed-device invite and account flows | [POCO links and account switching passed](device-results.md#poco-invite-and-account-checks-after-115). Configure Apple association, repeat on iOS and check push delivery and permission recovery on both platforms. | Intended room opens once in each app state. Notifications reach the correct account and permission recovery works. |
| 5 | Exercise a full private beta room | Run eight-person voice, shared-account seating, host transfer and real chat delivery failures. | Listener hears each speaker once after reconnect, mute and leave remain reliable, and delivery observations match both phones. |
| 6 | Cut a release candidate | Pin the release revision, run the documented gates and repeat device smoke checks against its Worker. | All acceptance gates below have linked evidence on the release revision. |

Keep before-and-after reports for failures reproduced on the same devices.
For drift, inspect sample gaps, ping and correction history together. For
echo, try headphones and assess push-to-talk if speaker playback leaks.
Review the voice provider after measurements identify a transport or audio
limitation. Video bubbles and a provider migration remain outside this milestone.
The app supports guest and Google sign-in. Sign in with Apple is still
unimplemented. Review iOS account requirements before distribution.

## Phase 0 acceptance gates

Use the newest entry in [device results](device-results.md) for the current
measurements. Earlier runs retain their tested builds and limits there.
A solo host measurement cannot close a guest or listening gate.

| Gate | Required result | Evidence still needed |
|---|---|---|
| Playback drift | Ten-minute YouTube run including India and another country. Each guest p95 absolute drift below 250 ms, with adequate sample span and gaps inspected. | Guest reports from the paired run. |
| Controls and handover | Start, pause, seek and resume follow within 1 s. Wi-Fi to mobile playback recovery within 5 s. Deliberate host departure transfers control. | Timed observations on both networks. |
| Voice | Android and iPhone joins under 2 s. Audible recovery within 5 s of network switch. Mute and leave work and speech is intelligible both ways. | Join target remains unmet in completed POCO runs. iPhone, listening and handover checks remain open. |
| Audio routing and echo | Speaker and headphone checks on both platforms, with listener observations and recorded audio routes. | Two-way listening results. |
| Player recovery | A real startup stall recovers with **Retry player** while the room and unsent input survive. | [Simulated stalls](../app/test/party_player_retry_test.dart) cover a stuck player, seek, title change and manual resync. Keep this gate open until a native stall and successful recovery are observed. |

Phase 0 closes when every row has device evidence meeting its target.
Repeat a missed target on the same devices before selecting the next code change.

## Private beta journeys

| Journey | Verified locally | Still to verify or build |
|---|---|---|
| Resume playback | [Three clients](../app/integration_server_test/chat_reconnect_e2e_test.dart) verified host transfer and missed chat during a disconnect. In a [separate local Worker test](../app/integration_server_test/guest_playback_e2e_test.dart), a guest’s simulated player cued the replacement title at 73 seconds, waited for the seek to finish before playing and paused at 91 seconds. [Player tests](../app/test/player_sync_race_test.dart) cover an old title that never reports its position. | Repeat on two phones. Check the picture and both clocks after the first Play, including a title change while the guest is offline. |
| Create and return | Manual retries with the same account and settings recover the original room after a lost response, including after a preferences reload. Parallel retries consume one quota slot. Migration 0007 preserves existing rooms. | Switch networks during creation on a phone. Reopen the app within 15 minutes and verify the restored settings and original code. |
| Invite and join | [POCO checks](device-results.md#poco-invite-and-account-checks-after-115) covered foreground, background and cold starts. [Registration tests](../app/integration_server_test/push_ownership_e2e_test.dart) verify that late cleanup by the previous account preserves a reassigned device. | Verify iOS links and check push delivery on both platforms with the app open, backgrounded and closed. |
| Switch accounts on a shared phone | Google → guest → Google on the POCO kept [recent rooms](../app/test/recent_room_history_test.dart) separate. [Preview tests](../app/test/join_party_account_test.dart) cover a switch before Join. | Repeat on iOS. Check notifications when registration finishes late or cleanup is offline. |
| Fill a room | [Ten clients shared eight seats](../app/integration_server_test/handover_e2e_test.dart). Handover changed control on both devices of each affected account. Leaving on one device preserved the other device's control. A [ninth account](../app/integration_server_test/membership_e2e_test.dart) joined when a seat opened. | Repeat handover and departure on physical devices. Verify voice recovery with eight people. |
| Send chat during a disconnect | [Local socket tests](../app/integration_server_test/chat_reconnect_e2e_test.dart) cover a lost sender echo and messages lost before and after a socket write. When the Worker never received the message, an explicit resend produced one copy on each side. | Cut the network on a phone. Check both transcripts before deciding whether to resend. A missing echo alone does not establish that delivery failed. |
| Watch in another app | The Flutter client and local Worker shared a countdown and guest position. A new episode clears old reports and offsets. Malformed Netflix and Prime Video links fall back to title search. | Open each service on both platforms, check title search and confirm that guests know when to press play. |

## Regression tests to repeat

The [MVP](https://github.com/ajitpratap0/watch-party/pull/16) includes YouTube
sync, companion countdowns, chat, reactions, friend presence, invite links,
push requests and a voice prototype. Check the app and Worker revisions
before testing. The [integration tracker](https://github.com/ajitpratap0/watch-party/issues/13)
records the original merge order.

| Work | Pull request | How to verify |
|---|---|---|
| Room settings and voice limits | [#17](https://github.com/ajitpratap0/watch-party/pull/17) | Join as a guest first, hand over the remote and reconnect. Disabled chat and voice stay disabled. A muted join publishes no audible speech. |
| Invite, friend and playback races | [#18](https://github.com/ajitpratap0/watch-party/pull/18) | Open repeated invites and switch titles while a player read is pending. Only the intended room opens and the newest title plays. |
| Phone diagnostics and slow requests | [#21](https://github.com/ajitpratap0/watch-party/pull/21) | Compare the screen and copied report, including voice-only sessions. Stall a request and confirm the UI recovers without resending it. |
| Reconnects, drafts and presence | [#22](https://github.com/ajitpratap0/watch-party/pull/22) | Drop the host connection, reconnect during the grace period and send the preserved draft. A departed guest cannot invite using stale presence. |

## Release candidate checklist

- [ ] All Phase 0 gates and private beta device journeys have evidence on
  the candidate app and Worker revisions.
- [ ] Guest and Google sign-in work on signed builds. Confirm Android signing
  fingerprints, iOS account requirements and the App Check rollout plan.
- [ ] Android App Links and iOS Universal Links are configured and verified with the approved
  signing fingerprint, app identifier and invite path. Follow
  [invite deployment](deployment.md#invite-links) and test open and closed apps.
  Check the [latest association results](device-results.md) before testing. If
  either list is empty, use the room code while you finish that platform’s setup.
- [ ] FCM and APNs deliver to the intended account. Microphone permission
  denial and recovery work. Save results without credentials or device tokens.
- [ ] Run `npm test` from `server/` on the release revision. The
  [D1 upgrade test](../server/test/migration-upgrade.test.ts) fills a disposable
  database through 0006, applies 0007 and checks existing data, compatibility
  with clients omitting creation keys and key uniqueness per host.
- [ ] Pass app, Worker, end-to-end and native build gates documented in
  [development](development.md). Use the [Flutter guide](../app/README.md) for
  app commands and [architecture](architecture.md) when investigating failures.
- [ ] Confirm the installed app calls the intended Worker, then repeat
  playback, join, leave and invite smoke checks on both platforms.

A release candidate is ready when every box has passing evidence and open
issues no longer contradict the acceptance gates. Keep any remaining scope
explicit in release notes.
