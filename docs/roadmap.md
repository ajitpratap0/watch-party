# SyncRoom release roadmap

**Current milestone — Phase 0, playback and voice on real phones.**
The immediate decision is whether friends can finish a watch session on
different networks without losing sync or interrupting the conversation.
Run the [phone test](phone-test.md) before making that call.

## 1. Establish a reliable baseline

The starting point on `main` is [#16](https://github.com/ajitpratap0/watch-party/pull/16).
It includes YouTube sync, companion countdowns, chat, reactions, friend
presence, invite links, push requests and a voice prototype. Use the
[integration tracker](https://github.com/ajitpratap0/watch-party/issues/13)
for merge order. The local `codex/private-beta-reliability` branch combines
the following work for testing. Check the revision before installing it.

| Work | State | How to verify |
|---|---|---|
| Room settings and voice limits | [Draft #17](https://github.com/ajitpratap0/watch-party/pull/17) | Join as a guest first, hand over the remote and reconnect. Disabled chat and voice stay disabled. A muted join publishes no audible speech. |
| Invite, friend and playback races | [Draft #18](https://github.com/ajitpratap0/watch-party/pull/18) | Open repeated invites and switch titles while a player read is pending. Only the intended room opens and the newest title plays. |
| Reconnects, drafts and presence | `codex/reconnect-reliability` | Drop the host connection, reconnect during the grace period and send the preserved draft. A departed guest cannot invite using stale presence. |
| Phone diagnostics and slow requests | `codex/phase-zero-readiness` | Compare the screen and copied report, including voice-only sessions. Stall a request and confirm the UI recovers without resending it. |

### Evidence needed to complete Phase 0

| Test | Acceptance criteria | Status |
|---|---|---|
| Playback | Ten-minute YouTube session including India and another country. Each guest's p95 absolute drift is below 250 ms. Inspect gaps before interpreting the result. | Awaiting guest reports |
| Controls and network changes | Start, pause, seek and resume follow within 1 s. Playback recovers within 5 s of a Wi-Fi to mobile switch. Deliberate host departure transfers control. | Awaiting timed observations |
| Voice | Android and iPhone join in under 2 s and recover within 5 s of the network switch. Verify mute, leave and intelligible audio in both directions. | Awaiting phone tests |
| Echo and routing | Compare speaker and headphone results on both platforms. Record device, audio route and how much echo each listener hears. | Awaiting listening tests |

If a run misses a target, reproduce it on the same devices and keep
before-and-after reports. For large drift, check sample gaps, ping and
corrections together. For echo, try headphones first and assess push-to-talk
if speaker playback still leaks. Review the voice provider only after the
results identify a transport or audio limitation.

## 2. Finish the private beta journey

| Journey | Verified locally | Still to verify or build |
|---|---|---|
| Create and return | A manual retry from the same screen with unchanged settings recovers the original room after a lost response. Parallel retries consume one quota slot. Migration 0007 preserves existing rooms. | Test a network switch during creation on a phone. Closing the screen or restarting the app loses the retry key. |
| Invite and join | Invite routing tests cover repeated taps. Sign-out attempts to remove device registrations even when a response was lost. | Verify links and push delivery on Android and iOS with the app open, backgrounded and closed. Check account switching when a registration finishes late or cleanup is offline. |
| Stay together | Eight clients joined. A ninth received the full-room state and joined after a seat opened. Extra devices belonging to one member kept the same seat and host role. | Verify voice failure and recovery with eight people. Check chat delivery during network loss separately from draft preservation. |
| Watch in another app | The Flutter client and local Worker shared a countdown and guest position. A new episode clears old reports and offsets. Malformed Netflix and Prime Video links fall back to title search. | Open each service on both platforms, check title search and confirm that guests know when to press play. |

## 3. Prepare a release candidate

- Verify guest and Google sign-in on signed device builds, Android signing
  fingerprints, iOS account requirements and the App Check rollout plan.
- Verify Android and iOS link association, FCM and APNs delivery, microphone
  permission denial and recovery. Record results without storing credentials.
- Exercise migrations against a disposable database. Require the documented
  app, Worker, end-to-end and native build checks on the release revision.
  Confirm the app points to the intended Worker and repeat the phone checks.

Keep camera bubbles and any voice-provider migration separate from this
milestone. Neither is needed to collect the first playback and audio results.
