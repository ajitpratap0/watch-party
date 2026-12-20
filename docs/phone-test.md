# Phase 0 phone test

Use this test to measure playback and audio on real phones. The
[release roadmap](roadmap.md) explains how these results guide the beta.

## Setup

- Use at least two phones, including one in India and one abroad for the
  release check. Include Wi-Fi and mobile data.
- Record the app and Worker revisions. Use matching builds and a Worker
  with voice enabled and migrations through `0007_party_creation_key.sql`
  applied. Check the **Build debug APK** or **Build unsigned iOS app**
  step in the matching CI run. Both use the repository's `API_BASE` variable
  for API calls and shared invites. It defaults to
  `https://watch-party.watchparty-f3678.workers.dev`. A custom host also
  needs platform link association before links can open the installed app.
- On Android, install the `watch-party-debug-apk` artifact. On an iPhone,
  configure the signing team in Xcode and use the signed device command
  below. CI only compiles an unsigned iOS build.
- One person creates a party and shares the 8-character code with the group.
- Open **Sync stats** from the chart icon. If there are prior readings,
  tap **Reset** before measuring the video. Keep the same host for
  the drift run. **Copy report** works even without any drift samples.

### Run on a connected phone

From `app/`, use the same Worker as the other phones. Replace
`DEVICE_ID` with the identifier from `flutter devices`. For a different
deployment, change `worker` before running the command.

```sh
worker=https://watch-party.watchparty-f3678.workers.dev
flutter run -d DEVICE_ID \
  --dart-define="API_BASE=$worker" \
  --dart-define="INVITE_BASE=$worker"
```

Without the API override, the local development build tries to reach the
Android emulator's host at `10.0.2.2`. Check that the shared invite opens
the expected Worker and that a second phone can preview the room.

## 1. Sync (10 minutes)

| Check | Pass |
|---|---|
| Everyone starts within 1 s of the host loading the video | yes/no |
| Check drift at 2 minutes and copy the report at 10 minutes | p95 absolute drift below 250 ms on each guest |
| Others follow the host's pause, seek and resume actions | within 1 s |
| One phone switches Wi-Fi to mobile data mid-video | back in sync within 5 s |
| When the host leaves, the new host can control playback | yes/no |

### Reading the report

Copy from each phone **before** changing titles or transferring the remote.
Changing title or switching between host and guest starts a fresh set of
readings. A reconnect with the same role and title keeps the current set.

The app samples about once a second during steady YouTube playback. The
CSV stores signed local minus room drift in seconds. Negative means behind.
The summary uses absolute drift for median, p95, worst and the share strictly
below 0.25 s. The current reading expires after 2.5 s. A dash on screen or
`unknown` in the report means a value was unavailable. The report's
`p95_under_250_ms` compares the unrounded reading against the target.

Check sample count, elapsed span and longest gap. The most recent 600
samples may cover more than ten minutes. Pauses, buffering, corrections
and network outages can interrupt sampling. Record recovery separately
with a stopwatch. Repeat an interrupted run if too little playback was
measured to judge it. Compare guests individually, including phones in
India and abroad. Companion playback cannot establish YouTube drift.

## 2. Voice (10 minutes)

Tap **Join voice** under the video. Use the mic button to mute and the
red button to leave.

Plan repeated joins around the limit of 30 voice session allocations per
account in a rolling hour, shared across rooms. Once an attempt is reserved,
an upstream failure still counts. If the hourly limit appears, stop and
wait for older attempts to expire. Record it separately from connection
times. Repeatedly tapping **Join voice** cannot free a slot.

| Check | Pass |
|---|---|
| Join time on the Voice line in Sync stats | under 2 s |
| Enable **Join rooms muted** before joining and speak immediately | no audio reaches the other phone until unmuted |
| Audio quality, India to India and India to abroad | clear, no robot voice |
| Mouth-to-ear delay (count "1, 2, 3" together) | feels like a phone call |
| Mute/unmute shows up for others | yes |
| Wi-Fi to mobile data while talking | voice back within 5 s |
| Leave voice while changing networks | no automatic rejoin and no lingering mic indicator |

The voice connection time becomes available after the initial microphone
negotiation finishes and WebRTC confirms connectivity. Also ask the other
person when speech becomes audible. Record both observations. Copy a
report while the failure is visible if voice never connects.

