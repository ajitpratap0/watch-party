# SyncRoom

Up to eight people can watch together on their phones. YouTube plays in
SyncRoom and follows the host automatically. Netflix, Prime Video, JioHotstar,
Apple TV, Zee5 and SonyLIV use companion mode. Everyone controls playback in
their own streaming app, using a shared countdown and room clock.

SyncRoom includes chat, emoji reactions, friends, invite links and a
Cloudflare Realtime voice prototype. The Flutter app uses Firebase Auth
and a Cloudflare Worker with Durable Objects and D1. See the
[release roadmap](docs/roadmap.md), [phone test](docs/phone-test.md) and
[original product plan](https://claude.ai/artifact/AXadDXuqghyPMQy1xKFjV3).

```
app/      Flutter app (Android + iOS)
server/   Cloudflare Worker: party rooms (Durable Objects), users and parties (D1),
          verifies Firebase Auth ID tokens
```

## How sync works

Each room has one Durable Object that stores the current media, playback
position, reference time, play state, rate and version. YouTube clients
estimate server time with WebSocket pings. They wait for the first clock
estimate before correcting playback, then seek if drift exceeds 0.25 s.
The host sends timestamped playback updates so the server can account for
network delay. The protocol lives in `server/src/protocol.ts` and
`app/lib/sync/protocol.dart`.

In a new companion room, up to seven people can join before the creator.
The room reserves the last seat and the remote for the creator until they
first arrive. If the creator returns through the invite before launching a
title, they can enter it in the room.

If the host disconnects, the room holds the role for 20 seconds. After
that, it passes to the creator if present or to the earliest remaining
member. Leaving intentionally hands over the role immediately.

In companion mode, viewers press play at the end of the countdown and can
report their position to compare it with the room clock. The join preview
shows the selected service before the first title loads. After playback
starts, previews and room badges follow the current media, including
switches back to YouTube.

Saving an app adds it to the list on your phone. SyncRoom does not sign in
to streaming services or verify subscriptions. You can join without saving
an app first. Use a friend code to send a friend request. Accepted friends
can see which room you're in and receive invites when push is configured.

## Room settings

Choose the service, room name, live chat and voice before tapping **Invite**
or **Launch watch room**. The first of those actions creates the room and
locks those choices. You can still edit the title to watch or paste a link.
Turning off chat keeps emoji reactions available. Turning off voice prevents
any member from starting a call or sharing a microphone.

The Worker accepts `appId`, `chatOn` and `voiceOn` on `POST /api/parties`.
The creation response, party lookup and WebSocket welcome carry the same
fields. The room's Durable Object enforces these settings for everyone,
including a new host after a handover. Older rooms default to enabled chat
and voice, and to YouTube when no media is loaded. If an older server omits
the service and there's no media yet, the preview shows a waiting message.

### Retrying room creation

If the connection drops while creating a room, retry manually within 15
minutes using the same account and Worker. Reopening the creation screen
restores the unconfirmed room name, service, chat and voice settings.
Check those settings and tap **Invite** or **Launch watch room** to try
again. Use **Start fresh** to create a separate room.

The app keeps one pending request in local preferences, including the room
settings, account identifier, Worker origin, timestamp and random
`Idempotency-Key`. It sends nothing on reopen. Confirmation, sign-out or
editing the room settings ends the retry. If the phone cannot save preferences,
reopening the app may create a second room.

Apply `0007_party_creation_key.sql` before deploying the updated Worker.
Older Workers can create another room on retry. The updated endpoint accepts
an optional key of 16–64 letters, digits, underscores or hyphens. For the
same signed-in user and key, it returns the original room with HTTP 201,
even if the first request filled the hourly quota. Reusing a key for
different room settings returns HTTP 409. Requests without a key continue
to create independent rooms.

## Run locally

Sign-in is Firebase Auth (Google, and guest via anonymous auth). Locally,
everything runs against the Firebase Auth emulator (Java 21+):

```sh
npx firebase-tools emulators:start --only auth --project demo-watch-party
```

Use Node 22.19.0 or newer for the Worker toolchain.

```sh
cd server
npm ci
cp .dev.vars.example .dev.vars        # points the Worker at the Auth emulator
npm run db:migrate:local
npm run dev -- --var HOST_GRACE_MS:4000  # local end-to-end test on port 8787
npm test                              # unit + Workers-runtime integration tests
```

CI uses Flutter 3.50.2. Run the app and tests from the app directory.

```sh
cd app
flutter pub get
flutter run --dart-define=API_BASE=http://10.0.2.2:8787 \
            --dart-define=AUTH_EMULATOR=10.0.2.2:9099          # Android emulator, local everything
flutter test test                                           # unit tests
WP_API=http://127.0.0.1:8787 WP_AUTH_EMULATOR=127.0.0.1:9099 \
  flutter test integration_server_test                      # against a running server + emulator
```

The Worker verifies Firebase ID tokens itself (RS256 against Google's public
keys, audience and issuer = the Firebase project), so it needs no secrets.
Emulator tokens are accepted only when `FIREBASE_AUTH_EMULATOR_HOST` is set and
the request is to localhost.

ID tokens travel only in the `Authorization` header. To open a party socket,
the app first calls `POST /api/parties/:code/ticket` and connects with
`?ticket=` using a single-use ticket that expires after 60 s. This keeps
Firebase ID tokens out of socket URLs. Users can create 20 parties per hour.
Each socket can send bursts of 40 messages, then 10 a second.

## Deploy

Deploy the Worker before distributing the updated app. The new voice quota
uses D1 migration [0006_voice_session_log.sql](server/migrations/0006_voice_session_log.sql).
Use the repository's deploy script to apply pending migrations to the
database configured in `server/wrangler.jsonc` and then publish the Worker.

```sh
cd server
npm run deploy    # applies pending D1 migrations (--remote), then deploys
```

Write migrations so they are safe while the previous code is still running. Deploy
does not configure Firebase, Cloudflare secrets, app signing, deep links, push
delivery or real-device behavior.

### Firebase app keys

The Firebase client configuration in `app/lib/firebase_options.dart` is
included in app builds and is not a service-account credential. Before
external Android Google sign-in, register the debug or release signing
certificate fingerprints in Firebase. Review Firebase API-key restrictions
and App Check as part of launch configuration. Cloudflare tokens and service
account keys are secrets and must stay out of the repository.

### Voice (prototype): Cloudflare Realtime

Voice uses Cloudflare Realtime. The controls appear only when the room allows
voice and `GET /api/voice` reports that the Worker has Realtime credentials.

Each user can make **30 attempts to create a voice session per rolling hour**
across all rooms. The Worker reserves a slot before calling Realtime, so an
upstream failure still counts. Requests from nonmembers, rooms with voice
off and deployments without voice configured do not use a slot. At the
limit the Worker returns HTTP 429. Existing sessions can continue, and
each slot becomes available one hour after its reservation.

1. Cloudflare dashboard → Realtime → SFU → create an application. Copy its
   App ID and App Token.
2. Put the App ID in `server/wrangler.jsonc` under `vars` as
   `REALTIME_APP_ID`, and store the token as a secret:
   `cd server && npx wrangler secret put REALTIME_APP_TOKEN`.
   Optional TURN for strict NATs: `REALTIME_TURN_KEY_ID` and the secret
   `REALTIME_TURN_TOKEN`. For `wrangler dev`, put them in `server/.dev.vars`.
3. Deploy after provisioning the Realtime credentials.

Each member publishes one mic track to their own Realtime
session and pulls everyone else's into the same peer connection, closing a
pull when that person leaves. The party room proxies every SFU call so the
token stays in the Worker, and only lets a member drive their own session and
pull tracks from this party. The party socket carries the voice participant list.
Echo and audio routing have not been verified on real phones.

### Push invites (FCM)

Choose friends in the room’s invite sheet and tap Send. Tapping the
notification (or Join on the in-app banner) opens the same join flow as an
invite link. The Worker sends through FCM HTTP v1 with its own OAuth token
(`server/src/fcm.ts`).
When the secret is absent or invalid, the Worker skips pushes and logs the
configuration problem. Party rooms, friend lists and shareable invite links do
not require FCM.

An accepted invitation means the Worker received the request. Delivery
still depends on the push service and the recipient's device. On sign-out
the app tries to remove even registrations whose responses were lost.
Cleanup can miss a registration if the write finishes after removal or if
the phone is offline during sign-out.

1. Firebase console → Project settings → Service accounts → Generate new
   private key (a JSON file). Check Cloud Messaging shows "Firebase Cloud
   Messaging API (V1): Enabled".
2. `cd server && npx wrangler secret put FCM_SERVICE_ACCOUNT < key.json`,
   then delete `key.json`. Never commit it.
3. `npm run deploy` (applies pending migrations, including `0005_push.sql`, and deploys the Worker).
4. Optional: `NOTIFY_FRIENDS_ON_START` = `"true"` in `wrangler.jsonc` also
   tells friends when you start a party (at most once per 30 min).

The app asks for notification permission (Android 13+) the first time you
enter a room. For iOS push delivery, configure an APNs key in Firebase and
enable Push Notifications and Background Modes → Remote notifications in
Xcode. A successful build alone does not verify push delivery.

### Invite links

Sharing a room creates a `https://watch-party.watchparty-f3678.workers.dev/j/<code>`
link. The Worker serves a landing page and room code. Opening the installed app
directly requires platform association configuration. Set Android signing
certificate SHA-256 fingerprints in `ANDROID_CERT_SHA256` and the Apple team
ID in `APPLE_TEAM_ID` in `server/wrangler.jsonc`, then deploy.
Empty Worker values leave the association files without app details, so
recipients can use the landing page and enter the code in the app. The app's
`INVITE_BASE` must match the invite host when using a different domain.

On iOS, `app_links` handles incoming invites. Keep `FlutterDeepLinkingEnabled`
set to `false` and preserve the Google sign-in URL scheme. To enable
[Universal Links](https://docs.flutter.dev/cookbook/navigation/set-up-universal-links)
for a provisioned build, select **Runner → Signing & Capabilities** in Xcode.
Choose a team that supports **Associated Domains**, add that capability and
enter `applinks:watch-party.watchparty-f3678.workers.dev`. Personal teams
can test by entering the room code.

Check that the Worker's `/.well-known/apple-app-site-association` lists
the signed app identifier and `/j/*`. Install the signed build, then tap
an invite from Notes with the app closed and again with it running. Each
tap should open one preview. Check that Google sign-in still returns to
the app. The unsigned CI build checks the packaged link settings only.

### Real-device drift test

The gate for Phase 0 is drift under 0.25 s between phones, including one in
India and one abroad.

1. Install a build on two or more phones and join the same room.
2. The host pastes a YouTube link and plays it for at least 10 minutes. Try
   a seek, a pause and a mobile-data/Wi-Fi switch along the way.
3. On each guest phone, open **Sync stats** from the room header. Review
   absolute drift, the share below 0.25 s, corrections, sample span, gaps,
   clock offset, best ping and voice connection timing.
4. Tap **Copy report** before changing the title or passing the remote.
   The app keeps up to 600 steady-playback samples. The report includes
   the summary and CSV rows (`at_ms,drift_s,corrected,rtt_ms`).

Each guest's 95th percentile of absolute drift must be below 0.25 s.
Use the [phone checklist](docs/phone-test.md) to assess sampling gaps,
network recovery and echo alongside that number.

### Google sign-in on Android (one-time, in the Firebase console)

The app includes Google sign-in. For Android, Firebase must know the app's
signing certificate before Google sign-in can issue an ID token:

1. Get the SHA-1 of the debug key: `cd app/android && ./gradlew signingReport`
   (or `keytool -list -v -keystore ~/.android/debug.keystore -alias androiddebugkey -storepass android`).
2. Firebase console → Project settings → Your apps → the Android app
   `app.watchparty.watch_party` → Add fingerprint → paste the SHA-1.
3. Repeat with the release key's SHA-1 once a release signing key exists.

`firebase_options.dart` and the
web client id in `auth_service.dart` already point at `watch-party-f3678`.

## Implementation and validation status

The [phone test plan](docs/phone-test.md) covers the outstanding device checks. The Phase 0 drift gate is a 95th
percentile below 0.25 seconds on every guest phone during a run that includes
phones in India and abroad. Voice echo and audio routing also need checks on
Android and iPhone. Video bubbles and Apple sign-in remain unimplemented.

Before a public release, complete and verify the relevant environment setup,
including Android signing fingerprints for Google sign-in, invite-link app
association, FCM service-account and APNs configuration for push, and
Cloudflare Realtime credentials for voice. Code being present does not confirm
that these external settings are configured or working.

## Continuous integration

`.github/workflows/ci.yml` checks workflow syntax, server typecheck/tests and a
Worker dry-run bundle, Flutter formatting/analyzer/unit tests, an app-client
integration test against a local Worker and Firebase Auth emulator, and an
Android debug build. The iOS debug build runs for iOS-related pull requests,
pushes and manual runs. CI does not deploy, test real devices, verify external
Firebase or Cloudflare configuration, or establish the Phase 0 drift and
voice checks.
