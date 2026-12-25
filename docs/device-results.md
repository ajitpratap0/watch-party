# Device test results

[QA checklist](phone-test.md) · [Release roadmap](roadmap.md) · [Project overview](../README.md)

Completed device runs live here. The newest run appears first. Use the
[phone checklist](phone-test.md) for repeatable steps and keep missing
measurements open until a device supplies them.

## POCO notification privacy after #128

On 25 December 2026 UTC, [main at `2c96daa`](https://github.com/ajitpratap0/watch-party/actions/runs/51788054730)
shipped as Worker version `eca19937-c00e-494f-b737-59137ed726eb`.
It served 100% of traffic, health returned 200 and D1 had no pending
migrations. The POCO received the signed Android debug APK in place.
The installed SHA-256 matched the main artifact and the previous build,
`767e4dc53bbd3a4a975441918e8a5cf0bed311e3ca270d66b1a70a2f7828330e`.

| Check | Result |
| --- | --- |
| Permission and registration | Android retained notification permission. Profile showed **Allowed on this phone**. After each of three restarts, the app reported a successful device registration. Only the yes/no result was read. |
| Foreground invite and party start | The Flutter debugger supplied each [Worker message template](../server/test/push.test.ts) to the app's foreground messaging stream with a test-room link. Both banners showed generic text and a Join button. Neither exposed a name, room title, link or code. |
| Routing | Each Join button opened the intended Netflix preview for its own test code. A simulated notification-open event also opened the correct preview. All three stopped before joining. |
| Provider delivery | The production Worker lacked its FCM sender binding at deployment. These checks supplied events inside the app. They did not exercise Firebase transport, Android’s lock screen, background receipt or a cold-start tap. |

The [local client and Worker test](../app/integration_server_test/push_ownership_e2e_test.dart)
also reproduced a sender problem on this revision. Without a sender, an
accepted friend counted as one requested invite. A pending friend still
returned 403. The follow-up tests require a 503 for the accepted friend
when the test Worker has no sender.

## POCO preview privacy and Forget after #127

On 25 December 2026 UTC, [main at `edbd2e5`](https://github.com/ajitpratap0/watch-party/actions/runs/51783196959)
shipped to the production Worker. Version `32cc2ea5-df95-49c8-a1d8-339f3afd043d`
served 100% of traffic. D1 had no pending migrations.

| Surface | Result |
| --- | --- |
| Public page and link card | Before deployment the page contained the test room name, repeated its code in social metadata and allowed 60 seconds of caching. After deployment the browser, Android trailing-slash and manual fallback pages had generic headings and metadata, `no-store` and `no-referrer`. The code was still available for manual entry. The Android intent and browser fallback remained distinct. |
| Signed out | The API returned 401 for a real test room before and after deployment. The malformed public link returned 404 with `no-store` after deployment. |
| Previous app | The installed [#126 main APK](https://github.com/ajitpratap0/watch-party/actions/runs/51778692665) previewed a private Netflix room. The playing title appeared after joining. |
| Upgrade | The POCO retained the previous room shortcut and its code. The installed APK matched the signed main artifact, SHA-256 `767e4dc53bbd3a4a975441918e8a5cf0bed311e3ca270d66b1a70a2f7828330e`. Android verified the invite domain. |
| Signed-in previews | On both APKs the decoded response contained exactly `id`, `title`, `appId`, `chatOn`, `voiceOn` and an empty `hostUserId`. The room name and Netflix service matched. The roster, playing title, position and creation time were absent. |
| Shared link | MIUI hid the message in the chooser. At the Flutter share channel the outgoing fields were a generic subject and a generic message with the correct room link. Neither contained the room name or playing title. The chooser was dismissed without sharing. |
| Keyboard and TalkBack | Tab moved through Join and Forget for River, then Join and Forget for Hill. Enter on Hill opened the correct confirmation. Keep returned focus to the same button. Confirming Forget removed Hill alone. River retained its original code after restart. |
| Touch exploration | With TalkBack active, touch exploration focused the remaining test room’s Forget button. A double tap opened its named confirmation. Focusing Forget and double tapping removed the shortcut. Friends showed the original six rooms. |

The production check used the debug build’s Flutter debugger at the point
where the app decodes a preview. It compared the keys and expected test
values, then resumed the app. The POCO used its existing signed-in account.
A separate unjoined account is covered by the [local integration test](../app/integration_server_test/party_e2e_test.dart).
This run did not send invitations to people or establish push delivery.

TalkBack focus history and UI state supplied the accessibility results.
The [earlier listening check](#poco-talkback-and-forget-after-126) covered a
distinguishing word. No listener assessed the full wording on this build.
TalkBack and touch exploration were returned to their original off state.
The new APK remained installed.

## POCO TalkBack and Forget after #126

On 25 December 2026 UTC, the Android 13 POCO used the
[same installed APK as the #125 run](#poco-room-shortcuts-and-notifications-after-125).
[#126](https://github.com/ajitpratap0/watch-party/pull/126) changed tests and
documentation only. TalkBack 17.2 and touch exploration were active. The
phone started with six saved rooms. Two private test rooms with the same
name filled the remaining slots. Both had voice off.

| Check | What happened |
| --- | --- |
| Distinguish the rooms | Android test gestures moved TalkBack focus to **Forget Hill** by swiping and **Forget River** by touch. Focus history included the room name after each word. A listener confirmed hearing a distinguishing word with Forget. |
| Cancel | A double tap opened the Hill confirmation. **Keep** returned to both shortcuts. |
| Remove one | The River confirmation showed the intended name. A swipe moved focus from Keep to Forget. A double tap removed River. The surviving shortcut dropped its extra word and its code matched Hill before and after restarting the app. |
| Keyboard | Tab moved between the two Join buttons without a corresponding Forget entry in TalkBack focus history. A [widget test](../app/test/recent_room_choices_test.dart) reproduced the missing focus state. It now checks both destinations and activates the second with Enter. |

After the run, TalkBack and touch exploration were off again. Removing the
remaining test shortcut restored the six original entries. The server rooms
still exist. Repeat keyboard traversal on an APK with the focus fix.
Only the distinguishing word was checked by ear.

## POCO room shortcuts and notifications after #125

On 25 December 2026 UTC, the Android 13 POCO upgraded from `042b7db` to
[main at `bd59e63`](https://github.com/ajitpratap0/watch-party/actions/runs/51763680867).
The signed debug APK (1.0.0+1) on the phone matched SHA-256
`df4a3c00d8a16ca71751aa4fb86f48206cb424091c9c135c96e05e681048de3b`.
The signer stayed the same, Android verified the invite domain and the
signed-in account retained all seven shortcuts present during the upgrade.

The POCO used Wi-Fi and Android WebView 161.0.8219.7. The production Worker
remained at `042b7db`, deployment version `2857b355-f647-4ef1-bdd5-d6097fe82d04`,
with all traffic on that version and no pending D1 migrations. The test
used private rooms with voice off.

| Check | Observation |
|---|---|
| Before and after | Before upgrading, Android exposed the room row as clickable and provided a separate Join button. After upgrading, Join and Forget were independently named, clickable buttons for the same room. |
| Two rooms with the same name | Created a second room with a different title. Each button included the distinguishing word for its room. Keep preserved both shortcuts. Joining the older room moved it to the top without swapping the names or destinations. |
| Forget and restart | Forget named the intended room in the confirmation. After restart, Home showed one matching shortcut and Friends retained the correct code. Removing the other test shortcut restored the original six rooms. The first room’s link still opened its preview. Back left both shortcuts absent. |
| Profile and Settings | Profile showed **Allowed on this phone** and explained where to change the setting. Disabled alerts in Android Settings, restarted the app and saw **Not allowed on this phone**. Restored alerts in Settings. The open Profile screen updated automatically and Android confirmed the original grant. |
| Enter with alerts off | The verified link opened one preview for the original test room. Joining showed the correct title with one viewer. No repeat permission prompt appeared. Android still reported notifications disabled. This reproduces the steps that triggered the prompt [on #124](#poco-room-entry-chat-and-notifications-after-124). |
| Manual position | A report ten seconds ahead showed **Older report** at 35 seconds. Adjusting by one second and tapping **Refresh my report** replaced it with a recent report eleven seconds ahead. The room clock stayed paused. |

**Limits.** Direct taps and Android’s accessibility tree verified the controls.
Spoken TalkBack output, a clean installation and a second physical viewer
remain untested in this run. The Android registration timestamp advanced
after the upgrade. The Worker still lacked the FCM delivery credential, so
this run established permission recovery and link entry only.

**Separate local checks.** The [chat test](../app/integration_server_test/chat_reconnect_e2e_test.dart)
dropped a sender echo, kept another device on that account online and
transferred control during the disconnect. The returning device changed the
title on all three clients without replaying the missing message. The
[companion test](../app/integration_server_test/companion_reports_e2e_test.dart)
verified report refresh after reconnect and cleared reports on an episode
change with the same media ID. Both test files passed five consecutive runs
against the local Worker and Auth emulator.

## POCO room entry, chat and notifications after #124

On 25 December 2026 UTC the Android 13 POCO upgraded from `7b65bef` to
[main at `042b7db`](https://github.com/ajitpratap0/watch-party/actions/runs/51758812649).
The installed APK matched the downloaded APK
(`c93074dbd3b5dc180398beb547a905b84e2c8020e4488982482b90c5d154a92c`).
The signing certificate stayed the same and Android verified the invite
domain. The account and all six existing recent rooms survived the upgrade.

The production Worker at the same revision served all traffic on version
`2857b355-f647-4ef1-bdd5-d6097fe82d04`. There were no pending D1
migrations. Health returned OK and a profile request without authentication
returned HTTP 401.

| Check | What happened |
|---|---|
| Same name, two titles | Created two private Netflix rooms with the same name, different titles, chat enabled and voice off. Home and Friends used the same distinguishing words. After the order changed, each route opened the expected preview and joined the correct title. |
| Chat | In a one-person room, sent once from the keyboard and double-tapped Send on another message. Both messages appeared once. The composer cleared after sending. A third, unsent draft survived a trip to the home screen and back. |
| Local removal | Keep left both shortcuts intact. Forget removed the selected shortcut. The other kept its code and dropped the extra word. The change survived restarting the app. Removing the second test shortcut returned the list to its original six rooms. |
| Accessibility | Android exposed destination names on Join. Touching the bookmark opened the intended confirmation, but the accessibility tree had no separate named Forget button. [Regression test](../app/test/recent_room_choices_test.dart). |
| Notifications off | Turned off app notifications in Android Settings. A verified invite link opened the correct preview and room. **Android asked for permission again on entry.** Dismissing the prompt kept the room usable. Restored the original permission in Settings. [Restart regression](../app/test/push_prompt_history_test.dart). |
| Registration and delivery | The single Android registration refreshed after upgrade and after a later cold start. It also refreshed while permission was off. Production lacked the [FCM delivery credential](deployment.md#configure-push-invites), so the Worker skipped push delivery. No invite went to another person. |

These checks used one phone and direct input. They did not measure TalkBack
speech, a second viewer’s transcript or actual notification delivery.
Interrupted sends and reassigned registrations were exercised separately
against a local Worker and the Firebase Auth emulator. The Profile permission
card and follow-up fixes were outside this APK.

## POCO room entry after #123

On 24 December 2026 UTC, the [main Android build](https://github.com/ajitpratap0/watch-party/actions/runs/51670582400)
at `7b65bef` replaced #122 on the Android 13 POCO. The app stayed signed in
and kept recent rooms. The installed APK matched the downloaded artifact
(`c40506557ce329fac7b6d38e9939f8f36fbd8aa6fe25abb50e3e31ca72eb62c1`).
The signing certificate was unchanged and Android verified the invite domain.

| Check | What happened |
|---|---|
| Pick a service | Android reported one button per service. YouTube was selected with “Plays here”. Selecting Netflix moved the selected state to “Netflix, Countdown in your own app” and revealed the title field. The screen explained which settings Invite locks. |
| Rejoin from Home | The tapped shortcut showed a spinner. The preview identified the previous private Netflix room. Joining connected one participant and showed the host’s title field. |
| Rejoin from Friends | Only the tapped Join button showed progress. The preview had the same room name, code and service. The room connected again. |
| Focus on each route | TalkBack 17.2 with touch exploration active recorded Back on both previews and Leave room on both room screens. Returning home restored focus to SyncRoom. |
| Button names | Android exposed four on-screen Friends buttons with the identical label “Join”. The [regression test](../app/test/friends_rejoin_test.dart) now requires the destination in each action name. Repeat on the next APK. |

ADB activated the controls directly. Focus history and Android accessibility
snapshots were checked separately. No listener verified the spoken wording,
double-tap gestures or number of progress announcements. No invite or message
was sent. TalkBack and touch exploration were turned back off after the run.
The follow-up room, chat and notification changes were not installed.

## POCO playback and setup after #122

On 24 December 2026 (UTC), we installed the [main APK after #121 and #122](https://github.com/ajitpratap0/watch-party/actions/runs/51657222650)
over #120 on a POCO running Android 13 and WebView 161.0.8219.7.
The installed app matched commit `a1c59c7`'s APK, SHA-256
`25136ba6b4a5bb6e906dc5d6db563cd458aee77fb67d223f0fe651cf0e059857`.
Android reported the same signing certificate after the update.
This was one signed-in host using private test rooms with voice off.

| Check | Observed on the phone |
|---|---|
| In-place update | A 19-second YouTube clip was paused at 00:04 before the update. The Recent rooms shortcut reopened at 00:04. One Play tap advanced the picture and both clocks paused at 00:10. |
| Paused seek | Dragging the timeline back moved the native picture and both clocks to 00:02 without starting playback. |
| Background and return | After playback resumed, we left for 20 seconds. The room and player returned paused at 00:06 with the unsent draft intact. |
| Fullscreen and Android Back | Fullscreen hid the room actions from accessibility navigation. Back restored the inline picture at 00:06 and preserved the draft. Playback resumed and both clocks paused at 00:12. |
| Process restart | After a force-stop and manual rejoin, the room held 00:12. One Play tap advanced the picture and both clocks paused at 00:17. |
| YouTube setup | A truncated link stayed editable with a correction on both Launch and Invite. Clearing it removed the warning. Invite accepted the blank, then the corrected link showed a preview and Launch opened a room. |
| Invite before Launch | In Netflix setup, two quick taps opened one sheet. One Back dismissed it and another returned home. Both Home and Friends showed one shortcut. After a force-stop, the Home shortcut still opened the original code, room name and service. Joining worked. The host still needed to share the show. |

The [#120 setup failures](product-roadmap.md#what-happened-on-the-phone)
did not recur. No message or invitation was sent to another person.
TalkBack was off. This run did not change accounts or exercise the
subsequent service selection and pending Join UI changes.

The player loaded normally. **Retry player** still needs a genuine startup
stall. The [guest replacement test](../app/integration_server_test/guest_playback_e2e_test.dart)
uses a simulated player. A second physical device is still needed to check
the guest picture after an offline title change and paused seek.

## POCO playback after #120

On 23 December 2026 (UTC), a solo host tested Big Buck Bunny on the POCO
running Android 13 and WebView 161.0.8219.7. The [merged #120 APK](https://github.com/ajitpratap0/watch-party/actions/runs/51384307311)
replaced #115 in place. The installed APK matched the downloaded build
and Android reported the same signing certificate.

| Action | Result |
|---|---|
| Update and rejoin | Before the update, both clocks paused at 01:08. The room reopened from Recent rooms at 01:08. One Play tap resumed moving video and both clocks paused at 01:21. |
| Seek while paused | Dragging the timeline moved the video and room clock to 05:22. |
| Leave the app for 24 seconds during playback | The room and video returned paused at 05:30 with the unsent chat draft intact. No retry prompt appeared. Playback resumed and both clocks paused at 05:42. |
| Stop the app and rejoin from Recent rooms | The room held 05:42. One Play tap resumed the picture from that scene. Both clocks paused at 05:52. |
| Enter fullscreen and press Android Back | Room actions disappeared from the accessibility tree in fullscreen. Back restored the inline picture and controls at 05:52. |

The video loaded normally. A real stall followed by **Retry player**
remains unverified. This run used one phone with voice off.

## POCO playback after #118

On 23 December 2026 (UTC), a solo host played Big Buck Bunny on the
[installed #115 build](https://github.com/ajitpratap0/watch-party/actions/runs/51366594922).
[#118](https://github.com/ajitpratap0/watch-party/pull/118) changed tests
and documentation only. Voice was off in this room.

| Action | Native video and room clock |
|---|---|
| Background the app during playback and return | Both showed 00:32 paused. After Play, the picture moved and both paused at 00:47. |
| Stop the app, reopen it and join from Recent rooms | The room held 00:47. One Play tap brought up that scene, the picture advanced and both clocks paused at 00:54. |

The player loaded normally. This run establishes a baseline for the
[recovery tests](../app/test/party_player_retry_test.dart). Recovery from
a real stall still needs a phone run on the updated app.

## POCO invite and account checks after #115

On 23 December 2026 (UTC), Android verified the invite domain after the
Worker deployment. We installed the [merged #115 APK](https://github.com/ajitpratap0/watch-party/actions/runs/51366594922)
over the previous build. The installed APK matched the CI artifact. Its
signing certificate matched the single Android association served by
Worker `88524b36-6439-458e-8b13-b1a397a9420b`.

| Check | Observed on the POCO |
|---|---|
| Open a fresh link | Android VIEW intents without an explicit app opened the right preview after a cold start, in the foreground and from the background. Reopening the same link needed only one Back press to return home. |
| Enter the complete message | **Jump in** accepted the shared text. A link with one trailing slash opened the preview. Two trailing slashes opened no preview, and a subsequent valid link still worked. |
| Restart after joining | The upgrade cleared the previous unowned history. A room joined on the new build survived a process restart and appeared on Home and Friends. |
| Switch from Google to a guest | A link opened while signed out revealed no room details until guest sign-in. Backing out of the preview left both lists empty. Joining from a fresh link added the room to guest history. |
| Return to Google | The original profile was restored. Neither Home nor Friends showed the guest’s room. The saved streaming app remained available. |

The live web page returned 200 for both accepted URL forms and 404 for
the double slash. The Android fallback with `?noapp=1` kept the code and
omitted the app-launch intent. The Apple association list was empty.
This run did not check iOS, push delivery or two-phone playback.

## Android invite verification before deploying #39

On 23 December 2026 (UTC), the POCO reported `1024` for the invite domain.
Both production association files had zero entries. The phone still had
the [#113 main build](https://github.com/ajitpratap0/watch-party/actions/runs/50680523096).

The installed app and the [#114 CI APK](https://github.com/ajitpratap0/watch-party/actions/runs/50681232515)
matched the public signing certificate in [#39](https://github.com/ajitpratap0/watch-party/pull/39).
We checked the CI archive digest and verified the APK signature. A local Worker
on the merged code returned one Android association for that certificate and
`app.watchparty.watch_party`.

The [post-deployment run](#poco-invite-and-account-checks-after-115)
verified the live domain on the same phone.

## POCO retest after #110

**All nine comparison calls connected. The updated APK took 3.597 s at the median.**
Publication took the longest at 1299 ms. Starting the microphone took 34 ms.

On 20 December 2026 (UTC) we used a POCO running Android 13 over Wi-Fi.
The host was alone in a YouTube room initially paused at 07:13. We kept the [#106 APK](https://github.com/ajitpratap0/watch-party/actions/runs/50649125149)
while redeploying the unchanged Worker, then installed the [#110 APK](https://github.com/ajitpratap0/watch-party/actions/runs/50668769665).
Both installed hashes matched CI. Each row gives the attempts in order
and independent stage medians in milliseconds.

| Worker / APK | Joins | Median | Setup | Mic | Offer | Publish | Transport |
|---|---|---:|---:|---:|---:|---:|---:|
| #106 / #106 | 4677, 3349, 3166 | 3349 | 809 | 55 | 611 | 1202 | 699 |
| #110 / #106 | 3871, 3709, 3767 | 3767 | 827 | 67 | 612 | 1513 | 760 |
| #110 / #110 | 3597, 3609, 3593 | 3597 | 933 | 34 | 627 | 1299 | 684 |

All nine joins reached the 500 ms ICE gathering limit. Even removing the
entire measured wait leaves a best time of 3.092 s on #110. Three joins per
group cannot establish a rollout effect.

On the updated app, the ICE configuration request finished after audio
routing on every attempt. Subtracting token lookup and the measured Worker
steps leaves **636, 576 and 699 ms** unexplained. The phone recorded a
single request duration. The [next measurement](phone-test.md#locate-a-slow-join)
separates waiting for response headers from reading the body.

**Cancelling during connection.** Android reported active capture and the
phone showed **Cancel** each time. The first inactive reading came 220 ms
after sending the tap on #106 and 177 and 376 ms on #110, including Wi-Fi
and polling. Each check returned to **Join voice** with zero microphones
and capture stayed off. A separate rejoin took 3.105 s. Android showed the
microphone stop after every leave.

**Playback recovery had one failure.**

| Action | Observation |
|---|---|
| First native Play after voice tests | The room showed 07:13 on rejoin. After the voice checks and a Play tap, the room and native player both showed 00:01 and stayed paused. |
| Manual recovery | Seeking to 07:12 restored the position. Video frames changed during playback and both clocks paused at 07:29. |
| Restart and manually rejoin | The room stayed paused at 07:29. Native Play advanced it to 07:39. |
| Background and return | The room paused at 07:40. With the controls visible, native Play resumed moving video. Both clocks read 07:55 at the next pause. |
| Restart, rejoin and use voice | The room held 07:55 through a separate 3.592 s voice join and leave. One native Play tap resumed moving video. Both clocks paused at 08:07. |

Regression tests reproduced two ways a host can lose the
intended position or first play. An unstarted player can report zero and
the app can send it as a seek. A sync check during buffering can pause the
first play. We did not capture the event sequence on the phone, so the
cause of the reset is still open.

The player loaded normally. **Retry player** after a genuine stall and
the [earlier WebView crash](#separating-a-webview-crash-from-playback-recovery)
remain open. Guest drift, two-way speech and echo need another device.

<details>
<summary>Timing details for the nine comparisons and the rejoin after Cancel (ms)</summary>

Before uses #106 on both sides. Worker changes the deployment only.
APK uses #110 on both sides. Rejoin is the separate check after Cancel.

| Attempt | Setup | Mic | Offer | Publish | Transport | Total | Best ping |
|---|---:|---:|---:|---:|---:|---:|---:|
| Before 1 | 1678 | 116 | 730 | 1431 | 722 | 4677 | 149 |
| Before 2 | 809 | 28 | 611 | 1202 | 699 | 3349 | 146 |
| Before 3 | 741 | 55 | 602 | 1112 | 656 | 3166 | 142 |
| Worker 1 | 910 | 66 | 607 | 1513 | 775 | 3871 | 159 |
| Worker 2 | 729 | 68 | 620 | 1609 | 683 | 3709 | 146 |
| Worker 3 | 827 | 67 | 612 | 1501 | 760 | 3767 | 146 |
| APK 1 | 933 | 72 | 625 | 1290 | 677 | 3597 | 175 |
| APK 2 | 824 | 25 | 651 | 1348 | 761 | 3609 | 157 |
| APK 3 | 949 | 34 | 627 | 1299 | 684 | 3593 | 154 |
| Rejoin | 528 | 26 | 588 | 1298 | 665 | 3105 | 159 |

| Attempt | ICE request | Token | Auth | Lookup | Room | Gathering wait |
|---|---:|---:|---:|---:|---:|---:|
| Before 1 | 1677 | 763 | 62 | 233 | 68 | 501 |
| Before 2 | 809 | 23 | 64 | 181 | 45 | 501 |
| Before 3 | 741 | 14 | 0 | 180 | 52 | 501 |
| Worker 1 | 910 | 27 | 98 | 185 | 54 | 501 |
| Worker 2 | 729 | 25 | 0 | 178 | 48 | 503 |
| Worker 3 | 827 | 13 | 65 | 181 | 52 | 502 |
| APK 1 | 933 | 77 | 0 | 176 | 44 | 501 |
| APK 2 | 824 | 18 | 0 | 180 | 50 | 506 |
| APK 3 | 949 | 20 | 0 | 182 | 48 | 501 |
| Rejoin | 528 | 25 | 0 | 177 | 40 | 501 |

Publication includes the room call. Quota, session, ownership and tracks
are parts of that call. Other includes transit, client work and any time
outside token lookup, authentication, party lookup, room and answer.

| Attempt | Publish token | Auth | Lookup | Room | Quota | Session | Ownership | Tracks | Answer | Other |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Before 1 | 5 | 0 | 175 | 988 | 225 | 249 | 0 | 455 | 53 | 210 |
| Before 2 | 5 | 0 | 182 | 799 | 226 | 146 | 0 | 383 | 38 | 178 |
| Before 3 | 2 | 0 | 175 | 700 | 234 | 142 | 0 | 276 | 24 | 211 |
| Worker 1 | 7 | 0 | 185 | 991 | 234 | 239 | 0 | 450 | 22 | 308 |
| Worker 2 | 12 | 0 | 176 | 949 | 225 | 167 | 0 | 493 | 18 | 454 |
| Worker 3 | 8 | 0 | 177 | 987 | 225 | 217 | 0 | 484 | 23 | 306 |
| APK 1 | 8 | 0 | 176 | 825 | 238 | 200 | 0 | 341 | 40 | 241 |
| APK 2 | 8 | 0 | 171 | 919 | 222 | 179 | 0 | 462 | 28 | 222 |
| APK 3 | 5 | 0 | 189 | 828 | 229 | 149 | 0 | 408 | 22 | 255 |
| Rejoin | 6 | 0 | 177 | 827 | 221 | 156 | 0 | 404 | 23 | 265 |

</details>

## POCO retest after #106

**Voice connected on all nine attempts. None met the two-second target.**
On the new app the median was 3.862 s. Publishing the microphone track took
the longest (1350 ms), followed by setup (1211 ms).
Starting the microphone took 32 ms at the median.

On 20 December 2026 one Android 13 POCO hosted a private YouTube room on Wi-Fi. Playback
stayed paused at 05:20. We kept the [#103 APK](https://github.com/ajitpratap0/watch-party/actions/runs/50645404053)
for the first six joins, redeploying the unchanged Worker after three.
We then installed the [#106 APK](https://github.com/ajitpratap0/watch-party/actions/runs/50649125149).
The installed hashes matched the CI artifacts. Each row shows all three
join times in order and independent medians in milliseconds.

| Worker / APK | Joins | Median | Setup | Mic | Offer | Publish | Transport |
|---|---|---:|---:|---:|---:|---:|---:|
| #103 / #103 | 5114, 3188, 3790 | 3790 | 966 | 47 | 623 | 1365 | 647 |
| #106 / #103 | 4739, 3598, 3450 | 3598 | 937 | 46 | 613 | 1347 | 658 |
| #106 / #106 | 4131, 3862, 3430 | 3862 | 1211 | 32 | 613 | 1350 | 645 |

Every join reached the 500 ms ICE gathering limit. Even subtracting the
entire measured gathering wait from each new APK join leaves a best time
of 2.929 s. That calculation holds the other stages constant. Some work
overlaps. These small samples cannot establish a rollout effect.

The same #103 APK recorded best room round trips of 289–344 ms here,
compared with 135–144 ms in the last three comparison joins of the
[previous run](#poco-retest-after-103). This measures the room socket.
It cannot tell us how long a voice HTTP request spent in transit. Repeat
the comparison under similar network conditions before drawing a conclusion.

### Cancelling a pending join

We waited for Android to report active microphone capture and confirmed
**Cancel** was visible. Times include the tap command, Wi-Fi and polling.

| Build | First inactive reading after sending the tap | After waiting |
|---|---:|---|
| #103 | 238 ms | Capture off |
| #106, first check | 324 ms | Capture off |
| #106, second check | 176 ms | Capture off |

Both #106 cancellations returned to **Join voice** with zero microphones.
A separate rejoin connected in 3.749 s. It is excluded from the comparison.
Android showed active capture during each connected call and inactive
capture after every leave.

### Playback on the updated build

| Action | Result |
|---|---|
| Open the room after installing #106 | The room returned paused at 05:20. Native playback advanced to 05:30. The player and room both showed 05:34 after pausing. |
| Drag the native timeline | Both clocks moved to 06:43. |
| Force-stop Watch Party and manually rejoin | The room was still paused at 06:43. Pressing **Play video** advanced it to 06:49. |
| Background the app and return | Playback paused at 06:51. Manual resume advanced to 07:06. Both clocks read 07:13 at the final pause. |

The microphone stayed off. Android recorded two new force stops for the
update and restart, with no new native crash. We used normal playback
controls. The player loaded on both attempts, so **Retry player** after
a real stall remains untested. The [earlier WebView crash](#separating-a-webview-crash-from-playback-recovery)
remains open. With one phone we could not measure guest drift, audible
delay, echo, iPhone behavior or cross-network recovery.

<details>
<summary>All ten connected attempts, in milliseconds</summary>

Before uses #103 for both app and Worker. Worker changes the deployment
only. APK uses #106 for both. Rejoin is the separate check after Cancel.

| Attempt | Setup | Mic | Offer | Publish | Transport | Total | Best ping |
|---|---:|---:|---:|---:|---:|---:|---:|
| Before 1 | 1230 | 63 | 610 | 2564 | 647 | 5114 | 312 |
| Before 2 | 803 | 47 | 623 | 1126 | 589 | 3188 | 289 |
| Before 3 | 966 | 33 | 642 | 1365 | 784 | 3790 | 289 |
| Worker 1 | 1743 | 90 | 623 | 1625 | 658 | 4739 | 300 |
| Worker 2 | 937 | 39 | 607 | 1347 | 668 | 3598 | 300 |
| Worker 3 | 902 | 46 | 613 | 1268 | 621 | 3450 | 344 |
| APK 1 | 1265 | 95 | 656 | 1489 | 626 | 4131 | 326 |
| APK 2 | 1211 | 24 | 605 | 1350 | 672 | 3862 | 304 |
| APK 3 | 924 | 32 | 613 | 1216 | 645 | 3430 | 310 |
| Rejoin | 688 | 26 | 602 | 1662 | 771 | 3749 | 322 |

| Attempt | ICE request | Token | Auth | Lookup | Room | Gathering wait |
|---|---:|---:|---:|---:|---:|---:|
| Before 1 | 1229 | 75 | 33 | 240 | 59 | 501 |
| Before 2 | 803 | 27 | 54 | 183 | 55 | 501 |
| Before 3 | 966 | 28 | 69 | 183 | 65 | 522 |
| Worker 1 | 1743 | 569 | 30 | 196 | 60 | 501 |
| Worker 2 | 937 | 27 | 55 | 184 | 66 | 501 |
| Worker 3 | 902 | 24 | 86 | 178 | 40 | 503 |
| APK 1 | 1265 | 71 | 38 | 216 | 71 | 502 |
| APK 2 | 1211 | 33 | 36 | 206 | 58 | 500 |
| APK 3 | 924 | 20 | 56 | 183 | 37 | 501 |
| Rejoin | 688 | 32 | 0 | 189 | 63 | 502 |

Publication includes the room call. Quota, session, ownership and tracks
are parts of that call. Other includes transit, client work and any time
outside token lookup, authentication, party lookup, room and answer.

| Attempt | Publish token | Auth | Lookup | Room | Quota | Session | Ownership | Tracks | Answer | Other |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Before 1 | 10 | 0 | 197 | 869 | 231 | 215 | 0 | 362 | 66 | 1422 |
| Before 2 | 6 | 0 | 175 | 690 | 230 | 119 | 0 | 281 | 35 | 220 |
| Before 3 | 2 | 0 | 175 | 977 | 232 | 196 | 0 | 480 | 23 | 188 |
| Worker 1 | 10 | 0 | 192 | 990 | 234 | 233 | 0 | 450 | 22 | 411 |
| Worker 2 | 7 | 0 | 175 | 925 | 229 | 216 | 0 | 423 | 35 | 205 |
| Worker 3 | 13 | 0 | 174 | 760 | 223 | 149 | 0 | 343 | 24 | 297 |
| APK 1 | 6 | 0 | 204 | 847 | 226 | 223 | 0 | 335 | 81 | 351 |
| APK 2 | 11 | 0 | 205 | 698 | 232 | 124 | 0 | 274 | 28 | 408 |
| APK 3 | 5 | 0 | 178 | 691 | 227 | 128 | 0 | 289 | 18 | 324 |
| Rejoin | 4 | 0 | 188 | 1013 | 236 | 204 | 0 | 501 | 23 | 434 |

</details>

<details>
<summary>Build and deployment checks</summary>

- [Release revision](https://github.com/ajitpratap0/watch-party/commit/9a01b02a482fbb40cb07e917e6b63f3cb12969b5) and [all eight CI jobs](https://github.com/ajitpratap0/watch-party/actions/runs/50649125149).
- Worker version `6d0bf568-2b25-46b6-9977-05d1abd3e065` received all production traffic. No D1 migrations were pending.
- The health and voice capability endpoints returned HTTP 200. Signed-out account, ICE, session and publication requests returned 401. Both platform association lists were empty.
- Installed #106 APK SHA-256 `8f0fbebfa40925f47283867e7a1de4ac4a4073e3d2098b3c599b2766b5c1db73`.
- CI artifact `17375945848`, archive digest `sha256:cf25a3c26125b3a433c086fe260c4c4298a7ffd9a83f56222cc735e0d9cd297f`.
- Local checks passed with 773 Flutter tests, 311 Worker tests and 13 app-to-Worker integration tests.

</details>

## POCO retest after #103

One POCO running Android 13 hosted a private YouTube room over Wi-Fi with
playback paused. The first six joins used the [#98 APK](https://github.com/ajitpratap0/watch-party/actions/runs/50626302977).
The [#103 rollout](https://github.com/ajitpratap0/watch-party/commit/35df0b4adefaa0082ef4d4a8415d6932e4e2cd9d)
was followed by three joins on the [#103 APK](https://github.com/ajitpratap0/watch-party/actions/runs/50645404053).
Both installed APK hashes matched the CI artifacts. Each group has three
samples. All times below are milliseconds and stage columns are independent
medians.

| Worker / APK | Joins | Median | Setup | Mic | Offer | Publish | Transport |
|---|---|---:|---:|---:|---:|---:|---:|
| #98 / #98 | 4759, 3180, 3552 | 3552 | 802 | 23 | 609 | 1343 | 639 |
| #103 / #98 | 3733, 3480, 3309 | 3480 | 945 | 27 | 611 | 1154 | 688 |
| #103 / #103 | 3759, 3541, 4031 | 3759 | 1037 | 37 | 622 | 1339 | 638 |

All nine joins connected and missed the two-second target. Every offer
reached the 500 ms ICE gathering timeout. Android reported active capture
during each join and inactive capture after every leave. The updated APK
median was 3.759 s. The small groups and changes in app build prevent
attributing the differences to the rollout.

### Pending connection cancellation

| Build | Capture active before Cancel | First inactive reading after tap started | Capture off at follow-up |
|---|---|---:|---|
| #98 | Yes | 232 ms | Yes |
| #103, attempt 1 | Yes | 412 ms | Yes |
| #103, attempt 2 | Yes | 291 ms | Yes |

These intervals include command dispatch, Wi-Fi and polling. Both #103
checks returned to zero microphones with **Join voice** available. A separate
functional rejoin connected in 3.593 s and released capture on leave. It is
excluded from the nine timed joins.

### Playback, fullscreen and restart

| Check | Observed result |
|---|---|
| Fullscreen accessibility | #98 still exposed **Join voice** beneath the fullscreen video. #103 hid that covered control while **Play video** remained accessible. |
| Android Back | Restored the inline player at 06:42, retained the process and kept the microphone off. |
| Play, pause and scrub | Playback advanced to 06:53, paused at 06:58 and moved to 04:56 after a native timeline drag. Player and room clocks agreed at both stops. |
| Force stop and manual rejoin | The room remained paused at 04:56. Native playback resumed and advanced to 05:05. |
| Background and return | Returned paused at 05:07. Manual resume advanced to 05:16 and both clocks read 05:20 at the final pause. Microphone capture stayed off. |
| Process exit history | Two new force stops from update and restart checks, with no new native crash. No WebView debugging interface was used. |

The earlier [WebView crash](#separating-a-webview-crash-from-playback-recovery)
remains unresolved. The player loaded normally in this run, so recovery
from a real stall using **Retry player** remains unverified. Only one phone
was available. Guest drift, speech quality and delay, echo, iPhone behavior
and Wi-Fi to mobile handover remain open.

### Per-attempt timing evidence

All durations are milliseconds. Before uses #98 Worker and APK, Worker
uses #103 Worker with #98 APK, and APK uses #103 for both. Rejoin is the
separate functional check excluded from the comparison. Capture was active
during each attempt and stopped after every leave.

<details>
<summary>Full stage and request timings</summary>

| Attempt | Setup | Mic | Offer | Publish | Transport | Connected | Room ping |
|---|---:|---:|---:|---:|---:|---:|---:|
| Before 1 | 1695 | 116 | 744 | 1565 | 639 | 4759 | 145 |
| Before 2 | 748 | 21 | 609 | 1230 | 572 | 3180 | 146 |
| Before 3 | 802 | 23 | 606 | 1343 | 778 | 3552 | 142 |
| Worker 1 | 945 | 30 | 623 | 1373 | 762 | 3733 | 159 |
| Worker 2 | 1113 | 26 | 611 | 1134 | 596 | 3480 | 156 |
| Worker 3 | 845 | 27 | 595 | 1154 | 688 | 3309 | 153 |
| APK 1 | 1037 | 78 | 667 | 1339 | 638 | 3759 | 135 |
| APK 2 | 1047 | 37 | 622 | 1203 | 632 | 3541 | 144 |
| APK 3 | 965 | 30 | 598 | 1661 | 777 | 4031 | 144 |
| Rejoin | 958 | 24 | 621 | 1304 | 686 | 3593 | 136 |

The setup ICE request overlaps audio routing. Every gathering wait reported
a timeout, including the separate rejoin.

| Attempt | ICE request | ICE token | ICE auth | ICE lookup | ICE room | Gathering wait |
|---|---:|---:|---:|---:|---:|---:|
| Before 1 | 1694 | 677 | 53 | 243 | 143 | 503 |
| Before 2 | 748 | 25 | 0 | 177 | 42 | 502 |
| Before 3 | 802 | 24 | 47 | 183 | 64 | 503 |
| Worker 1 | 945 | 24 | 73 | 179 | 56 | 501 |
| Worker 2 | 1113 | 31 | 59 | 182 | 43 | 504 |
| Worker 3 | 845 | 21 | 0 | 180 | 60 | 501 |
| APK 1 | 1037 | 90 | 0 | 182 | 61 | 502 |
| APK 2 | 1047 | 31 | 39 | 211 | 59 | 502 |
| APK 3 | 964 | 26 | 38 | 210 | 57 | 500 |
| Rejoin | 958 | 22 | 63 | 183 | 49 | 515 |

The room call contains quota, session, ownership and tracks. Other is
publication minus token, authentication, party lookup, room call and answer
application for that attempt.

| Attempt | Publish token | Publish auth | Publish lookup | Publish room | Quota | Session | Ownership | Tracks | Answer | Other |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Before 1 | 4 | 0 | 183 | 1059 | 239 | 245 | 0 | 516 | 78 | 241 |
| Before 2 | 3 | 0 | 175 | 733 | 235 | 127 | 0 | 315 | 22 | 297 |
| Before 3 | 6 | 0 | 175 | 923 | 223 | 186 | 0 | 452 | 22 | 217 |
| Worker 1 | 7 | 0 | 181 | 965 | 226 | 225 | 0 | 460 | 22 | 198 |
| Worker 2 | 6 | 0 | 177 | 673 | 237 | 122 | 0 | 271 | 23 | 255 |
| Worker 3 | 4 | 0 | 179 | 659 | 234 | 113 | 0 | 258 | 21 | 291 |
| APK 1 | 8 | 0 | 175 | 794 | 228 | 206 | 0 | 312 | 41 | 321 |
| APK 2 | 6 | 0 | 207 | 710 | 238 | 124 | 0 | 287 | 26 | 254 |
| APK 3 | 5 | 0 | 212 | 1082 | 229 | 210 | 0 | 578 | 34 | 328 |
| Rejoin | 4 | 0 | 186 | 835 | 223 | 205 | 0 | 348 | 26 | 253 |

</details>

### Build and deployment evidence

- App and Worker revision `35df0b4adefaa0082ef4d4a8415d6932e4e2cd9d`.
- Worker deployment version `7a9e9062-322b-496b-80bc-91ecaf49b198`.
- Installed #103 APK SHA-256 `bba9a61e786b835e3c6796e11acc225716e1c01fb5eb834315e13a4a0a130eda`.
- Installed #98 APK SHA-256 `b6cf4f90f02741a3630260aa661d09a76321ce66a9d860b8b947593113540734`.
- [#103 CI artifact](https://github.com/ajitpratap0/watch-party/actions/runs/50645404053), artifact ID `17373848398`, archive digest `sha256:949871f4bd3100c95aa8698a5dbab79d50055771b6c5f59f8f965ba5cc664855`.
- The matching CI run passed app, Worker, workflow, local end-to-end, Android and unsigned iOS build checks. Local validation recorded 736 Flutter tests, 311 Worker tests and 13 integration tests, with formatting and analysis clean.
- No pending migrations. Health and voice capability checks returned the expected success responses. Protected account and voice endpoints rejected unauthenticated requests.
- Android and iOS association responses both contained zero entries. Signed-device invite verification remains open.

## Earlier measurements

These observations retain the original build references, measurements and
limits. Each entry identifies the revision tested.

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