For a slow connection, copy the Voice line with its five elapsed times.
**Setup** includes audio routing and ICE configuration. **Mic** covers
peer creation, permission, audio capture and adding the sender. **Offer**
includes gathering candidates and locating the assigned media ID. On the
**legacy** path it also includes waiting for the parallel session request.
**Publish** ends when the answer is applied. On the **combined** path this
stage includes session creation. **Transport** is the remaining wait for
WebRTC connectivity. These times add up to the connection time. Compare
totals on the same phone and network with permission already granted.

If the report shows more detail, use it to locate the delay within a stage.

- **Audio routing** and the **ICE request** run in parallel during setup.
  Compare the two durations to see which finished last. Adding both to
  the total would count overlapping work twice.
- **ICE gathering wait** measures how long the phone waited for candidates
  after setting the local description. A timeout means the 500 ms wait
  expired. The call can still connect. Record that outcome separately
  from a failed connection.
- **Worker quota**, **session**, **ownership** and **tracks** measure the
  steps inside a combined publication request. They cover reserving an
  attempt, allocating a session, checking and recording ownership, and
  publishing the track. The phone also waits for the network and applies
  the answer. Keep the phone's **Publish** value in the total.
- **Answer application** measures the phone applying the remote answer.
  Subtract it and the four Worker readings from **Publish** for each
  join before taking the median. The remainder includes network transit
  and other unmeasured work.
- An older phone build or Worker can omit the detail. Treat missing fields
  as unmeasured. Keep the first join separate when comparing later attempts.

During a network switch, watch the Voice line for **transport reconnecting**.
**Last recovery** measures from the first disconnect or failure detected
by WebRTC until the original or replacement transport connects with
signalling complete. **Last connection** measures the latest join attempt.
Copy the report before another switch or manual retry. A switch that
WebRTC does not detect adds no reading. Time the return of audible speech
separately from the moment you switch networks to check the 5 s target.

## 3. Echo (5 minutes)

With the video playing out loud on speakers (no headphones), one person talks:

| Check | Result |
|---|---|
| Do others hear the video's sound coming back through that person's mic? | none / faint / loud |
| Do others hear their own voice echoed? | none / faint / loud |
| Same test with headphones on | none / faint / loud |

If video sound leaks through the mic, the app needs headphones-recommended or
push-to-talk when video plays out loud.

## 4. Companion invites and room settings

1. Pick Netflix, turn off live chat and voice, then tap **Invite**. Keep
   the creator on the creation screen.
2. On a second phone with Netflix absent from the saved list, open the
   invite. Check that the preview says Netflix and joining is available.
   Join first. The guest should see a waiting message and no remote.
3. Launch a title on the creator's phone. Check that both phones show the
   same title. Have the creator tap **Start 3-2-1**. Each person should
   press play in their own app when the countdown ends.
4. Pass the remote and reconnect. Chat and voice should stay hidden on both
   phones, and emoji reactions should still work.
5. Have the new host paste a YouTube link. Check that the room badge and
   a newly opened invite both show YouTube and the video plays in SyncRoom.

## 5. Private beta checks

- Switch networks while creating a room with voice off. If creation times
  out, restart the app with the same account within 15 minutes. Check that
  the room name, service and modes return without a new request. Tap
  **Invite** and compare the code with the original if another phone
  received the first invite. Repeat with **Start fresh** for a new room.
- Try the invite link and notification with the app open, backgrounded
  and closed. Each tap should open one preview for the intended room.
  Verify that sharing the link and entering the code work without push.
- With the app closed, tap a notification for one room and immediately
  open a link to a second room. Check that the later room stays visible.
  Return home, then tap the first invite again. It should still work.
- On a shared phone, sign out and switch accounts while registration is
  pending. Check which account receives a new invite. Repeat offline and
  after reconnecting. Record any notification for the previous account
  without saving device tokens.
- Fill all eight seats. A second device on one account should share its
  seat. A ninth account should see the full-room message until someone
  leaves on their last device and the ninth viewer tries again.
- With eight people on voice, have one listener mute and switch networks.
  Ask the other seven to speak in turn. Check that the listener hears each
  person once, stays muted and can still leave. Have one speaker leave
  and another reconnect, then check the remaining voices again.
- Disconnect one guest. Have the host send a message while that guest is
  offline. Check that the guest's unsent draft survives and the missed
  message does not appear after reconnect. Send the draft once and
  compare both chat histories. Separately try sending just as the network
  drops. Check both phones before retrying a message with uncertain delivery.
