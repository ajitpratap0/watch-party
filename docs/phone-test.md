# Spike-week phone test

Goal: decide whether sync and Cloudflare voice are good enough on real phones,
or whether voice moves to LiveKit (see the plan's "Voice and video" section).

## Setup

- Two or more phones, ideally one on Wi-Fi and one on mobile data, and at
  least one person outside India if possible.
- Install the debug APK from the latest CI run on `main` (artifact
  `watch-party-debug-apk`), built against the deployed server.
- One person creates a party and shares the 8-letter code; the others join.
- The grey line under the player shows: `drift` (this phone minus the room,
  with p50/p95 over the last minute), `rtt` (round trip to the party server),
  and `voice` status with join time.

## 1. Sync (10 minutes)

| Check | Pass |
|---|---|
| Host loads a video; everyone starts within 1 s | yes/no |
| Drift p95 after 2 minutes of play | under 250 ms |
| Host pauses, seeks, resumes: others follow | within 1 s |
| One phone switches Wi-Fi to mobile data mid-video | back in sync within 5 s |
| Host leaves: someone else becomes host and controls work | yes/no |

## 2. Voice (10 minutes)

Tap the headset icon to join voice; tap again to mute; hold to leave.

| Check | Pass |
|---|---|
| Join time shown in the grey line | under 2 s |
| Audio quality, India to India and India to abroad | clear, no robot voice |
| Mouth-to-ear delay (count "1, 2, 3" together) | feels like a phone call |
| Mute/unmute shows up for others | yes |
| Wi-Fi to mobile data while talking | voice back within 5 s |

## 3. Echo (5 minutes)

With the video playing out loud on speakers (no headphones), one person talks:

| Check | Result |
|---|---|
| Do others hear the video's sound coming back through that person's mic? | none / faint / loud |
| Do others hear their own voice echoed? | none / faint / loud |
| Same test with headphones on | none / faint / loud |

If video sound leaks through the mic, the app needs headphones-recommended or
push-to-talk when video plays out loud.

## Report back

Send the numbers from the grey line (screenshots are fine), the pass/fail
columns, and the phone models and networks used.
