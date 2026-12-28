# Candidate run evidence

[Full phone checklist](phone-test.md) · [Release gates](roadmap.md) · [Recorded runs](device-results.md) · [Signing and links](deployment.md#invite-links)

Copy this form into a private run log. Every dash means **NOT RUN**. Use PASS / FAIL / NOT RUN / INCONCLUSIVE with evidence links. This form supplements the checklist.

## Provenance

- Scope / authorized audience / supported features / excluded journeys / withdrawal owner: `—`
- Milestone: [private Android beta](roadmap.md#private-android-beta-entry) / signed iOS / wider beta / public release. Keep untested platforms marked NOT RUN.
- Run ID / UTC start–end / observer aliases: `—`
- Candidate app commit / version+build / CI run / artifact digest: `—`
- Worker commit / deployment ID / API and invite origins: `—`
- Same intended Worker confirmed on both phones / schema through 0007 / CI evidence: `—`
- Android signer match / signed iOS app ID and capabilities / association evidence: `—`
- [Signed APK check](deployment.md#private-android-beta-preflight) / previous → candidate version code / file digest rechecked before upload: `—`
- [Exported iOS check](deployment.md#ios-universal-links) / profile validity / production APNs and associated domain confirmed: `—`
- Firebase App Distribution release ID or signed iOS channel / clean install / upgrade from build / retained guest access / rollback target: `—`

| Phone alias | Model / OS / WebView | Region / network | Initial role / account type | Installed build evidence |
|---|---|---|---|---|
| A | `—` | `—` | `—` | `—` |
| B | `—` | `—` | `—` | `—` |

### Isolated Android beta only

Compare with the [beta preflight](deployment.md#private-android-beta-preflight).
Keep the deployment and release IDs in this private record. Omit keys and
redact resource IDs from shared evidence.
Stop after the unsigned checks until signing is separately approved.

| Stage | Check and evidence |
|---|---|
| Unsigned build | File SHA-256 `—` · beta package and label `—` · staging Firebase project and registered Android app `—` · compiled Dart API and invite origins `—` / `—` |
| Staging backend | Intended Worker and Firebase project match `—` · D1 binding and migration target both resolve to the intended beta database by ID, even if names match `—` |
| Approved signed copy | Dedicated beta signer match and `--isolated-beta` check `—` · signed file SHA-256 `—` · compiled Dart origins rechecked `—` |
| Two controlled phones before distribution | Distinct anonymous guests on A and B `—` · A creates a staging room and shares its staging invite `—` |
| Invite smoke check before distribution | B opens the browser fallback `—` · entering the code opens the intended preview once `—` · B joins and follows A's play and pause actions `—` · record verified App Links separately below |

Complete the [entry checklist](roadmap.md#private-android-beta-entry) before
distribution. Mark unavailable push, voice, Google sign-in and unverified
App Links **NOT RUN** with the reason. Split mixed journeys so a guest or
fallback pass cannot count for an unavailable feature.

## Optional sharing

Use synthetic fixtures on an approved Android release. Start fresh, then
upgrade in place. See [what each switch controls](deployment.md#optional-firebase-reporting).
Record only the outcome and a link to redacted evidence.

| Check | Observation and verdict |
|---|---|
| Before consent | No Analytics events, crash uploads or performance submissions. Sign in, open a cold notification and join with both settings off. `—` |
| Analytics alone | Check both fixed event names, standard events and absence of private links. No crash uploads or traces. `—` |
| Diagnostics alone | Check authorized test reports after restart, lifecycle and rendering metrics, and two manual traces. No request paths or analytics events. `—` |
| Both enabled | Check native error details, breadcrumbs and standard events for synthetic private content. Verify symbolication and both install paths. `—` |
| Withdraw, restart and opt in again | Verify saved choices, old crash queue handling and in-flight trace cleanup. No data from disabled intervals appears later. `—` |
| Interrupted withdrawal | On a controlled test build, simulate a failed grant update and restart before Retry. Check that both options stay off, cleanup can finish and collection needs a fresh opt-in. Record any native activity before the UI loads. `—` |
| Cloud restore / direct phone transfer | Start from both switches on. Verify each destination starts with both off, including native startup, and no old reports arrive after a new opt-in. Record separately. `—` / `—` |

## Paired playback and recovery

Keep the host and title unchanged during each ten-minute drift capture. Copy reports before changing either. Record each guest separately. Inspect sample gaps. A low p95 alone cannot close the gate.

| Guest | Duration / sample count / retained span / longest gap | p95 absolute drift, unrounded <250 ms? | Ping / offset / corrections | Report / result |
|---|---|---|---|---|
| `—` | `—` | `—` | `—` | `—` |

| Journey | Timed observation / result | Evidence / uncertainty |
|---|---|---|
| Start, pause, seek, resume | Each follows within 1 s: `—` | `—` |
| Wi-Fi → mobile | Native playback returns in sync within 5 s: `—` | `—` |
| Mobile → Wi-Fi and foreground return | Repeat for host and guest. Time from the switch to the first synchronized picture. Record reconnects on a healthy slow path and unexpected host changes. | `—` |
| Guest offline → host changes title and seeks while paused → guest returns → first Play | New title, position and host match. Picture advances from restored position: `—` | `—` |
| Deliberate host departure / handover | New host controls both phones. Check a second device on the same account. `—` | `—` |
| Background / fullscreen return / restart and manual rejoin | Native picture and room clock agree. Unsent input survives in-room return: `—` | `—` |
| Genuine startup stall → Retry player | Trigger / wait / recovered picture and position / retained room, draft and voice state `—` | Without a startup stall record NOT RUN. Record command stalls separately. For crashes include OS, WebView, exit reason and mic state in redacted logs. |

### Comparing room performance

Use the same Worker and device for each pair. Alternate the baseline and
candidate order across three pairs per phone. Match brightness, network,
starting battery and thermal state. Keep signed playback results separate
from profile builds. Record UI and raster frame times, missed frames, CPU,
peak memory, energy and corrections during each scenario.

| Scenario / device / run order | Median and p95 frame times / missed frames | CPU / memory / energy / thermal changes | Corrections / gaps / result |
|---|---|---|---|
| Network switch and foreground return | `—` | `—` | `—` |
| Companion clock while paused, moving and hidden | `—` | `—` | `—` |
| Eight viewers with a busy chat and a playing video | `—` | `—` | `—` |

### Companion time entry

Use a fictional title and begin each attempt 25 seconds behind the target.
Alternate typing and stepping. Try a paused target of `42:18` and a moving
target starting at `1:02:03`. Record the visible reference at the moment of
reporting. Confirm that editing alone sends nothing, only the host can start
the countdown and both phones agree on the Play cue. Repeat with large text,
the keyboard open and TalkBack or VoiceOver.

| Phone / role / mode / method | Time to confirm / actions / errors | Target / reported time / difference | Preview and countdown announcements / result |
|---|---|---|---|
| `—` | `—` | `—` | `—` |

### Busy chat

Repeat the [widget replay](../app/test/room_delivery_test.dart) with
fictional messages on the profile builds. After warm-up, send ten batches
of 20 messages, a reaction and message 201. Exercise voice updates, a
handover and a departure. Check draft, focus and scroll position, row order
and host badges, then enter and exit fullscreen. Keep chat-only frames
separate from membership changes. Count player and controls rebuilds and
timeline sorts alongside the frame data above.

| Phone / build / replay | Chat-only rebuilds / total rebuilds | Sorts / evictions | Draft / focus / scroll / playback / result |
|---|---|---|---|
| `—` | `—` | `—` | `—` |

## Invitations, ownership and beta journeys

| Journey | Android result / evidence | Signed iOS result / evidence |
|---|---|---|
| Signed link with app foreground / background / terminated | `—` / `—` / `—` | `—` / `—` / `—` |
| Push arrival and tap with app in foreground / background / terminated | `—` / `—` / `—` | `—` / `—` / `—` |
| [Lock screen and foreground banner](deployment.md#verify-a-notification-on-each-platform) omit names, room titles, codes and URLs. Record hidden previews separately. | Invite / party start `—` / `—` | Invite / party start `—` / `—` |
| Each tap opens intended preview once. Notification A then link B. Code fallback | `—` | `—` |
| Guest / Google sign-in, signed-out invite, restart and account switch clearing old history | `—` | `—` |
| Pending registration, offline sign-out, new account, reconnect | Correct recipient / any previous-account delivery: `—` | Correct recipient / any previous-account delivery: `—` |
| Profile alert status before and after Settings / restart / link entry / prompt count / delivery observed separately | `—` | `—` |
| Duplicate room names after reorder / spoken Join and Forget labels / Keep / Forget and restart | `—` | `—` |
| Microphone permission denial and recovery | `—` | `—` |
| Invalid YouTube link stays in setup / invited room survives Back and restart | `—` | `—` |
| Interrupted creation → reopen within 15 min → recover original room | `—` | `—` |
| Companion app launch/search, countdown, episode change clears old offsets | `—` | `—` |
| Report age before disconnect / manual refresh on both devices / new episode | `—` | `—` |
| Returning guest device changes title after handoff to its account / compare all three transcripts | `—` | `—` |
| Eight accounts, shared-account seat, ninth retry. Chat disconnect and uncertain resend | `—` | `—` |

## Decision and unresolved evidence

- Audible voice recovery ≤5 s / mute and leave / two-way intelligibility / speaker and headphone echo / eight-person listening evidence: `—`
- **Voice join latency stays parked. Its existing <2 s gate remains unmet. This run does not close Phase 0.**
- Redaction check: no credentials, tokens, private invite URLs/codes, titles, member names or session IDs in shared evidence. Use aliases. Keep approved artifact/signer provenance. Checked by: `—`
- Failed steps / hypotheses / missing platforms, roles or sampling / contradictions with earlier runs: `—`
- Scope decision: **NO-GO release candidate** / **limited private beta only** with explicitly approved scope `—`. Passing other rows does not waive the parked or untested gates.
- Decision owner / UTC date / evidence links / follow-up owner and next action: `—`
