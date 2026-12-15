# Watch Party

Watch YouTube together on your phones with synced playback, chat, reactions
and optional voice. Companion mode provides a shared countdown for titles
each person plays in their own streaming app.

The Flutter app connects to a Cloudflare Worker. See the
[release roadmap](docs/roadmap.md), [phone test](docs/phone-test.md) and
[original plan](https://claude.ai/artifact/AXadDXuqghyPMQy1xKFjV3).

```
app/      Flutter app (Android + iOS)
server/   Cloudflare Worker: party rooms (Durable Objects), users and parties (D1),
          verifies Firebase Auth ID tokens
```

## How sync works

Each party is one Durable Object holding a single timestamped playback state
`{mediaId, playing, position, refTime, rate, version}`. Clients estimate the
server clock with NTP-style pings over the party WebSocket, compute where
playback *should* be, and seek when they drift by more than 0.25 s. The host
controls playback; the host's player also sends a heartbeat so the room follows
the host through buffering and ads. Host reports carry the server time they were
read at, so the room adds the network delay instead of falling behind the host.
Clients make no corrections until their first ping has measured the clock.
A host who disconnects keeps the role for 20 s, so a phone that briefly drops
off gets it back; after that it passes to the creator, else the earliest joiner.
Protocol: `server/src/protocol.ts`, mirrored in `app/lib/sync/protocol.dart`.

## Run locally

Sign-in is Firebase Auth (Google, and guest via anonymous auth). Locally,
everything runs against the Firebase Auth emulator (Java 21+):

```sh
npx firebase-tools emulators:start --only auth --project demo-watch-party
```

Server (Node 22+):

```sh
cd server
npm install
cp .dev.vars.example .dev.vars        # points the Worker at the Auth emulator
npm run db:migrate:local
npm run dev                           # http://localhost:8787
npm test                              # unit + Workers-runtime integration tests
```

App (Flutter stable):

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
`?ticket=`: a one-time ticket that expires after 60 s, so a token never lands
in a URL or a log. Each user can create 20 parties an hour, and each socket
can send bursts of 40 messages, then 10 a second.

## Deploy

The Worker and D1 database already exist (ids in `wrangler.jsonc`). To ship:

```sh
cd server
npm run deploy    # applies pending D1 migrations (--remote), then deploys
```

`npm run deploy` always migrates first, so a new migration can't be
forgotten. Write migrations so they are safe to apply before the new code is
live (add tables and columns; don't drop or rename what running code uses).

### Firebase app keys

The API keys in `app/lib/firebase_options.dart` are Firebase's public app
identifiers: they ship inside every build, so they are not secrets. They are
locked down in Google Cloud instead: the iOS key only works for bundle
`app.watchparty.watchParty`, the browser key only for the project's Firebase
domains, and each key only for Firebase APIs. The Android key gets restricted
to `app.watchparty.watch_party` plus its SHA-1 once a signing key exists.
App Check (Play Integrity / App Attest) is the next layer, before launch.
Real secrets (Cloudflare tokens, service accounts) never go in the repo.

### Voice (prototype): Cloudflare Realtime

Voice is off until the Worker has Cloudflare Realtime credentials; the app
only shows the voice capsule when `GET /api/voice` says it is on.

1. Cloudflare dashboard → Realtime → SFU → create an application. Copy its
   App ID and App Token.
2. Put the App ID in `server/wrangler.jsonc` under `vars` as
   `REALTIME_APP_ID`, and store the token as a secret:
   `cd server && npx wrangler secret put REALTIME_APP_TOKEN`.
   Optional TURN for strict NATs: `REALTIME_TURN_KEY_ID` and the secret
   `REALTIME_TURN_TOKEN`. For `wrangler dev`, put them in `server/.dev.vars`.
3. Deploy. (The live Worker already has these set.)

How it works: each member publishes one mic track to their own Realtime
session and pulls everyone else's into the same peer connection, closing a
pull when that person leaves. The party room proxies every SFU call so the
token stays in the Worker, and only lets a member drive their own session and
pull tracks from this party; who is in voice travels over the party socket. Not tested yet:
echo and audio routing on real phones (the "voice echo test" below).

### Push invites (FCM)

In a room, the invite sheet lists your friends; checking some and tapping
Send pushes them "<name> invited you to watch <title>". Tapping the
notification (or Join on the in-app banner) opens the same join flow as an
invite link. The Worker sends through FCM HTTP v1 with its own OAuth token
(`server/src/fcm.ts`), so there is no Admin SDK and nothing to pay for.
Until the secret below is set, pushes are skipped (logged once) and
everything else works.

1. Firebase console → Project settings → Service accounts → Generate new
   private key (a JSON file). Check Cloud Messaging shows "Firebase Cloud
   Messaging API (V1): Enabled".
2. `cd server && npx wrangler secret put FCM_SERVICE_ACCOUNT < key.json`,
   then delete `key.json`. Never commit it.
3. `npm run db:migrate:remote` (adds `0005_push.sql`) and `npm run deploy`.
4. Optional: `NOTIFY_FRIENDS_ON_START` = `"true"` in `wrangler.jsonc` also
   tells friends when you start a party (at most once per 30 min).

The app asks for notification permission (Android 13+) the first time you
are in a room. iOS builds, but gets no token until an APNs key is uploaded
(Firebase → Cloud Messaging → Apple app configuration) and the Push
Notifications and Background Modes → Remote notifications capabilities are
on in Xcode.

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

Google sign-in works on iOS and the web as is. On Android, Google only issues
an ID token to apps whose signing certificate Firebase knows:

1. Get the SHA-1 of the debug key: `cd app/android && ./gradlew signingReport`
   (or `keytool -list -v -keystore ~/.android/debug.keystore -alias androiddebugkey -storepass android`).
2. Firebase console → Project settings → Your apps → the Android app
   `app.watchparty.watch_party` → Add fingerprint → paste the SHA-1.
3. Repeat with the release key's SHA-1 once a release signing key exists.

No code or config change is needed afterwards; `firebase_options.dart` and the
web client id in `auth_service.dart` already point at `watch-party-f3678`.

## Phase 0 status

- [x] Party server: rooms, host control, host handover/succession, chat with rate limits
- [x] Accounts: Firebase Auth (guest + Google) verified in the Worker; users and parties in D1
- [x] Flutter: YouTube player kept in sync, clock sync, reconnects, chat
- [ ] Real-device drift test (India + abroad), gate: drift under 0.25 s
- [ ] Voice echo test on Android + iPhone
- [x] Cloudflare Realtime voice prototype with mic controls and peer audio
- [x] Firebase project `watch-party-f3678`: Anonymous + Google sign-in on, Android/iOS apps registered, `firebase_options.dart` filled
- [ ] Add the debug/release SHA-1 fingerprints to the Android app in the Firebase console (needed for Google sign-in on Android)
- [ ] Apple sign-in (needs an Apple developer account)
