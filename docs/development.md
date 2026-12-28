# Run SyncRoom locally

Start the Auth emulator and Worker, then run the app-client integration suite.
The local database and test accounts stay on your computer. This workflow
checks rooms, membership and reconnects without provisioning voice or push
credentials. Interactive app preview needs the additional configuration below.

[Project overview](../README.md) · [Architecture](architecture.md) ·
[Flutter app](../app/README.md) · [Deployment](deployment.md) ·
[Phone testing](phone-test.md) · [Roadmap](roadmap.md)

[Tools](#before-you-start) · [Auth](#1-start-local-authentication) ·
[Worker](#2-start-the-worker-and-local-database) ·
[Integration](#3-run-the-app-client-integration-suite) ·
[App preview](#preview-the-app-on-an-android-emulator) · [Checks](#run-the-checks) ·
[Troubleshooting](#when-setup-stalls)

## Before you start

| Tool | Repository requirement |
| --- | --- |
| Node.js | 22.19.0 or newer for the locked Wrangler dependency. CI uses Node 22. |
| npm | Install the Worker dependencies with `npm ci` and retain `server/package-lock.json`. |
| Flutter | CI pins 3.50.2. The app declares Dart `^3.14.2` in `app/pubspec.yaml`. |
| Java | Java 21 or newer for the Firebase Auth emulator. Android build CI uses Java 17. |
| Android tooling | A configured Android SDK and emulator, or a connected development phone. |
| iOS tooling | macOS and Xcode for iOS builds. Follow the app guide for platform details. |

Start each terminal at the repository root and keep it in the directory
shown for that step. Use `flutter doctor` and
`flutter devices` to check the app toolchain before starting.

## 1. Start local authentication

From the repository root, run the Auth emulator using the project configured
in the local Worker variables.

```sh
npx firebase-tools emulators:start --only auth --project demo-watch-party
```

[firebase.json](../firebase.json) binds Auth to `127.0.0.1:9099` and disables
the emulator UI. Leave the terminal running. Check that the endpoint responds
before moving on.

```sh
curl -f http://127.0.0.1:9099/
```

## 2. Start the Worker and local database

In a second terminal, install the locked dependencies and create the local
variables file. Copy the example once for a new checkout. Preserve any existing
`.dev.vars` when returning to a configured checkout.

```sh
cd server
npm ci
test -f .dev.vars || cp .dev.vars.example .dev.vars
```

The example supplies these values.

```dotenv
FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9099
FIREBASE_PROJECT_ID=demo-watch-party
```

`server/.dev.vars` is ignored by Git. It selects emulator authentication for
local requests. The production Firebase project remains in
[`server/wrangler.jsonc`](../server/wrangler.jsonc).

Apply the local schema, then start the Worker.

```sh
npm run db:migrate:local
npm run dev -- --port 8787 --ip 127.0.0.1 --var HOST_GRACE_MS:4000
```

The migration script uses `--local`. Wrangler keeps its local state under
`server/.wrangler/`. Preserve that directory if you want to retain local users
and rooms between runs. Apply pending local migrations again after pulling a
schema change.

The `HOST_GRACE_MS` override shortens automatic host handover to four seconds
for integration tests. Omit that override when checking the normal 20-second
grace period.

From another terminal, check the Worker.

```sh
curl -f http://127.0.0.1:8787/health
curl -f http://127.0.0.1:8787/api/voice
```

Health should return `{"ok":true}`. Voice reports `{"enabled":false}` when the
local Worker lacks Realtime credentials. The app can still create and join
rooms with that configuration.

## 3. Run the app-client integration suite

Keep the Auth emulator and Worker running from the setup steps. The Worker
must use `HOST_GRACE_MS:4000` for the handover tests. In a third terminal,
install Flutter dependencies and run the suite with host loopback addresses.

```sh
cd app
flutter pub get
WP_API=http://127.0.0.1:8787 \
WP_AUTH_EMULATOR=127.0.0.1:9099 \
flutter test integration_server_test
```

To test Netflix compatibility separately, restart the local Worker with
`--var WATCH_TOGETHER:false` alongside the grace override. Use the same
`WP_API` and `WP_AUTH_EMULATOR` values and set `WP_EXPECT_WATCH_DISABLED=true`
for `flutter test integration_server_test/companion_reports_e2e_test.dart
--name 'paired manual reports'`. The other Netflix tests expect the feature
to be enabled.

The tests create their own `demo-watch-party` emulator guests independently
of the app's Firebase initialization. These are environment variables for the
test process. The `--dart-define` settings used by `flutter run` are separate.
The suite exercises the Dart client against the local Worker and emulator,
including room membership, handover, reconnects and push-token ownership.

## Preview the app on an Android emulator

The test suite creates its own guests under `demo-watch-party`. The app
uses the Firebase project in [firebase_options.dart](../app/lib/firebase_options.dart).
For an interactive preview, the Auth emulator and local Worker must agree
on the project that issues the ID token.

If you use the checked-in app options, stop both local processes first.
Start the **Auth emulator only** from the repository root with the app's
project ID. Keep all test calls local.

```sh
npx firebase-tools emulators:start --only auth --project watch-party-f3678
```

In the Worker terminal, from `server/`, keep the local Auth emulator setting
in `.dev.vars` and override the expected project for this run.

```sh
npm run dev -- --port 8787 --ip 127.0.0.1 --var FIREBASE_PROJECT_ID:watch-party-f3678
```

> [!NOTE]
> A local guest created under this project ID reached `/api/me` on the
> Worker. The Flutter sign-in screen still needs a check on an Android
> emulator. Restore the demo commands in steps 1 and 2 before running the
> integration suite again.

For an Android emulator, forward the API port to the computer with Android
Debug Bridge. Start with one selected emulator. If several devices are
connected, supply `adb -s EMULATOR_SERIAL` for the forwarding command and
select the matching Flutter device.

```sh
adb reverse --no-rebind tcp:8787 tcp:8787
```

In a third terminal, run the app with the forwarded API endpoint and the
Auth emulator's host address.

```sh
cd app
flutter pub get
flutter run \
  --dart-define=API_BASE=http://127.0.0.1:8787 \
  --dart-define=AUTH_EMULATOR=10.0.2.2:9099
```

If several devices are available, choose one with `flutter run -d DEVICE_ID`
and the same defines. An iOS simulator running on the host can use
`127.0.0.1` for both endpoints without ADB forwarding.

The Android emulator also provides `10.0.2.2` to reach the host, and the app's
default API URL uses that address. The Worker's emulator-token guard accepts
only `localhost`, `127.0.0.1` and `[::1]` request hosts. Forwarding the API port
and explicitly setting the loopback URL keeps the request within that guard.
The pinned Firebase Auth plugin maps loopback Auth emulator hosts to
`10.0.2.2` on Android, so this recipe targets an Android emulator. For physical
phone tests, use the deployed Worker and Firebase authentication described in
[deployment](deployment.md).

After aligning the local configuration, sign in as a guest, create a room and
join it from a second client. Check that both see the same members and
that the guest follows the host’s playback changes. Remove the forwarding
rule you added when you finish.

```sh
adb reverse --remove tcp:8787
```

### App settings at build time

These values come from `String.fromEnvironment`. Restart the app with the
defines supplied to change them.

| Define | Purpose | Default |
| --- | --- | --- |
| `API_BASE` | Worker HTTP endpoint used by the API client | `http://10.0.2.2:8787` |
| `AUTH_EMULATOR` | Firebase Auth emulator as `host:port` | Empty, using Firebase Auth |
| `INVITE_BASE` | Host used to generate and accept invite links | `https://watch-party.watchparty-f3678.workers.dev` |
| `GOOGLE_SERVER_CLIENT_ID` | Web OAuth client ID used by Google sign-in | The public client ID for `watch-party-f3678` |

The preview command changes API calls and the Auth endpoint. Shared links still
use the default invite host unless you also supply `INVITE_BASE`. For deployed
invite handling, align the invite host with Android and iOS associations as
described under [Invite links](deployment.md#invite-links).

For request limits, single-use tickets and voice allocation, see
[the architecture guide](architecture.md#limits-that-affect-debugging).

## Run the checks

### Worker

From `server/`, run the same typecheck, tests and dry-run bundle used in CI.

```sh
npm run typecheck
npm test
npx wrangler deploy --dry-run --outdir dist
```

`npm test` runs Vitest with the Cloudflare Workers test plugin. Its configuration
disables remote bindings, loads test migrations and supplies test-only voice
credentials. These tests use local runtime fixtures. The app-client integration
suite is the check that needs the separately running Auth emulator and Worker.

For a focused Worker test, pass its path through the existing test script.

```sh
npm test -- test/voice.test.ts
```

### Flutter

From `app/`, run the app gate.

```sh
dart format --output=none --set-exit-if-changed lib test integration_server_test
flutter analyze --fatal-infos
flutter test test --coverage
```

If formatting fails, run `dart format lib test integration_server_test` and
review the changes. Coverage is written to `app/coverage/lcov.info`.

For example, run just the voice timing tests while debugging a slow join.

```sh
flutter test test/voice_timing_test.dart
```

### Mobile sharing

The Flutter suite exercises review, dismissal, replacement, expiry and
account changes with a simulated platform channel. After building the
[Android debug APK](deployment.md#build-an-app-for-phone-testing) with
Java 17, run the receiver and manifest tests from `app/android/`.

```sh
./gradlew :app:testDebugUnitTest --max-workers=3
```

On macOS, follow the [Swift and project checks](../app/ios/NetflixShare/README.md#check-locally).
The project test exercises both configurations in a temporary copy. Use
the [device checklist](phone-test.md#receive-a-netflix-link) to test the
actual share sheets and Netflix payloads.

## When setup stalls

| What you see | What to check |
| --- | --- |
| Wrangler fails before the server starts | Check `node --version`, then install from `server/package-lock.json` with `npm ci`. |
| The Auth emulator exits at startup | Check Java availability and the emulator terminal output. Port 9099 must be available. |
| Guest sign-in works but API requests return HTTP 401 | Match the token's Firebase project with Worker `FIREBASE_PROJECT_ID` and use a local request URL. The integration suite uses `demo-watch-party`, while the checked-in app options use `watch-party-f3678`. |
| The app cannot reach the Worker on Android | Confirm `/health` on the computer, check `adb reverse --list` for the emulator and restart with the loopback `API_BASE`. |
| A request fails with a missing table or column | Apply local migrations from `server/` using `npm run db:migrate:local`, then retry. |
| Integration host handover is too slow | Start the Worker with `--var HOST_GRACE_MS:4000`. |
| Voice controls are absent | Check the room's voice setting and `/api/voice`. Provision local voice credentials only when testing Realtime. |
| Push notifications do not arrive | Emulator and unit tests do not establish delivery. Follow the FCM and APNs setup in the deployment guide and test on devices. |
| An invite opens the browser | Check the invite host, signed app and association files using the deployment guide. The landing page's room code still provides a join path. |

## Before opening a pull request

Run the relevant focused checks while editing, then the full gates for the
components you changed. CI also checks workflow syntax, builds an Android
debug APK and conditionally builds iOS. See the
[CI reference](deployment.md#what-ci-verifies) for artifact names and limits.

Include a short description of the behavior, how you checked it and any phone
checks still outstanding. Use [architecture](architecture.md) to locate the
owning layer and [the roadmap](roadmap.md) to keep release work connected to
its acceptance criteria.
