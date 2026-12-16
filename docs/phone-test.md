# Phase 0 phone test

Use this test to measure playback and audio on real phones. The
[release roadmap](roadmap.md) explains how these results guide the beta.

## Setup

- Use at least two phones, including one in India and one abroad for the
  release check. Include Wi-Fi and mobile data.
- Record the app and Worker revisions. Use matching builds and a Worker
  with the voice session migration applied and voice enabled. For Android,
  check that the CI artifact
  `watch-party-debug-apk` points to the intended Worker before using it.
- One person creates a party and shares the 8-letter code with the group.
- Open **Sync stats** from the chart icon. If there are prior readings,
  tap **Reset** before measuring the video. Keep the same host for
  the drift run. **Copy report** works even without any drift samples.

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

## Report back

Use one row per phone and attach its copied report. Reports include sample
timestamps and aggregate microphone counts. They omit the room code, title,
member names and session identifiers.

| Run | App and Worker revisions | Phone and OS | Region and network | Role | Samples / span / largest gap | p95 | Sync recovery | Voice join / recovery | Echo on speaker / headphones |
|---|---|---|---|---|---|---|---|---|---|
| | | | | | | | | | |

Include the checklist results and any failed steps. Keep a missing
measurement open until a real phone supplies it.
