# SyncRoom release roadmap

**Current milestone — Phase 0, playback and voice on real phones.**
The immediate decision is whether friends can finish a watch session on
different networks without losing sync or interrupting the conversation.
Run the [phone test](phone-test.md) before making that call.

## 1. Establish a reliable baseline

The [MVP](https://github.com/ajitpratap0/watch-party/pull/16) includes YouTube
sync, companion countdowns, chat, reactions, friend presence, invite links,
push requests and a voice prototype. Check the app and Worker revisions
before testing and use the [integration tracker](https://github.com/ajitpratap0/watch-party/issues/13)
for merge order.

| Work | Pull request | How to verify |
|---|---|---|
| Room settings and voice limits | [#17](https://github.com/ajitpratap0/watch-party/pull/17) | Join as a guest first, hand over the remote and reconnect. Disabled chat and voice stay disabled. A muted join publishes no audible speech. |
| Invite, friend and playback races | [#18](https://github.com/ajitpratap0/watch-party/pull/18) | Open repeated invites and switch titles while a player read is pending. Only the intended room opens and the newest title plays. |
| Phone diagnostics and slow requests | [#21](https://github.com/ajitpratap0/watch-party/pull/21) | Compare the screen and copied report, including voice-only sessions. Stall a request and confirm the UI recovers without resending it. |
| Reconnects, drafts and presence | [#22](https://github.com/ajitpratap0/watch-party/pull/22) | Drop the host connection, reconnect during the grace period and send the preserved draft. A departed guest cannot invite using stale presence. |

### Evidence needed to complete Phase 0

| Test | Acceptance criteria | Status |
|---|---|---|
| Playback | Ten-minute YouTube session including India and another country. Each guest's p95 absolute drift is below 250 ms. Inspect gaps before interpreting the result. | Awaiting guest reports |
| Controls and network changes | Start, pause, seek and resume follow within 1 s. Playback recovers within 5 s of a Wi-Fi to mobile switch. Deliberate host departure transfers control. | Awaiting timed observations |
| Voice | Android and iPhone join in under 2 s and recover within 5 s of the network switch. Verify mute, leave and intelligible audio in both directions. | [POCO voice tests across the #85 rollout](phone-test.md#voice-joins-across-the-85-rollout) measured medians of 3.367 s before and 3.449 s after redeploying the same Worker source with the #81 APK. The #85 APK took 3.293 s. All nine missed the target. iPhone, recovery and listening checks remain open. |
| Echo and routing | Compare speaker and headphone results on both platforms. Record device, audio route and how much echo each listener hears. | Awaiting listening tests |

If a run misses a target, reproduce it on the same devices and keep
before-and-after reports. For large drift, check sample gaps, ping and
corrections together. For echo, try headphones first and assess push-to-talk
if speaker playback still leaks. Review the voice provider only after the
results identify a transport or audio limitation.

## 2. Finish the private beta journey

| Journey | Verified locally | Still to verify or build |
|---|---|---|
| Create and return | Manual retries with the same account and settings recover the original room after a lost response, including after a preferences reload. Parallel retries consume one quota slot. Migration 0007 preserves existing rooms. | Switch networks during creation on a phone. Reopen the app within 15 minutes and verify the restored settings and original code. |
| Invite and join | Invite routing tests cover repeated taps. Sign-out attempts to remove device registrations even when a response was lost. [The local Worker test](../app/integration_server_test/push_ownership_e2e_test.dart) confirms that late cleanup by the previous account preserves a reassigned device. | Verify links and push delivery on Android and iOS with the app open, backgrounded and closed. Check account switching on a device when registration finishes late or cleanup is offline. |
| Stay together | Eight clients joined. A ninth could enter when a seat opened. Extra devices shared a seat and host role. In a forced disconnect, offline chat sends and missed broadcasts were not replayed. In the [lost-echo test](https://github.com/ajitpratap0/watch-party/pull/66), the host saw the accepted message once. A [second test](https://github.com/ajitpratap0/watch-party/pull/70) dropped a send before it reached the socket. Both users saw the message exactly once after a manual resend. | Verify voice recovery with eight people. Test a real network drop before the server accepts a message. |
| Watch in another app | The Flutter client and local Worker shared a countdown and guest position. A new episode clears old reports and offsets. Malformed Netflix and Prime Video links fall back to title search. | Open each service on both platforms, check title search and confirm that guests know when to press play. |

## 3. Prepare a release candidate

- Verify guest and Google sign-in on signed device builds, Android signing
  fingerprints, iOS account requirements and the App Check rollout plan.
- Verify Android and iOS link association, FCM and APNs delivery, microphone
  permission denial and recovery. Record results without storing credentials.
  At the [#85 rollout](https://github.com/ajitpratap0/watch-party/commit/1aadd6eed945fb4368d045f10163867f0f37642a),
  the Android association list and the iOS app details list were both
  still empty in production. Verify domain association on signed devices.
  Follow the [invite setup](../README.md#invite-links) and verify the
  approved Android signing fingerprint, iOS app identifier and invite
  path. Open an invite on each signed build with the app closed and open.
- Run `npm test` from `server/` on the release revision. The
  [D1 upgrade test](../server/test/migration-upgrade.test.ts) populates a
  disposable database through 0006 and applies 0007. It checks existing
  data, compatibility with clients that omit creation keys, and key
  uniqueness per host.
- Require the documented app, Worker, end-to-end and native build checks.
  Confirm the app points to the intended Worker and repeat the phone checks.

Keep camera bubbles and any voice-provider migration separate from this
milestone. Neither is needed to collect the first playback and audio results.
