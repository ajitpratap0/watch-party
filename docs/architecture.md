# How a room works

Yapcorn combines a Flutter client, a Cloudflare Worker, one Durable Object
per party and D1. YouTube plays inside the app. Companion services use a
shared room clock while each person watches in their own streaming app.
Cloudflare Realtime carries the optional voice call.

[Join sequence](#from-a-tap-to-a-connected-room) · [Creation retries](#creating-once-and-recovering-a-lost-response) · [Playback](#playback-and-the-remote) · [Voice](#voice-setup-ownership-and-timing) · [Troubleshooting](#where-to-start-debugging)

## Which component owns each decision?

| Concern | Owner | What the client keeps |
| --- | --- | --- |
| Identity | Firebase Auth, verified by the [Worker](../server/src/firebase.ts) | A current ID token supplied to authenticated HTTP requests |
| Party identity and creation retry | D1 through [HTTP routes](../server/src/index.ts) | A room code and an optional pending creation intent |
| Playback, host and room policy | The room's [Durable Object](../server/src/party.ts) | A snapshot in [PartySession](../app/lib/party/party_session.dart) |
| Membership | Live party sockets, deduplicated by user ID | The latest welcome and member list |
| Friends and device registrations | D1 through [friends](../server/src/friends.ts), [presence](../server/src/presence.ts) and [push](../server/src/push.ts) | Refreshed lists, invite targets and registration state |
| Blocks and reports | D1 through [safety](../server/src/safety.ts) | The blocked list, used to hide chat, reactions and voice |
| Account deletion | The Worker's [eraseAccount](../server/src/account.ts), then Firebase Auth | Nothing |
| Clock offset and player drift | Each phone's [ClockSync](../app/lib/sync/clock.dart) and [PlayerSync](../app/lib/party/player_sync.dart) | Measurements and corrections for that device |
| Voice session ownership | The room's Durable Object, with audio through [Realtime](../server/src/sfu.ts) | A peer connection, microphone track and subscribed remote tracks |
| Saved services and remembered rooms | [Local preferences](../app/lib/prefs/app_prefs.dart) | Choices local to that installation |

The Durable Object persists playback state, host and room metadata, and
stores connection state for hibernation. D1 holds the party record and
supports tickets, friends, presence, push registrations and quotas. A saved
room or an HTTP preview can guide navigation. A fresh socket welcome supplies
the membership and playback snapshot used to resume room input.

## From a tap to a connected room

```mermaid
sequenceDiagram
    actor Person
    participant App as Flutter app
    participant Worker
    participant DB as D1
    participant Room as Party Durable Object
    participant Player as Local player
    Person->>App: Open invite or enter code
    App->>Worker: Authenticated party lookup
    Worker->>DB: Read party record
    Worker->>Room: Read live snapshot
    Worker-->>App: Room preview and options
    Person->>App: Join watch room
    App->>Worker: POST ticket with Authorization header
    Worker->>DB: Store single-use ticket
    Worker-->>App: Ticket valid for 60 seconds
    App->>Worker: Open WebSocket with ticket
    Worker->>DB: Redeem ticket once
    Worker->>Room: Connect verified member
    Room-->>App: Welcome, host, members and playback
    App->>Room: Clock pings
    Room-->>App: Clock pongs
    App->>Player: Apply room playback after clock estimate
```

[InviteLinks](../app/lib/links/invite_links.dart) queues valid codes until the
signed-in [app shell](../app/lib/shell/app_shell.dart) can act on them. A
notification tap or the foreground banner's Join action enters this same
path through [PushService](../app/lib/push/push_service.dart).
[RoomFlow](../app/lib/party/room_flow.dart) validates manual codes and invite
URLs, looks up the party and opens a [join preview](../app/lib/party/join_party_screen.dart).
Room codes have eight characters from the server's unambiguous alphabet.
Invite URLs must use the configured invite host and `/j/<code>` path.

### Who can see a room

| Before or after joining | What is visible |
| --- | --- |
| Anyone with the link | The [web page](../server/src/links.ts) shows the code for manual entry. The page title, social metadata and [new shared messages](../app/lib/links/invite_links.dart) omit names and room titles. The URL still carries the code. |
| Signed-in code holder | [GET /api/parties/:id](../server/src/index.ts) returns the code, room title, effective service and chat and voice settings. It returns the same fields even to a current member. |
| Accepted friend | [Presence](../server/src/friends.ts) can show the room code, title and start time. [Friend alerts](../server/src/push.ts) use generic text. Their routing data still contains the code and link. |
| Joined viewer | The [socket welcome](../server/src/party.ts) supplies the current host, members and playback state. A fresh welcome omits manual position reports. Earlier chat goes only to someone [returning](#room-chat). |

The preview sends `hostUserId: ""` because the [existing app parser](../app/lib/api/api_client.dart)
requires a string. The create response still identifies the creator.
The preview omits `createdAt` and `live`, and uses `Cache-Control: private, no-store`.
The [compatibility tests](../app/test/party_preview_test.dart) cover both response formats.
Only the Worker can ask the Durable Object for its internal snapshot.

### Blocking, removing and ending

| Action | Who can do it | Effect |
| --- | --- | --- |
| Block | Anyone, on anyone else | Ends the friendship. The blocked person can't add the blocker or enter rooms the blocker created. |
| Remove | The creator, or the present remote holder except on the creator | Closes that account's sockets and voice, and refuses it until the room ends. |
| End room | The creator | Closes the room for everyone. The code stops working for good. |

In a room that someone else created, a block hides the blocked person's chat,
reactions and voice on the blocker's phone. The server still sends them, and
the blocked person still sees and hears the blocker. People blocked by a
room's creator are told only that the room is unavailable.

The server sends an `err` and then closes the socket with 4003 (`removed`),
4004 (`party_ended`) or 4005 (`unavailable`). An app that knows these stops
reconnecting. Older apps retry and are refused each time.
[Server tests](../server/test/safety.test.ts) and [app tests](../app/test/safety_test.dart)
cover these rules.

Chat is deleted after ten minutes, so a report carries the message text that the reporter's
phone supplied. Treat it as a claim, not proof.

### Entering the room

Joining replaces the preview with [PartyScreen](../app/lib/party/party_screen.dart).
That screen wires together PartyClient, PartySession, PlayerSync and
CloudflareVoice. Invite deduplication lasts through the preview and the room
that replaces it. Older invite lookups cannot cover a newer invite.
The code-entry sheet discards a lookup after the text changes or another
route covers the sheet. See the [invite routing tests](../app/test/invite_routing_test.dart)
and [code lookup tests](../app/test/code_sheet_lookup_test.dart) when changing
navigation lifetimes.

### Authentication and connection readiness

[ApiClient](../app/lib/api/api_client.dart) obtains a Firebase ID token for
each HTTP request and sends it in the `Authorization` header. Production
verification uses Google's public keys, RS256, the Firebase project audience
and issuer, and token time and subject checks. Verification needs no Firebase
service-account credential. Emulator tokens require both
an explicitly configured emulator and a localhost request. The
[authentication tests](../server/test/firebase.test.ts) cover that boundary.

`POST /api/parties/:code/ticket` creates a ticket tied to the user and party.
The WebSocket URL carries `?ticket=`, and the Worker atomically redeems the
ticket once before forwarding the verified identity to the room. A ticket
expires after 60 seconds. Each reconnect obtains a fresh ticket.

[PartyClient](../app/lib/sync/party_client.dart) owns connection attempts,
clock pings and retry timers. HTTP calls have an eight-second default budget
covering token lookup through response body. Socket setup and the wait for a
welcome each have a ten-second deadline. Pings run every five seconds after
an initial burst. Three missed pong intervals trigger reconnection.
Retries use jittered exponential backoff capped at eight seconds.

On foreground return or a mobile network path change, the room sends one
extra ping. Android and iOS skip the initial network snapshot and send no
network identifiers. Further hints share the pending three-second deadline.
Only the matching echo on this connection cancels it. The client restores
the local send time before sampling the clock. A timeout uses the existing
fresh-ticket retry path. Regular pings and their watchdog remain independent
of platform notifications.

[PartySession.ready](../app/lib/party/party_session.dart) requires a connected
transport and a welcome for that connection. The last room remains visible
during recovery, but controls stay disabled until the server confirms
membership. The client ignores callbacks from old sockets. A full-room rejection
ends automatic retries so the person can decide when to try again.
The [client lifecycle tests](../app/test/party_client_lifecycle_test.dart) and
[session reconnect tests](../app/test/session_reconnect_test.dart) exercise
these transitions.

## Creating once and recovering a lost response

[CreatePartyScreen](../app/lib/party/create_party_screen.dart) creates the
room on the first Invite or Launch watch room action. That fixes the room
name, initial service, chat and voice choices. The title to watch remains
editable. Creation, lookup and welcome responses carry the room options,
and the Durable Object enforces disabled chat and voice across host changes.
Emoji reactions remain available when chat is disabled.

A timeout can leave the outcome of a create request unknown. The app retains
one [PendingCreation](../app/lib/prefs/pending_creation.dart) in preferences
with its settings, account, Worker origin, creation time and random
`Idempotency-Key`. Reopening within 15 minutes restores the choices and waits
for a manual action. Confirmation, sign-out, changing room settings or Start
fresh ends that retry intent. Persistence is best effort, so a failed
preferences write can prevent recovery after an app restart.

The Worker accepts keys of 16–64 letters, digits, underscores or hyphens.
D1 associates the key with the signed-in user. The same key and settings
return the original room with HTTP 201, including after the creation quota
has filled. Different settings with that key return HTTP 409. An omitted
key creates an independent room. The app's 15-minute recovery window is a
client policy. The server deduplicates against its stored creation record.
Migration [0007](../server/migrations/0007_party_creation_key.sql) must precede
the Worker behavior. An older Worker can create a second room on retry.

The [server retry tests](../server/test/create-retry.test.ts),
[pending storage tests](../app/test/pending_creation_storage_test.dart) and
[restore tests](../app/test/pending_creation_restore_test.dart) cover lost
responses, account and origin binding, persistence and conflicting settings.

## Playback and the remote

The wire contract is version 1 in [TypeScript](../server/src/protocol.ts)
and [Dart](../app/lib/sync/protocol.dart). Keep those definitions aligned.
The room stores media ID, play state, position, reference time, rate, version
and optional media title. Position is in seconds and reference time is in
server milliseconds. While playing, elapsed server time advances the stored
position at the stored rate. A future reference time holds the position
until a countdown begins.

Only the host can control playback or pass the remote. Accepted controls
advance the room version in server arrival order. Host reports can carry the
server-clock time at which the position was read. The server credits up to
five seconds of transit time for playing reports. Host heartbeats re-anchor
the room when play state differs or position error exceeds 0.5 seconds.

For YouTube, ClockSync uses the fastest round trip in an eight-sample window
to estimate server offset. PlayerSync checks the latest playback snapshot
as soon as both the welcome and clock estimate arrive, in either order.
The one-second tick still retries pending corrections after buffering.
The [drift policy](../app/lib/sync/drift.dart)
loads changed media, matches play state and seeks when absolute drift exceeds
0.25 seconds. Buffering suppresses seeks. The player adapter also suppresses
its own control echoes and discards asynchronous reads after a playback,
role or connection change. Host heartbeats normally run every 30 seconds.
The [sync tests](../app/test/sync_test.dart) cover the model, and
[player race tests](../app/test/player_sync_race_test.dart) cover delayed reads.

Rooms hold up to eight distinct user IDs. A second device using the same
account shares that user's seat and host authority. An account can have five
sockets in a room, and a sixth closes the oldest with 4002. Each PartyClient
sends a random `client` ID with every connection. A reconnect replaces that
client's older socket, which a lost network can leave open for minutes. Apps
that send no ID keep the old socket until it closes. A new room
reserves one seat and the remote for its creator until their first arrival,
so seven guests can arrive first. Until then guests can chat, react and talk,
but nobody can control playback. In a YouTube room the remote goes to the
earliest guest once guests have waited five minutes, and the reserved seat is
freed with it; a companion room keeps
waiting for its creator. Rooms made before this rule covered YouTube still give the remote to the first arrival.
After a host disconnects, the role remains
reserved for 20 seconds. Once grace expires, the creator takes precedence
if present, followed by the earliest remaining member. Intentional host
leave uses close code 4000 and hands over immediately. A room-full rejection
uses close code 4002. See [capacity tests](../server/test/room_capacity.test.ts)
and the [handover integration test](../app/integration_server_test/handover_e2e_test.dart).

### People's own files

In a file room everyone opens their own copy of a video. The file is never
uploaded or sent. The room's media ID is `file:<length in ms>-<token>`, so
the server learns the length, the name the host typed and the timing. The
Worker accepts it like any other title, with app ID `file`. Older app builds
show the room clock for it, as they do for any service they don't know.

[VideoPicker](../app/android/app/src/main/kotlin/app/watchparty/watch_party/VideoPicker.kt)
opens Android's own file picker, which needs no storage permission and copies
nothing. [FileSync](../app/lib/files/file_sync.dart) follows the room on every
phone, the host's included: the host's buttons change the room and the players
follow. Gaps up to 0.7 seconds close by playing at most 5% faster or slower.
Bigger ones jump, aiming ahead by as much as the last jump fell short. The
copy pauses while the app is in the background and catches up on return.

[FileStage](../app/lib/files/file_stage.dart) shows the picture, controls and
notices: who hasn't opened a copy, a copy of a different length, and sound the
phone can't decode. A phone announces an open copy with the existing `at`
report, again when someone joins, so there is no extra message type. A copy is
remembered until the app closes. Picking files works on Android only so far.

The server must be deployed before the app offers this to people: an older
Worker refuses to create a `file` room.
[Sync tests](../app/test/file_sync_test.dart) and
[room tests](../app/test/file_room_test.dart) cover these cases.

### Companion playback

Every service except YouTube uses the
[companion registry](../app/lib/apps/companion.dart), mirrored in
[the Worker](../server/src/companion.ts). IDs contain a service prefix and a
reference such as `nf:80100172`. Known title references can open a title URL.
Other references use title search or the service home page.

[App regions](../app/lib/apps/app_region.dart) decide which services are listed
first, from the phone's country setting and clock or a choice on the Apps
screen. The Worker rejects services it does not know, so deploy it before
releasing an app build that adds one.

Each person opens the service with their own account and presses play when
the shared countdown ends. The default start is 3.5 seconds after server
acceptance. Viewers can report their position against the room clock.
[CompanionRoom](../app/lib/party/companion_room.dart) owns the companion UI,
and PartySession associates reports with their playback snapshot. Changes
of title or playback position clear observations that no longer apply.
Tap the manual clock to preview an elapsed time such as `4218`, `42:18` or
`1:02:03`, up to 48 hours. Confirming adjusts this phone only. Reporting or
starting a countdown reads the current position again. Moving time requires
a calibrated clock. Account changes, reconnects, handovers and incompatible
playback changes invalidate the editor. A visible panel schedules its next
refresh for a clock, countdown, Play cue or report-age change. Hidden panels
and paused panels without reports need no periodic refresh.

[TV mode](../app/lib/party/tv_mode.dart) adapts that panel when the viewer
says a TV or laptop plays the title. The answer is a phone preference and is
never sent to the server. Voice joins muted and is opened by holding a button,
and a native channel keeps the screen on while the clock runs.

### Live matches

A live match has no shared clock, because every phone and TV gets the feed at
its own delay. The media ID marks it: `hs:live-…` is a match, and apps from
before this feature treat it as an ordinary title. The server offers the
feature with `matches` in the welcome.

[match.ts](../server/src/match.ts) keeps one number per person: seconds behind
the earliest screen. People set it by hand or line up. In a line-up everyone
taps on the first ball of the same named over, and the server compares the
tap times. Someone who hasn't tapped keeps their earlier number, and the
earliest tapper isn't reset to zero until the whole room has tapped. If the
last person without a tap leaves, the line-up closes, after 20 seconds when
their connection dropped. Delays
stay with the room and go when a person is removed. A line-up lasts ten minutes.
While the keyboard hides the match panel, the line-up's button moves above the
message box, because a late tap gives a wrong delay.

The server relays chat and reactions at once. Each phone's
[SpoilerGuard](../app/lib/party/spoiler_guard.dart) holds what comes from a
screen ahead of its own for the difference plus two seconds, before the
transcript, the overlay or an Android notification sees it. A person with no
delay counts as first. A viewer with none holds nothing. The app never shows
that something is waiting, because a sudden pile would give away a wicket.
This is a courtesy between friends, not a security boundary, and it cannot
hold voice.

Saving a service records a phone preference and joining requires no saved
service or subscription check.

For Netflix, the [title editor](../app/lib/party/netflix_title_editor.dart)
combines the show and optional episode into the existing display label.
Editing and title search treat the last ` · ` as the episode separator.
A host can include a starting position in `load` or send `pause` with a new
position. Both take effect on the server's state update. A guest's
[Catch up](../app/lib/party/companion_time.dart) target is local. It uses the
paused position or the room timeline 15 seconds ahead, including any
pending countdown. Returning from Netflix discards the old cue and refreshes
the server clock before offering another moving target. Neither operation
reads the Netflix player.

#### Receiving a Netflix title

Android routes plain-text shares to the existing Flutter task through
`ACTION_SEND`. The activity strips share extras before forwarding to
plugins. Verified `ACTION_VIEW` invites retain their own route. On iOS the
[optional Share Extension](../app/ios/NetflixShare/README.md) accepts a
URL or plain text and asks before saving to an App Group cache. Both
receivers recognize one HTTPS Netflix title or watch URL, accept at most
4,096 UTF-16 units, and retain only the numeric title reference with a
delivery ID and time. They discard captions, query strings and fragments.

[NetflixShares](../app/lib/links/netflix_shares.dart) binds a random
account-lifetime token over `app.watchparty/netflix_share`. Only the main
app stores the account-to-token mapping. Android holds a pending share in
activity memory. The extension rechecks the token at save time. The app
consumes a native draft once at launch, on resume or on a warm Android
delivery. A pending link expires after ten minutes. Account transitions
rotate the token and invalidate stale reads and open review screens.

The user chooses **Review Netflix link**. A host can confirm a replacement
in the existing room after the normal host and playback version checks.
Setup from a share leaves any saved creation retry untouched. It reuses
its own request key for retries only while that editor stays open. After
an uncertain response check recent rooms before creating another one.

#### Netflix group controls

The [Worker](../server/src/party.ts) advertises `watchTogether` on every
welcome. [PartySession](../app/lib/party/party_session.dart) enables group
controls only for a joined account with a loaded `nf:` title and an explicit
`true` capability. An earlier Worker or a disabled feature keeps the
original countdown and manual controls. Earlier clients ignore the new
socket messages and follow the ordinary playback state.

The [watch actions](../server/src/watch.ts) use a separate `watch` message
with the current playback version. The Worker derives the sender from the
connection, checks membership, role and timeline, then applies these rules.

| Action | Lifetime and effect |
| --- | --- |
| Ready or need time | Voluntary while paused. A check-in lasts up to 120 seconds and can be replaced or cleared. The host can start with any number ready. |
| Ask or withdraw | A guest can ask a connected host for a pause while the clock runs. One live request per account lasts up to 30 seconds. Only the requester and the host see its contents. |
| Accept or decline | The host resolves a live request by its server-issued ID. Declining clears the request. Accepting pauses at the current server position and broadcasts a normal playback update. |
| Start or cancel | Only the host can schedule a 3.5- or 15-second start. The server sets `refTime`. The host cancels with a versioned pause. Clients use their clock offset to show a local deadline. |

The Worker mirrors each account's signal and rate limits across its live
socket attachments. This survives hibernation, uses the room alarm for
expiry and drops the account's data on its last departure. Requests also
end on host departure or transfer. No chat entry or push notification is
created. A playback change replaces the version, invalidating old signals.
New Netflix clients send that version with position reports. The server
drops stale reports and still accepts advisory reports from older clients.
See the [socket tests](../server/test/party.test.ts) and
[client integration tests](../app/integration_server_test/companion_reports_e2e_test.dart).

#### Selecting the room service

Before media loads, previews use the selected service. Once media loads,
[room options](../server/src/room-options.ts) derive the displayed service
from current media, including a switch back to YouTube. Legacy rooms default
to enabled chat and voice and to YouTube without media. A preview from an
older server with neither service nor media shows a waiting message. The
[room options tests](../server/test/room-options.test.ts) and
[companion switch tests](../app/test/companion_switch_test.dart) cover these cases.

On Android, a viewer can let the room follow Netflix, JioHotstar or SonyLIV.
[MediaSync](../app/android/app/src/main/kotlin/app/watchparty/watch_party/MediaSync.kt)
reads and controls that one app's media session. Android requires notification
access for this, so the manifest declares a listener that receives no
notification types. [AutoSync](../app/lib/party/auto_sync.dart) decides what to
do. The host's app drives the existing pause, play and seek operations and
guests' apps obey them, so the wire protocol is unchanged. Nothing changes a
viewer's position without a tap. The rules for ads, early landings and
Netflix resuming after a paused jump come from a phone trial on 30 December
2026 (POCO X4 Pro 5G, Android 13).

### Room chat

The room keeps chat in its storage for up to ten minutes, in
[ChatLog](../server/src/chat-log.ts), and its alarm deletes it. It also stores
when each person joined, so a restart of the room doesn't lose their place. Someone
whose connection dropped gets a `missed` message after the next welcome, with
chat since they first joined. The phone skips messages it already has, and
sends the rest through the same block and live match rules as new ones.
New people get nothing, and nor does someone who left on purpose. Removing a
person or deleting an account in the room deletes their kept messages.
[Server tests](../server/test/chat-log.test.ts) cover these rules.

[RoomChat](../app/lib/party/room_chat.dart) keeps the last 200 messages in
the active session. Arrivals notify the transcript directly. The room still
updates badges and membership, and reactions use their existing stream.
The list reuses its ordering until messages or local join and leave events
change, including replacement at capacity. For equal timestamps the newest
message comes first, followed by local events in reverse arrival order.
Message IDs keep rows stable when they move. A viewport change alone does
not establish that someone read a message. Leaving the session clears the
in-memory transcript.

## Voice setup, ownership and timing

Voice controls require enabled room voice and a successful `GET /api/voice`
capability response. [VoiceAvailability](../app/lib/party/voice_availability.dart)
can retry a failed lookup after a connected welcome. Once capability is
confirmed, an outage leaves Mute and Leave accessible. A welcome disabling
voice causes the session to leave the call.

[CloudflareVoice](../app/lib/voice/voice_service.dart) starts when the person
joins voice. Joining the room leaves microphone capture off. The app fetches
the ICE settings when voice becomes available, so a tap on **Join voice**
usually starts with audio routing and capture. The offer goes out once the
phone knows one public address, or after 500 ms. The phone asks
for permission the first time the app needs the microphone. Android's
[manifest](../app/android/app/src/main/AndroidManifest.xml) and the iOS
[usage description](../app/ios/Runner/Info.plist) declare that access.
The client publishes one `mic` track and pulls the room's other microphones
into the same peer connection. It closes pulls when their publishers leave.

The current Worker advertises combined publication support in its ICE
response. The client then submits an offer that allocates a session and
publishes the microphone in one request. Older Workers use separate session
and track requests. Every SFU call passes through the room, which checks
membership, session ownership and that requested remote tracks belong to
this party. Realtime application credentials remain in the Worker.
Signalling goes over the open room socket as `sfu` messages when the welcome
has `sfu: true` and the socket has answered a ping recently. Otherwise, and
with older Workers, it uses `POST /api/parties/:id/voice/:op`. Both run the
same checks.
The [SFU adapter](../server/src/sfu.ts) shares a six-second upstream deadline
across an operation and falls back to STUN when optional TURN setup fails.

On Android, [BackgroundVoice](../app/lib/voice/background_voice.dart) starts a
[microphone foreground service](../app/android/app/src/main/kotlin/app/watchparty/watch_party/VoiceCallService.kt)
at capture, so voice and the room socket continue in another app. Its
notification offers Mute and Leave voice. A call lost in the background
retries up to six times, then ends. Swiping the app away also ends it.
The same bridge keeps Android in call mode from capture until the WebRTC
plugin has released its audio. The plugin sets that mode only when it also
takes audio focus, which would pause the film. On Android 12 and newer it also
plays silence during voice, because Android ends call mode after six seconds
without call audio and WebRTC releases the microphone on mute.

While voice holds the app open, [BackgroundChat](../app/lib/party/background_chat.dart)
sends new messages to an [Android conversation notification](../app/android/app/src/main/kotlin/app/watchparty/watch_party/RoomChatNotifier.kt)
with a quick reply. On Android 11 and newer, the viewer can turn it into a
bubble. A reply counts as sent once the room echoes it. Without voice,
Android can suspend the app in the background, and messages then stop.

**Leave voice** stops microphone capture even if a request is still in
flight. Leaving or cancelling increments the service’s `_intent` counter.
Late results with the old value cannot restart the call. Transport loss
can restart the session, and a new party welcome reannounces an existing
microphone. The [voice tests](../app/test/voice_test.dart),
[reconnect tests](../app/test/voice_reconnect_test.dart) and
[server membership race tests](../server/test/voice-member-races.test.ts)
cover these lifetimes.

Sync stats separates setup, capture, offer, publication and transport time.
A completed join measurement requires both signalling and a connected peer.
Worker auth, lookup, room and publication stages use their own clocks.
These durations help locate a slow stage. Hearing remote audio, echo and
speaker or headphone routing require listening tests on phones. Follow the
[phone checklist](phone-test.md) for voice targets and recorded evidence.

## Limits that affect debugging

| Limit | Behavior and source |
| --- | --- |
| Party creation | 20 rooms per user per hour. Same-key retries can recover an existing room after that quota fills. [HTTP routes](../server/src/index.ts) |
| Socket messages | Per connection, burst of 40 then 10 per second. Excess messages are dropped, with at most one rate notice per second. [PartyRoom](../server/src/party.ts) |
| Chat | Maximum 500 UTF-16 code units after trimming, burst of five then one per second. [Protocol](../server/src/protocol.ts) and [room enforcement](../server/src/party.ts) |
| Emoji reactions | Burst of 10 then three per second, with excess reactions silently dropped. [Protocol](../server/src/protocol.ts) |
| Companion position reports | Burst of three then one every two seconds. [PartyRoom](../server/src/party.ts) |
| Voice session attempts | 30 per user per rolling hour across rooms. A slot is reserved before Realtime allocation, so upstream failure still counts. [Quota storage](../server/src/voice-session-limit.ts) |

Voice requests denied for nonmembership, disabled room voice or unavailable
configuration consume no session slot. At quota, HTTP 429 can include a
validated `retryAfterSeconds` estimate. Existing sessions can continue and
each reservation expires after an hour. Quota storage requires
[migration 0006](../server/migrations/0006_voice_session_log.sql). See the
[voice quota tests](../server/test/voice-session-limit.test.ts).

## Where to start debugging

| Symptom | First checks and useful evidence |
| --- | --- |
| Invite opens no preview | Check code and host parsing, sign-in state and HTTP lookup. Check platform association separately using the [deployment guide](deployment.md). [Link tests](../app/test/invite_links_test.dart) cover local parsing. |
| Preview opens but room stays connecting | Trace ticket issue and redemption, socket handshake and welcome arrival. Inspect current connection status and membership readiness in the [client lifecycle tests](../app/test/party_client_lifecycle_test.dart). |
| Reconnected room ignores input | Confirm a new welcome arrived and the room is ready. Offline chat sends are not replayed. Missed chat is, for ten minutes. After a longer absence, or on an older server, the chat says messages may be missing. The [chat reconnect integration test](../app/integration_server_test/chat_reconnect_e2e_test.dart) exercises recovery. |
| Video stalls while chat works | Inspect the local player's readiness, retry UI and playback snapshot. [Player retry tests](../app/test/party_player_retry_test.dart) cover recovery without replacing the party session. |
| Drift seems large or implausibly good | Compare clock offset, best ping, sample span, gaps and corrections. Copy the report before changing title or host role. [Report tests](../app/test/sync_report_test.dart) cover the exported capture. |
| Voice is absent, slow or silent | Check room policy, capability, membership, microphone permission, quota and measured setup stages. Then check peer transport and actual audio. [Timing tests](../app/test/voice_timing_test.dart) validate measurements. |
| A sent friend invite never arrives | Check accepted friendship, current room presence and push configuration. An accepted request confirms Worker receipt. Delivery still depends on FCM, APNs and the recipient device. [Push tests](../server/test/push.test.ts) cover Worker behavior. |

The [sync report](../app/lib/sync/sync_report.dart) captures up to 600 retained
steady-playback samples with `at_ms,drift_s,corrected,rtt_ms` rows. Samples
survive reconnects and reset for a new media or host/guest run. The Phase 0
gate requires every guest's p95 absolute drift below 0.25 seconds in a
ten-minute run including phones in India and abroad. Check sampling gaps
before interpreting that number.

The app remembers the first room-entry permission request across restarts.
Sign-out attempts to remove registrations even after a lost response. A
late write or offline removal can still leave a registration behind.

[Invite requests](../server/src/push.ts) check room access and friendship
before checking local sender configuration. Missing configuration or a key
that fails to import returns `503 push_unavailable` before quota reservation.
Automatic alerts skip that send without claiming the host's interval.
After acceptance, provider authorization and delivery run in the background.
The app renders its own generic foreground text even for queued older alerts.
It cannot change text already displayed by the operating system.

The [push account tests](../app/test/push_account_test.dart) cover account
transitions, and the [ownership integration test](../app/integration_server_test/push_ownership_e2e_test.dart)
checks late cleanup against reassigned devices.

Automated gates validate local contracts and recovery paths. Signed link
association, Google sign-in configuration, push delivery, real-device drift
and voice audio remain separate checks in the [deployment guide](deployment.md)
and [phone checklist](phone-test.md). The [roadmap](roadmap.md) tracks their
acceptance evidence alongside unfinished product work. Video bubbles and Apple
sign-in remain unimplemented.

[Yapcorn](../README.md) · [Development](development.md) · [Deployment](deployment.md) · [Phone tests](phone-test.md)
