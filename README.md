# Watch Party

Watch YouTube together, in sync, each on your own phone, with chat (voice next).

Flutter app on top of an all-Cloudflare backend. Architecture and roadmap:
[plan doc](https://claude.ai/artifact/AXadDXuqghyPMQy1xKFjV3).

```
app/      Flutter app (Android + iOS)
server/   Cloudflare Worker: party rooms (Durable Objects), accounts (Better Auth + D1)
```

## How sync works

Each party is one Durable Object holding a single timestamped playback state
`{mediaId, playing, position, refTime, rate, version}`. Clients estimate the
server clock with NTP-style pings over the party WebSocket, compute where
playback *should* be, and seek when they drift by more than 0.25 s. The host
controls playback; the host's player also sends a heartbeat so the room follows
the host through buffering and ads. Protocol: `server/src/protocol.ts`, mirrored
in `app/lib/sync/protocol.dart`.

## Run locally

Server (Node 22+):

```sh
cd server
npm install
cp .dev.vars.example .dev.vars        # set BETTER_AUTH_SECRET
npm run db:migrate:local
npm run dev                           # http://localhost:8787
npm test                              # unit + Workers-runtime integration tests
```

App (Flutter stable):

```sh
cd app
flutter pub get
flutter run --dart-define=API_BASE=http://10.0.2.2:8787   # Android emulator
flutter test test                                           # unit tests
WP_API=http://127.0.0.1:8787 flutter test integration_server_test   # against a running server
```

Sign-in is guest-only for now (a display name). Google and Apple sign-in are
wired on the server (`POST /api/auth/sign-in/social` with an ID token) and need
OAuth client IDs set as Worker secrets.

## Deploy (when ready)

```sh
cd server
npx wrangler d1 create watch-party          # put the id in wrangler.jsonc
npx wrangler secret put BETTER_AUTH_SECRET
npm run db:migrate:remote
npm run deploy
```

Set `ALLOW_GUESTS` to `"false"` in production once Google/Apple sign-in is live,
if guests shouldn't be allowed.

## Phase 0 status

- [x] Party server: rooms, host control, host handover/succession, chat with rate limits
- [x] Accounts: Better Auth on Workers + D1, bearer tokens, guest sign-in
- [x] Flutter: YouTube player kept in sync, clock sync, reconnects, chat
- [ ] Real-device drift test (India + abroad), gate: drift under 0.25 s
- [ ] Voice echo test on Android + iPhone
- [ ] Cloudflare Realtime voice prototype (port of Cloudflare's video-room example)
- [ ] Google / Apple sign-in in the app