- Report a position and change episodes. Confirm the new episode starts
  without the previous offset or reports. Repeat with a viewer leaving and
  returning, then check both a valid streaming link and a title search.

## Android voice baseline

On 19 December 2026, one Android 13 phone running the [#46 debug
build](https://github.com/ajitpratap0/watch-party/pull/46) joined the same
private room over Wi-Fi before and after the
[Worker update](https://github.com/ajitpratap0/watch-party/commit/29c6f835b3c55f6962bbf96472ad2ad431f5bf63).
The host kept playback paused and microphone permission was already granted.
Each row records one join in milliseconds, in test order.

| Path | Setup | Mic | Offer | Publish | Transport | Connected |
|---|---:|---:|---:|---:|---:|---:|
| Legacy 1 | 1213 | 28 | 1102 | 1020 | 597 | 3960 |
| Legacy 2 | 1095 | 23 | 1239 | 1023 | 679 | 4059 |
| Legacy 3 | 1193 | 39 | 1099 | 1040 | 612 | 3983 |
| Combined 1 | 1249 | 24 | 643 | 1732 | 865 | 4513 |
| Combined 2 | 1180 | 29 | 630 | 1522 | 682 | 4043 |
| Combined 3 | 1141 | 37 | 634 | 1431 | 684 | 3927 |

Both medians missed the two-second target. Legacy took 3.983 s and combined
took 4.043 s. Six attempts on one phone cannot establish a regression or
a speedup. Session allocation moves from **Offer** to **Publish**. The median
of their sum per join was 2.139 s on legacy and 2.152 s on combined.

In a separate muted join, playback advanced from 2:18 to 2:25 while the
phone connected in 4.153 s. Sync stats showed one microphone and zero
unmuted. Android reported no active capture after leaving or cancelling.
These observations cover local state and WebRTC connectivity. Repeat with
a listener to check audible speech, mute and echo, and time recovery on
a network change.

## Android voice retest

Later on 19 December 2026, the [next Worker release](https://github.com/ajitpratap0/watch-party/commit/02b7eb805d273d89f9015fe0dc388561ac2d91ed)
removed profile writes from voice requests. The same Android phone, #46
build and room were used for five more combined joins on Wi-Fi. Playback
was paused and microphone permission was already granted. Times are in ms.

| Join | Setup | Mic | Offer | Publish | Transport | Connected |
|---|---:|---:|---:|---:|---:|---:|
| 1 | 941 | 28 | 653 | 1338 | 666 | 3626 |
| 2 | 1052 | 29 | 620 | 1405 | 978 | 4084 |
| 3 | 934 | 31 | 632 | 1143 | 819 | 3559 |
| 4 | 798 | 42 | 617 | 1321 | 678 | 3456 |
| 5 | 1073 | 92 | 641 | 1144 | 588 | 3538 |

The median was **3.559 s**, 484 ms below the [previous combined
median](#android-voice-baseline). Every join still exceeded two seconds.
The room clock's best ping also fell from 170–176 ms to 145–147 ms.
That reading measures the room connection. It cannot isolate the time
saved by removing database writes.

A separate muted join took 3.606 s while playback advanced from 2:51 to
2:57. The app showed zero unmuted microphones. Android reported no active
capture after leaving or cancelling. Keep the listening checks open.

For the next run, compare setup and publication on the same network and
record the first join separately from later attempts. The medians for
these stages were 941 ms and 1,321 ms respectively. Compute connection
time from each complete attempt before taking the median.

## Matched voice runs

On 19 December 2026, the same Android 13 phone and #46 debug build made
five joins immediately before and five after the [#54 rollout](https://github.com/ajitpratap0/watch-party/commit/bc52f14beb99b719a4431136d4b75f5b02a9fa07).
The host stayed in the same room on Wi-Fi, paused playback and left voice
between attempts. Microphone permission was already granted. Times are in ms.

| Worker | First join | Second | Third | Fourth | Fifth | Median |
|---|---:|---:|---:|---:|---:|---:|
| Before (#50) | 3351 | 3876 | 3889 | 3699 | 3406 | 3699 |
| After (#54) | 4083 | 3266 | 2929 | 3183 | 2784 | 3183 |

All ten connections exceeded two seconds. The median fell by 516 ms,
but the first join after deployment took 732 ms longer than the first join
beforehand. With five observations per version and variable setup times,
these results do not establish that the release reduced latency.

Median setup time fell from 942 to 477 ms. Median publication time fell
from 1,319 to 1,225 ms. The test build only measured the five original
stages. Repeat with the detailed report to determine which setup and
publication steps account for the waits.

In a separate muted join during playback, the connection took 4.066 s.
The video advanced from 3:05 to 3:11 and the app showed zero unmuted
microphones. This short host run cannot establish guest drift or verify
what another listener heard.

## Voice setup and publication

On 19 December 2026 the same Android 13 host ran the [#57 debug build](https://github.com/ajitpratap0/watch-party/pull/57)
on Wi-Fi before and after the [#58 Worker rollout](https://github.com/ajitpratap0/watch-party/commit/111f3bd86f08ba8a6f4bc98af2d9b1d9c732e586).
The host stayed in one room with playback paused, microphone permission
granted and voice disconnected between joins. Times are in ms.

| Worker | First join | Second | Third | Fourth | Fifth | Median |
|---|---:|---:|---:|---:|---:|---:|
| Before (#54) | 3492 | 3177 | 3459 | 3790 | 3589 | 3492 |
| After (#58) | 4049 | 3957 | 2835 | 3330 | 3191 | 3330 |

All ten joins connected and missed the two-second target. The median
fell by 162 ms. The first join took 557 ms longer after the rollout.
These small samples do not establish a speed improvement.

The ICE request finished last in all ten setups. After rollout its
median was 571 ms, compared with 25 ms for parallel audio routing.
Publication took 1,342 ms at the median. The Worker reported these
durations inside each publication.

| Join | Quota | Session | Ownership | Tracks | Worker sum | Phone publish | Remaining |
|---|---:|---:|---:|---:|---:|---:|---:|
| 1 | 239 | 205 | 0 | 344 | 788 | 1342 | 554 |
| 2 | 230 | 201 | 0 | 503 | 934 | 1424 | 490 |
| 3 | 234 | 108 | 0 | 220 | 562 | 1067 | 505 |
| 4 | 229 | 179 | 0 | 453 | 861 | 1402 | 541 |
| 5 | 232 | 137 | 0 | 390 | 759 | 1302 | 543 |

The Worker sum had a median of 788 ms. Subtracting the four durations
from the phone reading for each join left a median of 541 ms. That
remainder includes work outside the measured phases, such as request
handling, transit and applying the answer. Zero means zero reported
whole milliseconds. A storage operation can still have occurred.

A separate mute check connected in 3.541 s with zero unmuted microphones.
A later playback attempt hit the hourly limit. Both checks are excluded
from the comparison. Keep two-way audio and guest playback checks open.

## Voice joins across the #67 rollout

On 19 December 2026 one POCO running Android 13 used the
[same #63 APK](https://github.com/ajitpratap0/watch-party/actions/runs/50504127752)
before and after the [#67 Worker release](https://github.com/ajitpratap0/watch-party/commit/ae1b3aeacb3b2a3c75b6684eb6bc10e3f49b5122).
The host stayed in the same private room on Wi-Fi with playback paused.
Microphone permission was already granted. The host left voice between
attempts. All times are in milliseconds.

| Worker | First join | Second | Third | Fourth | Fifth | Median |
|---|---:|---:|---:|---:|---:|---:|
| Before (#63) | 4530 | 3328 | 3649 | 3206 | 3416 | 3416 |
| After (#67) | 3675 | 3136 | 3239 | 3821 | 3233 | 3239 |

All ten joins connected. None met the two-second target. The median fell
by 177 ms, but the ranges overlapped and each set had only five samples.
These observations cannot establish that the release improved latency.

| Median | Setup | Mic | Offer | Publish | Transport | Gathering wait | Answer application |
|---|---:|---:|---:|---:|---:|---:|---:|
| Before | 572 | 42 | 640 | 1411 | 779 | 502 | 28 |
| After | 843 | 35 | 624 | 1347 | 660 | 501 | 28 |

Each column has its own median. Gathering is part of offer, and applying
the answer is part of publication. The gathering wait reached its 500 ms
limit on every join. Each connection still completed.

Publication was the longest stage in all ten attempts. After rollout the
four Worker phases together took a median of 745 ms. Subtracting those phases
and answer application from each publish reading left a median of 541 ms
for transit and unmeasured work. During setup, the ICE request finished
after audio routing on every join. Compare the request with its Worker
timings when available to narrow down that delay.

This run measures signalling and transport readiness. Speech delay, echo,
guest playback and recovery after a network change still need separate
checks.

## Voice joins across the #71 rollout

On 19 December 2026, a POCO on Android 13 ran the
[same #67 debug APK](https://github.com/ajitpratap0/watch-party/actions/runs/50512091225)
on both sides of the [#71 Worker rollout](https://github.com/ajitpratap0/watch-party/commit/fc6c5e8d4fe71a491b28790813a5f0ad6f6eb65e).
The host stayed on Wi-Fi in a private room with playback paused and microphone
permission granted. After the update to the [#71 APK](https://github.com/ajitpratap0/watch-party/actions/runs/50521201929),
the same host rejoined the room for five separate checks. The host left voice
between attempts. Android released the microphone each time.

| Worker / APK | First join | Second | Third | Fourth | Fifth | Median (ms) |
|---|---:|---:|---:|---:|---:|---:|
| #67 / #67 | 3576 | 3266 | 3173 | 3471 | 2884 | 3266 |
| #71 / #67 | 5060 | 4424 | 5185 | 5331 | 3073 | 5060 |
| #71 / #71 | 4725 | 3372 | 3574 | 3068 | 3046 | 3372 |

All 15 joins succeeded and missed the two-second target. The median on the
unchanged APK rose by 1794 ms. The ranges overlap, and five consecutive
samples per group cannot isolate the effect of a deployment. The final
group changed both the client build and session. Keep it separate.

| Worker / APK | Setup | Mic | Offer | Publish | Transport | ICE request | Worker publish phases | Remaining publish time |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| #67 / #67 | 533 | 46 | 613 | 1309 | 678 | 533 | 805 | 478 |
| #71 / #67 | 1264 | 54 | 623 | 2109 | 656 | 1264 | 644 | 1277 |
| #71 / #71 | 810 | 38 | 626 | 1324 | 623 | 810 | 721 | 518 |

Columns show independent medians in milliseconds. The ICE request runs
alongside audio routing during setup. Every offer reached the 500 ms ICE
gathering limit. For each join, subtract the four measured Worker phases
and answer application from publication to get the remaining time.
That interval includes transit and unmeasured work.

On #71 the app also reports Worker timings inside the ICE request.
Median authentication took 0 ms at the displayed precision, the D1 lookup
took 194 ms and the room call took 47 ms. Subtracting those three readings
per join left a median of 575 ms. Measure client token acquisition next,
then repeat across networks before changing the gathering limit.

These readings cover connection setup. Speech delay, echo, guest playback,
iOS and recovery after switching networks still require separate tests.

## Voice joins across the #76 rollout

On 20 December 2026 (IST), one POCO on Android 13 hosted a private room
over Wi-Fi with YouTube paused. The same [#71 debug APK](https://github.com/ajitpratap0/watch-party/actions/runs/50521201929)
ran before and after the [#76 Worker rollout](https://github.com/ajitpratap0/watch-party/commit/9cb9a5efd0479461eb57fb38b22e73be66a6379d).
The final group used the [#76 APK](https://github.com/ajitpratap0/watch-party/actions/runs/50525333832)
after an in-place update. Its installed SHA-256 matched the CI build.
The host left voice between attempts. We limited each group to three
attempts to leave capacity under the hourly voice quota.

| Worker / APK | Join 1 (ms) | Join 2 (ms) | Join 3 (ms) | Median (ms) |
|---|---:|---:|---:|---:|
| #71 / #71 | 3809 | 3243 | 3416 | 3416 |
| #76 / #71 | 3699 | 2944 | 3389 | 3389 |
| #76 / #76 | 3393 | 3325 | 3048 | 3325 |

All nine joins connected and exceeded the two-second target. On the same
APK, the 27 ms change in medians was small compared with the spread in
each group. These samples cannot establish a deployment effect. The last
three measurements also changed the app build and session.

| Worker / APK | Setup | Mic | Offer | Publish | Transport | ICE request | Worker publish phases | Remaining publish time |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| #71 / #71 | 804 | 25 | 642 | 1305 | 656 | 804 | 828 | 469 |
| #76 / #71 | 528 | 25 | 613 | 1333 | 614 | 528 | 829 | 527 |
| #76 / #76 | 579 | 27 | 611 | 1307 | 625 | 578 | 831 | 461 |

Columns are independent medians in milliseconds. Setup includes concurrent
audio routing and ICE configuration. Every offer reached the 500 ms ICE
gathering limit. Publication was the longest stage on every attempt.
Subtracting the four Worker phases and answer application per join left
a median of 461 ms on the updated app, including transit and client work.

The updated app measured token lookup inside each request. The ICE readings
were 97, 4 and 32 ms. Publication readings were 5, 5 and 4 ms. These times
are already included in the corresponding stages. Measure the full Worker
publication route and repeat across networks before tuning ICE gathering.

Android reported no active microphone after leaving voice. These tests
measure connection setup. Two-way speech, echo, guest playback, network
recovery and iPhone behavior still need separate checks.

## Voice joins across the #81 rollout

On 20 December 2026 (IST), one POCO on Android 13 hosted the same private
room over Wi-Fi, with YouTube paused. The [#76 debug APK](https://github.com/ajitpratap0/watch-party/actions/runs/50525333832)
stayed installed for three consecutive joins on each side of the
[#81 Worker rollout](https://github.com/ajitpratap0/watch-party/commit/57f48ccfb04614eb8199ce16424a49c01e97673d).
The installed digest matched the previous test build. The host left
voice after each attempt and Android reported that capture had stopped.

| Worker / APK | Joins (ms) | Median (ms) | Setup | Mic | Offer | Publish | Transport |
|---|---|---:|---:|---:|---:|---:|---:|
| #76 / #76 | 3697, 3415, 3405 | 3415 | 807 | 68 | 649 | 1217 | 674 |
| #81 / #76 | 3219, 3328, 3036 | 3219 | 832 | 53 | 632 | 1192 | 627 |

All six attempts connected. The median fell by 196 ms on the unchanged
app, but three attempts per group cannot isolate a deployment effect.
Stage columns are independent medians in milliseconds. Only the five
stages within an individual sample add up to its total. All six offers
reached the 500 ms ICE gathering limit.

These timings end when signalling and the WebRTC connection are ready.
They cannot establish speech delay, intelligibility, echo, guest playback
or recovery after a network change.

## Voice joins across the #85 rollout

On 20 December 2026 (IST), a POCO running Android 13 hosted the same
private room over Wi-Fi with YouTube paused. The first six joins used the
[#81 debug APK](https://github.com/ajitpratap0/watch-party/actions/runs/50586940067).
The [#85 deployment](https://github.com/ajitpratap0/watch-party/commit/1aadd6eed945fb4368d045f10163867f0f37642a)
republished unchanged Worker source. The last three joins used the
[#85 debug APK](https://github.com/ajitpratap0/watch-party/actions/runs/50589836332).
Both installed APKs matched the tested builds by SHA-256.

| Worker / APK | Joins (ms) | Median (ms) | Setup | Mic | Offer | Publish | Transport |
|---|---|---:|---:|---:|---:|---:|---:|
| #81 / #81 | 3152, 3367, 3540 | 3367 | 722 | 33 | 631 | 1315 | 682 |
| #85 / #81 | 3095, 3449, 3540 | 3449 | 793 | 34 | 614 | 1289 | 770 |
| #85 / #85 | 3529, 2867, 3293 | 3293 | 754 | 45 | 601 | 1241 | 707 |

All nine joins connected and all missed the two-second target. Android
reported microphone capture had stopped after each leave. Every offer
reached the 500 ms ICE gathering timeout. Publication was the longest
stage in each join. The two runs on the same APK differed by 82 ms at the
median. Three joins per group cannot establish a deployment or app effect.

| Worker / APK | Publish | Token | Auth | Lookup | Room | Answer | Other |
|---|---:|---:|---:|---:|---:|---:|---:|
| #81 / #81 | 1315 | 4 | 0 | 173 | 838 | 26 | 198 |
| #85 / #81 | 1289 | 4 | 0 | 173 | 856 | 27 | 198 |
| #85 / #85 | 1241 | 4 | 0 | 173 | 842 | 24 | 174 |

Stage and publication columns show independent medians in milliseconds.
For each join, subtract token lookup, Worker authentication, party lookup,
the room call and answer application from publication time to get Other.
The room call already includes quota, session allocation, ownership and
track publication. Only the five main stages of an individual attempt
sum to its reported join time.

On the #85 APK, median room time was 842 ms. Within that call the
individual medians were 227 ms for quota, 153 ms for session allocation,
0 ms for recording ownership and 429 ms for publishing tracks. The app
also spent a median of 754 ms requesting ICE configuration during setup.

These are connection times with one phone. Speech delay, echo, guest
playback and network recovery still need separate tests.

## Voice joins across the #93 rollout

On 20 December 2026 (IST), a POCO on Android 13 hosted one private
YouTube room on Wi-Fi with playback paused. The first six joins used the
[#85 debug APK](https://github.com/ajitpratap0/watch-party/actions/runs/50589836332).
The [#93 deployment](https://github.com/ajitpratap0/watch-party/commit/4d9982315c480583775ae1f53146ce79ab45d878)
republished unchanged Worker source. The last three joins used the
[#93 debug APK](https://github.com/ajitpratap0/watch-party/actions/runs/50599737347).
Both installed APKs matched the CI builds by SHA-256.

| Worker / APK | Joins (ms) | Median (ms) | Setup | Mic | Offer | Publish | Transport |
|---|---|---:|---:|---:|---:|---:|---:|
| #85 / #85 | 3829, 3196, 3335 | 3335 | 802 | 78 | 627 | 1325 | 758 |
| #93 / #85 | 4039, 2887, 3023 | 3023 | 526 | 34 | 638 | 1281 | 660 |
| #93 / #93 | 6437, 3095, 3070 | 3095 | 806 | 52 | 609 | 1040 | 612 |

All nine joins connected. None finished in under two seconds. Each
attempt reached the 500 ms ICE gathering timeout. Android reported
capture inactive after every leave. The five stages sum to the total
for each attempt. Table columns show independent medians in milliseconds.

The first join after installation took 6.437 s. The ICE configuration
request took 3.546 s, including token lookup (91 ms), Worker authentication
(40 ms), party lookup (181 ms) and the room call (39 ms). The other
3.195 s remain unattributed. The next two ICE requests took 806 and
785 ms. ICE configuration is part of Setup. Candidate gathering happens
later during Offer.

The #93 APK median was 72 ms higher than #85 on the same deployment.
Three attempts per group cannot establish an app or deployment effect.
Repeat first joins separately from warm joins and keep all samples.

In separate cancellation checks, Android reported active microphone
capture before each tap on Cancel. On #93, the first inactive readings
came 321 ms and 179 ms after starting the ADB tap. The measurements
include Wi-Fi, command dispatch and polling. Both times the room
returned to zero microphones and offered Join voice again.
A separate functional check then joined and left successfully. It is
excluded from the timing table.

Reopening the same room after the APK update restored the paused
position of 04:05. After a process stop and a manual rejoin, both APKs
still showed 04:05 on two successive checks with the microphone off.
The clock alone did not prove that the video had loaded. On one #93
restart the player stayed blank after a tap and a background round trip.

Loading the test video in the same room restored playback. A 30-sample
host window showed 314 ms p95 absolute drift, zero corrections and a
1.043 s longest sample gap. The host paused at 01:16, sought to 04:04
and rejoined after another process stop. The test video stayed paused at
04:04, resumed through 04:11 and 04:20, then paused again at 04:23.
The cause of the earlier blank player is unresolved. This solo test
leaves speech, guest drift and network handover open.

## POCO retest after #98

On 20 December 2026 (IST), one POCO on Android 13 hosted a private
YouTube room over Wi-Fi with the video paused at 04:23. The first six
timed joins used the [#93 APK](https://github.com/ajitpratap0/watch-party/actions/runs/50599737347).
The [#98 rollout](https://github.com/ajitpratap0/watch-party/commit/0733f0363315e940fd59c05d8e6a7ef0355bae63)
redeployed unchanged Worker source. The last three joins used the
[#98 APK](https://github.com/ajitpratap0/watch-party/actions/runs/50626302977).
Both installed APK hashes matched their release artifacts.

| Worker / APK | Joins (ms) | Median (ms) | Setup | Mic | Offer | Publish | Transport |
|---|---|---:|---:|---:|---:|---:|---:|
| #93 / #93 | 3773, 2996, 3150 | 3150 | 807 | 43 | 615 | 1085 | 600 |
| #98 / #93 | 3686, 3491, 3617 | 3617 | 855 | 37 | 608 | 1350 | 698 |
| #98 / #98 | 3322, 3364, 3501 | 3364 | 799 | 26 | 607 | 1322 | 673 |

All nine joins connected, missed the two-second target and reached the
500 ms ICE gathering timeout. Android reported active capture during
each join and inactive capture after every leave. The #98 APK median was
253 ms lower than #93 on the same deployment and 214 ms higher than the
initial baseline. Even subtracting the full gathering wait from each
#98 attempt leaves a best time of 2.820 s if everything else stays
constant. Measure setup and publication separately before adjusting
timeouts.

The join clock stops when signalling and transport are ready. Each
attempt’s five stages sum to its total. The table reports independent
medians in milliseconds. The samples are too small to attribute the
difference to either rollout. Two-way speech, echo, guest drift and
Wi-Fi to mobile handover still need separate tests.

### Cancelling a pending connection

In separate checks, screenshots confirmed that Cancel was available
while connecting and Android AppOps reported capture active. The first
inactive readings came 241 ms after starting the cancel tap on #93
and 183 ms and 199 ms on #98. These intervals include command dispatch,
Wi-Fi and polling. Each check returned to zero microphones with Join
voice available and capture still off at the follow-up reading.
A separate functional rejoin on #98 took 2.818 s and released capture
on leave. It is outside the three matched groups.

### Separating a WebView crash from playback recovery

Between the first and second groups, the #93 app closed during a
diagnostic request for WebView debugging metadata. Android reported a
native SIGTRAP in the app process. The first five frames were in
`libwebviewchromium.so` from Android System WebView 160.0.8195.35. The
isolated renderer exited later during cleanup. The microphone was off.
The trace lacked function names for the WebView frames, so the exact
cause remains open.

The diagnostic request was outside the normal app flow. The two
releases used the same Android configuration and player dependencies.
The app rejoined at 04:23. The process restart between trial groups
also limits comparisons of first joins.

For a repeat check, record the app revision, WebView version, process
exit reason and microphone status. Use normal playback controls and
Android Back. Verify that the actual player can play and pause at the
restored position. The room clock and accessibility labels alone can
mislead when the native player is blank or covering the room.

### Playback on the updated app

In both builds, an upward swipe put the video in fullscreen. The video
covered the other controls, yet Android accessibility still listed
Join voice. Android Back restored the inline player at 04:23 without
changing the process or activating the microphone. The [accessibility
follow-up](https://github.com/ajitpratap0/watch-party/pull/102) addresses
this separately.

On #98, the host played from 04:23, paused at 05:02 and dragged the
timeline to 06:15. The native player and room clock agreed. After a
force stop and manual rejoin, the room was still paused at 06:15.
Playback advanced to 06:26. A background round trip paused the room
at 06:28. Manual resume worked and the player and room both paused
at 06:42. The microphone stayed off.

Android recorded no additional native crash during normal #98 playback.
No startup stall required Retry player, so native recovery with that
button remains unverified. Do not infer a fix for the earlier crash
from these playback results.

## Repeat the voice test with detailed timings

Use the [#81 Android build](https://github.com/ajitpratap0/watch-party/actions/runs/50586940067)
or a later build with the matching Worker to measure the publication
route. The room call includes quota, session setup, ownership and tracks.
Avoid counting those phases again when adding up the request.
The [#58 results](#voice-setup-and-publication) used an older APK. Its
publication remainder still includes answer application.

1. Keep the same phone, room, network and APK across the comparison.
   Pause playback. Confirm the host is alone before testing microphone
   capture. Budget attempts for both sets and leave spare quota for calls.
2. Copy Sync stats after each connection and before leaving voice.
   Confirm the microphone indicator clears before joining again. Record
   the first join separately. Count denials and connection failures.
3. Check that the five stages add up to each reported connection time.
   Record how many joins beat two seconds and how many reached the ICE
   gathering timeout. Calculate the median from connected attempts.
4. For each combined publication, subtract the publish token lookup,
   Worker authentication, party lookup, room call and answer application
   from publication time. The remainder includes network transit, app work
   and unmeasured server work. Leave missing measurements blank.

## Report back

Use one row per phone and attach its copied report. Reports include sample
timestamps and aggregate microphone counts. They omit the room code, title,
member names and session identifiers.

| Run | App and Worker revisions | Phone and OS | Region and network | Role | Samples / span / largest gap | p95 | Sync recovery | Voice join / recovery | Echo on speaker / headphones |
|---|---|---|---|---|---|---|---|---|---|
| | | | | | | | | | |

Include the checklist results and any failed steps. Keep a missing
measurement open until a real phone supplies it.
