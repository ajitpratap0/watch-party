# Phone QA checklist

[Project overview](../README.md) · [Release roadmap](roadmap.md) · [Device results](device-results.md)

Run this checklist on real phones before marking a release ready. Save one
report per phone and record a measured result or an open item for every check.

| Run | Time | What it establishes |
|---|---|---|
| [Playback](#1-playback-and-recovery) | 10 minutes | Guest drift, controls and recovery |
| [Voice](#2-voice-and-network-recovery) | 10 minutes | Join time, mute, leave and handover |
| [Echo](#3-speakers-and-headphones) | 5 minutes | What another listener actually hears |
| [Companion rooms](#4-companion-invites-and-settings) | One room | Invite metadata, countdown and settings |
| [Beta journeys](#5-private-beta-journeys) | One pass per platform | Creation, invites, capacity and return visits |

## Prepare the run

- [ ] Use at least two phones. The release check includes one in India and
  one abroad, Android and iPhone, Wi-Fi and mobile data.
- [ ] Record app and Worker revisions, phone model, OS, region, network and
  host or guest role. Use matching builds with voice enabled and migrations
  through `0007_party_creation_key.sql` applied.
- [ ] Check the **Build debug APK** or **Build unsigned iOS app** step in the
  matching CI run when it applies.
- [ ] Confirm both phones use the same Worker. Set `API_BASE` and
  `INVITE_BASE` for each build as shown in the
  [connected phone example](#run-a-connected-development-phone).
- [ ] On Android, [build the APK locally](deployment.md#build-an-app-for-phone-testing)
  from the recorded revision and [install it](deployment.md#install-a-test-build).
  Public CI compiles with a temporary debug key and provides no installable
  APK. For a beta build, follow the [private Android preflight](deployment.md#private-android-beta-preflight).
- [ ] On iPhone, configure the signing team in Xcode and use a signed device
  build. CI supplies an unsigned iOS compile check.
- [ ] Verify [invite association](deployment.md#invite-links) for a custom
  host. Open a shared invite and confirm a second phone can preview the room.
- [ ] Create a party and share its eight-character code. Open **Sync stats**
  from the chart icon, then **Reset** before the measured video. Keep the
  same host throughout the drift run.

### Run a connected development phone

Follow [development setup](development.md) and the [Flutter app guide](../app/README.md).
From `app/`, replace `DEVICE_ID` with an entry from `flutter devices` and
set `worker` to the deployment used by the other phones.

```sh
worker=https://watch-party.watchparty-f3678.workers.dev
flutter run -d DEVICE_ID \
  --dart-define="API_BASE=$worker" \
  --dart-define="INVITE_BASE=$worker"
```

Without the API override, a local build tries the Android emulator host at
`10.0.2.2`. For a failed run, [trace the request](architecture.md#where-to-start-debugging) from the phone to the Worker.

## 1. Playback and recovery

| Done | Action | Pass criterion |
|---|---|---|
| ☐ | Load a YouTube video as host | Everyone starts within 1 s |
| ☐ | Inspect drift at 2 minutes, copy each guest report at 10 minutes | p95 absolute drift below 250 ms on each guest |
| ☐ | Pause, seek and resume as host | Others follow each action within 1 s |
| ☐ | Switch one phone from Wi-Fi to mobile data | Playback back in sync within 5 s |
| ☐ | Have the host leave deliberately | New host can control playback |
| ☐ | Enter fullscreen, then return with Android Back | Inline video returns and covered room controls are absent from accessibility navigation |
| ☐ | Background, return, then stop and manually rejoin | Native video plays and pauses at the restored room position |
| ☐ | Rejoin as host several minutes into a paused video. Join and leave voice, then tap the native Play button once. | The room holds its position before the tap. Video advances from that position without jumping to the start or pausing again. |
| ☐ | If a real startup stall occurs, use **Retry player** | Renderer reloads, playback recovers and room, chat draft and voice state survive |
| ☐ | If a seek or **Resync now** gets stuck, close the keyboard and keep the room visible | After 20 seconds, **Retry player** is available. Backgrounding the app restarts the wait on return. Check the picture and both clocks after retrying. |

Keep the stall-recovery item open if the player loads normally. A room clock
or accessibility label alone cannot prove that a blank native player loaded.
Record app revision, WebView version, process exit reason and microphone
status for a crash. Use normal playback controls for the recovery checks.

### Interpret the drift report

Copy reports **before** changing titles or transferring the remote. A title
change or host/guest role change starts fresh readings. A reconnect with the
same title and role preserves the current set. **Copy report** also works
without drift samples.

The app samples about once a second during steady YouTube playback. CSV
drift is signed local minus room time in seconds, with negative values
meaning behind. Median, p95, worst and the share strictly below 0.25 s use
absolute drift. `p95_under_250_ms` checks the unrounded value. The current
reading expires after 2.5 s. A dash or `unknown` means unavailable.

Inspect sample count, elapsed span and longest gap. The newest 600 samples
can span more than ten minutes when pauses, buffering, corrections or outages
interrupt sampling. Time recovery separately with a stopwatch and repeat a
run with too little steady playback to judge. Compare each guest, including
India and abroad. Companion playback cannot establish YouTube drift.

## 2. Voice and network recovery

Tap **Join voice** under the video. Use the microphone button to mute and
the red button to leave. Budget attempts against 30 voice session allocations
per account in a rolling hour, shared across rooms. A reserved attempt still
counts when the upstream request fails. Stop at the hourly limit and wait
for older attempts to expire. Record denials separately from join times.

| Done | Action | Pass criterion |
|---|---|---|
| ☐ | Join and inspect the Voice line in **Sync stats** | Connection under 2 s |
| ☐ | Enable **Join rooms muted**, join and speak immediately | Other phone hears nothing until unmuted |
| ☐ | Talk India to India and India to abroad | Clear speech without robotic audio |
| ☐ | Count “1, 2, 3” together | Mouth-to-ear delay feels like a phone call |
| ☐ | Mute and unmute | Other people see the state change |
| ☐ | Switch Wi-Fi to mobile data while speaking | Audible speech returns within 5 s |
| ☐ | Leave voice during a network change | No automatic rejoin or lingering microphone indicator |
| ☐ | Cancel while connection is pending, then join again | Capture stops, **Join voice** returns and a later join works |

The connection clock finishes after microphone negotiation, signalling and
WebRTC connectivity. Also ask when the other person hears speech and record
both observations. Copy a report while a failed connection is still visible.

On a network switch, watch for **transport reconnecting**. **Last recovery**
runs from the first WebRTC disconnect or failure until the original or
replacement transport connects with signalling complete. **Last connection**
measures the latest join attempt. Copy before another switch or manual retry.
If WebRTC misses the switch, the app records no recovery time. Start a
stopwatch when the network changes and stop when speech returns. Use this
interval to assess the five-second target.

### Locate a slow join

| Stage | Included work |
|---|---|
| Setup | Audio routing and ICE configuration in parallel |
| Mic | Peer creation, permission, capture and adding the sender |
| Offer | Create the offer, set the local description, gather candidates and read the assigned media ID. Older Workers allocate a session in parallel. |
| Publish | Publish the microphone track and apply the answer. Combined publication also creates the session. |
| Transport | Remaining wait for WebRTC connectivity |

The five stages sum to each connection time. Compare complete attempts on
the same phone and network with permission already granted. Keep first joins
separate from later attempts and leave missing fields unmeasured.

- Audio routing and the ICE request overlap. Compare which finished last
  and count setup once in the total.
- **Request to headers** starts after token lookup and ends when the phone
  receives the response headers. It includes the trip to the Worker, time
  inside the Worker and the first part of the return trip. **Response body**
  measures the remaining read before JSON decoding. A fast read can show
  0 ms. A missing value means it wasn't measured.
- Compare these intervals within the ICE request or combined publish call.
  Adding them to the stage or Worker times would count the same work twice.
  Legacy joins report the ICE intervals only.
- **ICE gathering wait** runs after setting the local description. A timeout
  means the 500 ms wait expired. Record whether the call still connected.
- Worker **quota**, **session**, **ownership** and **tracks** cover reservation,
  allocation, ownership and track publication inside the room call. These
  phases are already included in the phone's **Publish** time.
- For each attempt, subtract publish token lookup, Worker authentication,
  party lookup, the room call and answer application from **Publish**. The
  remainder includes transit, client work and unmeasured server work. Older
  reports may expose only the four Worker phases. Their remainder also
  includes any unmeasured request work. See [historical timing details](device-results.md#voice-setup-and-publication).

For a matched comparison, keep phone, room, network and APK fixed across the
Worker change. Pause playback and confirm the host is alone before checking
capture. Copy stats before leaving, confirm the microphone clears, and leave
quota for functional calls. Keep all failures and first joins. Calculate
medians from complete connected attempts and count how many beat two seconds
or reached the gathering timeout.

## 3. Speakers and headphones

Play video through speakers while one person talks, then repeat with
headphones. Have another person record each result.

| Done | What the listener hears | Speaker result | Headphone result |
|---|---|---|---|
| ☐ | Video sound returning through the talker's microphone | None / faint / loud | None / faint / loud |
| ☐ | Their own voice echoed back | None / faint / loud | None / faint / loud |

Record phone and audio route. If video leaks through the microphone, assess
a headphones recommendation or push-to-talk for speaker playback.

## 4. Companion invites and settings

- [ ] Pick Netflix, disable live chat and voice, then tap **Invite**. Keep the
  creator on the creation screen.
- [ ] On a second phone with Netflix absent from saved services, open the
  invite. Preview must say Netflix and permit joining. Join as the guest
  first and check the waiting message with no remote.
- [ ] Launch a title as creator. Confirm both phones show the same title.
  Tap **Start 3-2-1** and press play in each streaming app at countdown end.
- [ ] Pass the remote and reconnect. Chat and voice stay hidden and reactions
  still work.
- [ ] Paste a YouTube link as the new host. The room badge and a fresh invite
  show YouTube and the video plays inside SyncRoom.

## 5. Private beta journeys

| Done | Scenario | Expected result |
|---|---|---|
| ☐ | Change networks during room creation with voice off, then reopen with the same account within 15 minutes | Room name, service and modes restore without a new request. **Invite** recovers the original code. **Start fresh** creates a new room. |
| ☐ | With two free history slots, create two private rooms with the same name and different titles. Rejoin the older one and open Friends. | The distinguishing words follow the rooms after reorder. Each Join and Forget button names its destination. Check focus and speech with TalkBack. |
| ☐ | Choose Forget for one test room. Try Keep first, then confirm Forget and restart. | Keep changes neither list. Forget removes just that shortcut on Home and Friends. The remaining room still opens. The forgotten room can be rejoined by code. |
| ☐ | On a test Worker without a push sender, select an accepted friend and send an invite | The app suggests a link or code, keeps the selection and shows no success message. The link still opens the same room. |
| ☐ | Open links and notifications with the app open, backgrounded and closed | Each tap opens one preview for the intended room. Link sharing and code entry also work without push. |
| ☐ | Start with notifications allowed on a test phone. Check **Profile → Room invites**, turn alerts off in system settings, restart and join by link. Restore the original grant and return to Profile. | Verify Allowed → Not allowed → Allowed. Entry succeeds without a repeat prompt. Check receipt separately with an actual invite. |
| ☐ | Inspect the share sheet for a named test room. Open the link in a browser with one trailing slash. Paste the entire message into **Join with code**. | New messages and link cards omit room and creator names. The browser shows the code. The signed-in preview shows the name, service and modes. Pasting two invites together opens neither room. |
| ☐ | Switch services before a second account opens the same link. Check both the previous and current app before and after joining. | Both previews follow the service switch. Host, members and playback arrive with the joined room. Each app opens the room once. |
| ☐ | With the app closed, tap room A's notification then room B's link | Room B remains visible. After returning home, room A's invite still works. |
| ☐ | Join a room, restart the app, then sign out and use another account on the same phone | The room survives the restart. After switching accounts, its title and code disappear from Home and Friends. A fresh invite opens normally. |
| ☐ | Sign out and switch accounts while device registration is pending, offline and after reconnecting | New invites reach the intended account. Record previous-account delivery without saving device tokens. |
| ☐ | Fill eight seats and join from a second device on one account | That account shares its seat. A ninth account sees the full-room message until a seat opens and it retries. |
| ☐ | With eight people on voice, mute a listener and switch its network | Listener hears each of the other seven once, stays muted and can leave. Recheck after a speaker leaves and another reconnects. |
| ☐ | Disconnect a guest while the host sends chat, then reconnect | Draft survives. Missed broadcasts stay absent. Send the draft once and compare both histories. |
| ☐ | Send chat as the network drops | Compare both phones before manually retrying an uncertain delivery. |
| ☐ | Use two devices for one guest account. Interrupt a send on the first device and keep the other online. Transfer the remote to the guest, then reconnect the first device. | Both guest devices hold the remote. Change the title from the returning device and check all three screens. Compare transcripts before retrying. A missed message should not replay automatically. |
| ☐ | Have both viewers report a companion position. Wait 30 seconds. Disconnect one viewer and update the other viewer’s report. | Check **Older report** and **Before reconnect** on retained reports. Neither label should suggest a live reading. After reconnect, both viewers share their positions again and compare offsets. |
| ☐ | Report a position, change episodes, leave and return | Old offsets and reports clear. Valid streaming links and title search still work. |

## Record the result

Use one row per phone and attach its copied report. Reports include timestamps
and aggregate microphone counts while omitting room codes, titles, member
names and session identifiers. Keep credentials and device tokens out of
saved evidence.

| Run | App / Worker | Phone / OS | Region / network | Role | Samples / span / longest gap | p95 | Playback recovery | Voice join / recovery | Speaker / headphone echo |
|---|---|---|---|---|---|---|---|---|---|
| | | | | | | | | | |

Attach completed checklist items and failed steps to the run in
[device results](device-results.md). Include missing coverage explicitly.
The [roadmap](roadmap.md) defines which open items block the release.
