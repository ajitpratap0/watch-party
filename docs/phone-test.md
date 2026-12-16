# Spike-week phone test

Goal: decide whether sync and Cloudflare voice are good enough on real phones,
or whether voice moves to LiveKit (see the plan's "Voice and video" section).

## Setup

- Two or more phones, ideally one on Wi-Fi and one on mobile data, and at
  least one person outside India if possible.
- Install the debug APK from the latest CI run on `main` (artifact
  `watch-party-debug-apk`), built against the deployed server.
- For a pre-release test, use builds and a Worker from the same revision
  with the voice session migration applied. Use a voice-enabled Worker for
  the audio checks.
- One person creates a party and shares the 8-letter code; the others join.
- The chart icon in the room header opens **Sync stats**: drift now, median,
  95th percentile and worst, the share within 0.25 s, clock offset and best
  ping, and a **Voice** line with status, join time and who is on mic.
  **Copy report** copies all of it plus a per-second CSV.

## 1. Sync (10 minutes)

| Check | Pass |
|---|---|
| Host loads a video; everyone starts within 1 s | yes/no |
| Drift p95 after 2 minutes of play | under 250 ms |
| Host pauses, seeks, resumes: others follow | within 1 s |
| One phone switches Wi-Fi to mobile data mid-video | back in sync within 5 s |
| Host leaves: someone else becomes host and controls work | yes/no |

## 2. Voice (10 minutes)

Tap **Join voice** in the capsule under the video; then use the mic button to
mute and the red button to leave.

| Check | Pass |
|---|---|
| Join time on the Voice line in Sync stats | under 2 s |
| Enable **Join rooms muted** before joining and speak immediately | no audio reaches the other phone until unmuted |
| Audio quality, India to India and India to abroad | clear, no robot voice |
| Mouth-to-ear delay (count "1, 2, 3" together) | feels like a phone call |
| Mute/unmute shows up for others | yes |
| Wi-Fi to mobile data while talking | voice back within 5 s |
| Leave voice while changing networks | no automatic rejoin and no lingering mic indicator |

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

Paste the copied Sync stats report from each phone (or screenshots), the pass/fail
columns, and the phone models and networks used.
