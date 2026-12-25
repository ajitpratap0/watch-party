# Deploy and configure SyncRoom

Deploy the Worker and its database changes before distributing an updated app.
Then verify the signed app against the same Firebase project and invite host.
Voice, push and platform links each need their own configuration and a device
check.

[Project overview](../README.md) · [Local development](development.md) ·
[Architecture](architecture.md) · [Flutter app](../app/README.md) ·
[Phone testing](phone-test.md) · [Roadmap](roadmap.md)

[Worker](#apply-migrations-and-publish-the-worker) ·
[Sign-in](#firebase-and-google-sign-in) · [Voice](#configure-voice) ·
[Push](#configure-push-invites) · [Invites](#invite-links) ·
[Builds](#build-an-app-for-phone-testing) · [CI](#what-ci-verifies)

## Prepare the target environment

The deployment target is defined in
[`server/wrangler.jsonc`](../server/wrangler.jsonc). Review its Worker name,
`DB` binding, database name and ID, Durable Object binding and Firebase project
before deploying. The checked-in database name is `watch-party`, and the
Firebase project is `watch-party-f3678`.

| Setting | Where it belongs | What uses it |
| --- | --- | --- |
| `FIREBASE_PROJECT_ID` | Worker `vars` | Firebase token verification |
| `REALTIME_APP_ID` | Worker `vars` | Cloudflare Realtime SFU application |
| `REALTIME_APP_TOKEN` | Worker secret | SFU API authorization |
| `REALTIME_TURN_KEY_ID` | Optional Worker `vars` | TURN credentials for restrictive networks |
| `REALTIME_TURN_TOKEN` | Optional Worker secret | TURN credential generation |
| `FCM_SERVICE_ACCOUNT` | Worker secret containing service-account JSON | FCM HTTP v1 sends |
| `NOTIFY_FRIENDS_ON_START` | Worker `vars`, `"true"` or `"false"` | Optional party-start notifications |
| `ANDROID_CERT_SHA256` | Worker `vars`, comma-separated signing fingerprints | Android App Links association |
| `APPLE_TEAM_ID` | Worker `vars`, ten-character developer team ID | iOS Universal Links association |

Use Cloudflare authentication authorized for the intended Worker and D1
database. Keep account tokens, service-account keys and signing material out
of source control. The Firebase client configuration in the app contains
public app identifiers and is included in builds.

Keep `FIREBASE_AUTH_EMULATOR_HOST` in local `server/.dev.vars`. Production
requests verify Firebase tokens against Google's public keys and the configured
project's audience and issuer. The Worker needs no Firebase service-account
secret for this verification.

## Apply migrations and publish the Worker

From the repository root, install the locked server dependencies and run the
local quality checks before a deployment.

```sh
cd server
npm ci
npm run typecheck
npm test
npx wrangler deploy --dry-run --outdir dist
```

The deploy command applies pending migrations to remote D1 and publishes the
Worker only after that step succeeds.

```sh
npm run deploy
```

[`server/package.json`](../server/package.json) defines this as
`wrangler d1 migrations apply watch-party --remote && wrangler deploy`. It
changes the configured production database. Confirm that target before running
it. The local migration command in [development](development.md) uses a
separate local database.

The migration history is cumulative.

| Migration | Adds |
| --- | --- |
| [0001_user.sql](../server/migrations/0001_user.sql) | Signed-in user profiles |
| [0002_party.sql](../server/migrations/0002_party.sql) | Persistent party records |
| [0003_socket_ticket.sql](../server/migrations/0003_socket_ticket.sql) | Expiring, single-use WebSocket tickets |
| [0004_friends.sql](../server/migrations/0004_friends.sql) | Friend codes and friendships |
| [0005_push.sql](../server/migrations/0005_push.sql) | Device registrations and notification throttles |
| [0006_voice_session_log.sql](../server/migrations/0006_voice_session_log.sql) | Per-user voice session allocation quota |
| [0007_party_creation_key.sql](../server/migrations/0007_party_creation_key.sql) | Idempotent room creation and original room options |

Migration `0007` must be applied before the updated Worker handles room-creation
retries. The same user and creation key can retrieve the original room even if
the first attempt filled the hourly quota. Reusing that key with different
room settings returns HTTP 409. An older Worker can create another room on a
retry.

Write schema changes so the previous Worker can continue running while
migrations apply. A migration may already have completed if the subsequent
publish fails. Inspect the deployment output and the schema change before
choosing how to recover.

After deployment, check the intended host.

```sh
curl -f https://watch-party.watchparty-f3678.workers.dev/health
curl -f https://watch-party.watchparty-f3678.workers.dev/api/voice
```

Health should return `{"ok":true}`. The voice endpoint reports whether the
Worker has both SFU settings. Create and join a room with an installed app to
check authenticated requests, database access and the party socket together.

## Firebase and Google sign-in

The app implements Google and anonymous guest sign-in. Enable the providers
you intend to use in the Firebase project's Authentication settings.
[`firebase_options.dart`](../app/lib/firebase_options.dart) and the default
Google web OAuth client in
[`auth_service.dart`](../app/lib/auth/auth_service.dart) refer to
`watch-party-f3678`.

For a different Firebase project, align the app's Firebase configuration,
Worker `FIREBASE_PROJECT_ID`, Android Google sign-in web client ID and iOS
Google client settings. The Android web client ID can be supplied using
`--dart-define=GOOGLE_SERVER_CLIENT_ID=...`.

### Register the Android signing certificate

From `app/android/`, inspect the signing report.

```sh
./gradlew signingReport
```

In Firebase, open **Project settings → Your apps**, select Android app
`app.watchparty.watch_party` and add the SHA-1 fingerprint for the certificate
that signs the installed build. Repeat for the release certificate when one
is provisioned. A locally built debug APK and the CI phone-test APK can use
different certificates.

The debug keystore can also be inspected directly.

```sh
keytool -list -v \
  -keystore ~/.android/debug.keystore \
  -alias androiddebugkey \
  -storepass android
```

Use SHA-1 for this Google sign-in setup and SHA-256 for the Android invite-link
association below. Review Firebase API-key restrictions and App Check as part
of launch configuration. Apple sign-in remains on the [roadmap](roadmap.md).

## Configure voice

Voice is a Cloudflare Realtime SFU prototype. A room must allow voice, and
`GET /api/voice` must report `enabled` as true, before the controls appear.
An enabled flag confirms that credentials are present. A successful call
also requires valid credentials, room membership, microphone permission and
working connectivity to Realtime.

1. In Cloudflare's Realtime SFU dashboard, create an application and obtain
   its App ID and App Token.
2. Set `REALTIME_APP_ID` in the Worker `vars` in `server/wrangler.jsonc`.
3. From `server/`, store the App Token with Wrangler's secret prompt.

```sh
npx wrangler secret put REALTIME_APP_TOKEN
```

For optional TURN support, configure `REALTIME_TURN_KEY_ID` in the Worker
variables and store its token separately.

```sh
npx wrangler secret put REALTIME_TURN_TOKEN
```

Publish configuration changes with `npm run deploy`. For local Realtime
development, put the corresponding values in `server/.dev.vars`.

Each member publishes one microphone track to their own Realtime session and
pulls other participants into the same peer connection. The Worker proxies
SFU operations, enforces session ownership and limits remote tracks to the
current party. The participant list travels over the party socket.

Each user can reserve 30 voice session creation attempts per rolling hour
across all rooms. The reservation happens before the upstream call, so an
upstream failure still uses a slot. Nonmembers, voice-disabled rooms and
deployments without voice configured consume no slot. At the limit, new
allocations receive HTTP 429. Existing sessions can continue. Each reservation
expires one hour after it was made.

Plan repeated device tests around that quota. Follow the
[phone voice checks](phone-test.md#2-voice-and-network-recovery) for echo, routing, reconnection and
microphone release, and record the build and network used for each result.

## Configure push invites

Push uses FCM HTTP v1 through
[`server/src/fcm.ts`](../server/src/fcm.ts). The Worker needs a Firebase
service-account JSON secret authorized to send for the intended project.

1. In Firebase **Project settings → Service accounts**, obtain an approved
   service-account JSON key for this deployment.
2. Check that the Firebase Cloud Messaging API V1 is enabled in Cloud Messaging.
3. From `server/`, upload the JSON through Wrangler using the key file's actual
   path.

```sh
npx wrangler secret put FCM_SERVICE_ACCOUNT < /path/to/key.json
```

Remove the temporary key file after provisioning, following your credential
handling policy. Keep it outside the checkout. Deploy the Worker with
`npm run deploy`, which includes pending push migration `0005`.

Set `NOTIFY_FRIENDS_ON_START` to `"true"` in the Worker variables to also notify
friends when a user starts a party. Those notifications are limited to once
per host per 30 minutes. Explicit friend invites use push when FCM is
configured regardless of that optional flag.

### Verify a notification on each platform

The app requests notification permission the first time a user enters a room.
Android 13 and newer require runtime permission. The Android app and Worker
use the `party_invites` notification channel.

For iOS, configure an APNs key in Firebase. In Xcode, enable **Push
Notifications** and **Background Modes → Remote notifications** for the
signed app. Complete provisioning for the target team and install the build.

With two accepted friends signed in, enter a room on the sending phone, select
the recipient in the invite sheet and tap **Send**. On the recipient, tapping
the notification or **Join** on the foreground banner should open the room's
join flow. Check both a running app and a closed app.

Use a distinctive test name and room title. Check an explicit invite and,
if enabled, a party-start alert. With previews visible, check the lock screen
and the foreground banner. The message should say **You’re invited to a
watch party** or **A watch party has started**, followed by **Open SyncRoom
to join.** Neither should show a person’s name, room title, code or link.
If Android or iOS hides the message, record the check as inconclusive.

The [payload tests](../server/test/push.test.ts) check what the Worker sends.
Routing data carries the link and code so a tap can open the right preview.
Keep raw payloads out of screenshots and test reports.

If **Invite friends** says notifications are unavailable, share the link or
code. The Worker checks room access and friendship first. It returns HTTP
503 with `push_unavailable` if it cannot parse the service account, a required
field is missing or blank, or the signing key cannot be imported. This leaves
the invite quota and automatic start-alert interval available for a retry.
Check the binding on the active version. Keep credentials out of logs.

A 200 response counts requested recipients. Google authorization, provider
acceptance and delivery happen in the background. A phone can register
successfully while sending is unavailable. Record what arrived on the
recipient device separately from the sender's response.

Sign-out attempts to unregister device tokens, including registrations whose
responses were lost. Cleanup can miss a registration if a write finishes after
removal or the phone is offline during sign-out. Include account switching
and sign-out in device verification.

## Invite links

The default shared URL is
`https://watch-party.watchparty-f3678.workers.dev/j/<code>`. The Worker serves
the landing page, room code and platform association files. With empty
association settings, recipients can use the page and enter the code in the
app.

For a preview privacy check, use a disposable room with a distinctive
name. Inspect the share sheet, browser page and link metadata before
sending anything. The URL and manual fallback contain the code. The
page title and social tags should contain neither the code nor room or
creator names. Check for `Cache-Control: no-store` on the page.

Try the current and previous app against the updated Worker. Switch the
room from a companion service to YouTube. Each preview should show the
current service and room settings. After joining, check the actual video,
host and roster. An older app may still put the room name in outgoing
messages. A deployment cannot retract existing messages or cached cards.

### Android App Links

The checked-in `ANDROID_CERT_SHA256` in `server/wrangler.jsonc` identifies
the CI phone-test signer for the private beta. Deploying this setting lets
Android verify invite links for builds signed with that certificate and
the package name below. A debug build signed locally may use a different key.

Before distributing through Play, add the Play app signing certificate’s
SHA-256 fingerprint. Separate fingerprints with commas while both builds
need access. Remove the phone-test fingerprint when the beta ends.

After deployment, inspect the association file.

```sh
curl -f https://watch-party.watchparty-f3678.workers.dev/.well-known/assetlinks.json
```

It should identify package `app.watchparty.watch_party` and the expected
fingerprints. Empty or malformed certificate settings produce an empty
association list. Install the matching signed build and tap an invite to check
that the app opens its preview.

### iOS Universal Links

Set `APPLE_TEAM_ID` to the provisioning team's ten-character ID and deploy.
In Xcode, open **Runner → Signing & Capabilities**, choose a team supporting
**Associated Domains**, add that capability and enter
`applinks:watch-party.watchparty-f3678.workers.dev`. Personal teams can test
the app by entering the room code.

Keep `FlutterDeepLinkingEnabled` set to `false` in the built app's `Info.plist`
so `app_links` handles incoming invites. Preserve the Google sign-in callback
URL scheme as well.

```sh
curl -f https://watch-party.watchparty-f3678.workers.dev/.well-known/apple-app-site-association
```

The file should list the signed app identifier
`TEAM_ID.app.watchparty.watchParty` and `/j/*`. Install the provisioned build
and tap an invite from Notes with the app closed, then with it running. Each
tap should open one preview. Check that Google sign-in still returns to the
app afterward.

### Use another domain

Set `INVITE_BASE` when building the app and serve the landing pages and
association files from that host. Update the host in
[`AndroidManifest.xml`](../app/android/app/src/main/AndroidManifest.xml) and
the iOS Associated Domains capability. If the API also moves, set `API_BASE`
to its Worker endpoint. An app build define alone does not change the
platform's associated hosts.

## If a smoke check fails

| Symptom | Next check |
| --- | --- |
| `/health` succeeds but signed-in API calls return HTTP 401 | Match the app's Firebase project and the Worker's `FIREBASE_PROJECT_ID`. Production app builds should omit `AUTH_EMULATOR`. |
| Google sign-in fails on one Android build | Compare that build's signing SHA-1 with the fingerprints registered in Firebase. Local and CI debug builds can use different keys. |
| Voice is hidden | Check the room's voice setting and `/api/voice`, then confirm both Realtime settings are configured. |
| Voice allocation returns HTTP 429 | Wait for a reservation to expire. Repeated taps do not clear the hourly quota. |
| A deployment reports a missing table or column | Check the target database and the migration step's output, including `0006` for voice and `0007` for creation retries. |
| Invites stay in the browser | Inspect the association file for the installed app's signing identity and check the build's invite host. Use the room code while resolving association. |
| Invite returns `push_unavailable` | Check the deployed Worker’s service account and signing key. Link and code sharing still work. |
| An invite request succeeds but no notification arrives | Check provider authorization, token registration, notification permission and the recipient's platform setup. Check APNs provisioning on iOS. |
| A custom-domain invite opens no preview | Align `INVITE_BASE`, Android's manifest host, iOS Associated Domains and the host serving association files. |

## Install a test build

**Android** — Open a successful [CI run on main](https://github.com/ajitpratap0/watch-party/actions/workflows/ci.yml?query=branch%3Amain).
Check the commit you want, download `watch-party-debug-apk` from the run’s
artifacts and unzip it. The archive contains `app-debug.apk`. The workflow
keeps the artifact for 14 days. If it has expired, build from the same
revision using the commands below.

For a development phone with debugging enabled, run these commands from
the extracted folder. Replace `DEVICE_ID` with the entry for that phone.

```sh
adb devices -l
adb -s DEVICE_ID install -r app-debug.apk
```

Keep the phone unlocked and accept the install prompt if it appears.
The update keeps existing app data when the signatures match. If Android
reports a signature conflict, get a build signed with the same key. Removing
the old app can erase local settings and access to a guest account.

**iPhone** — Ask the project’s iOS developer for a signed build or follow
the Xcode steps below. The CI build checks compilation and URL settings.
You need a signing team and provisioning profile to run the app on a phone.

Once installed, [start a party with a friend](watch-together.md). If you
are testing a release, use the [phone checklist](phone-test.md).

## Build an app for phone testing

From `app/`, install dependencies and build against the deployed Worker. Keep
`AUTH_EMULATOR` unset for these builds.

```sh
flutter pub get
flutter build apk --debug \
  --dart-define=API_BASE=https://watch-party.watchparty-f3678.workers.dev \
  --dart-define=INVITE_BASE=https://watch-party.watchparty-f3678.workers.dev
```

The APK is written to `app/build/app/outputs/flutter-apk/app-debug.apk`.
Follow [the Flutter app guide](../app/README.md) for platform work.

Android CI can use the fixed phone-test key supplied by
`ANDROID_TEST_KEYSTORE_B64` and `ANDROID_TEST_KEYSTORE_PASSWORD`. The workflow
exposes the key through `WP_TEST_KEYSTORE` and
`WP_TEST_KEYSTORE_PASSWORD`, and Gradle uses alias `watchparty-test`. Local
debug builds fall back to the debug key. The checked-in release build also
uses debug signing, so provision release signing before store distribution.

The CI iOS command is an unsigned build check.

```sh
flutter build ios --debug --no-codesign \
  --dart-define=API_BASE=https://watch-party.watchparty-f3678.workers.dev \
  --dart-define=INVITE_BASE=https://watch-party.watchparty-f3678.workers.dev
```

For a connected iPhone, open the [Runner workspace](../app/ios/Runner.xcworkspace/)
in Xcode. Select the **Runner** target, open **Signing & Capabilities** and
choose the team that provisions `app.watchparty.watchParty`. Confirm that
the app identity matches Firebase. Check the [invite entitlement](#ios-universal-links)
and [push configuration](#configure-push-invites) if you plan to test those flows.

With signing configured, use the [connected phone command](phone-test.md#run-a-connected-development-phone)
with the iPhone’s Flutter device ID. Keep the Worker and invite host aligned
with the Android build. Verify sign-in and room entry on both phones.

## What CI verifies

The [CI workflow](../.github/workflows/ci.yml) runs on pull requests, pushes to
`main` and manual dispatches. It pins Flutter 3.50.2 and uses Node 22.

| Job | Checks or produces |
| --- | --- |
| Detect changes | Decides whether a pull request needs an iOS build |
| Lint workflows | GitHub Actions syntax through actionlint |
| Server | Typecheck, Vitest and Worker dry-run bundle |
| App | Dart formatting, analyzer with fatal infos, unit tests and coverage |
| End-to-end | Dart app client against a local Worker and Firebase Auth emulator |
| Android | Debug APK using the configured phone-test Worker and optional test signing key |
| iOS | Unsigned debug build and packaged invite/Google callback settings |
| CI passed | Aggregates job results for the required check |

iOS runs for pull requests changing iOS files, app pubspec files, Firebase
options or the CI workflow. It also runs on `main` pushes and manual runs.
The workflow selects Xcode `latest-stable` on `macos-15-intel` for that job.

The `API_BASE` repository variable controls the phone-test Worker used by
Android and iOS builds. Its default is the checked-in Worker host. Both build
defines use that value.

| Artifact | Retention |
| --- | --- |
| `watch-party-debug-apk` | 14 days |
| `app-coverage` containing `lcov.info` | 7 days |
| `e2e-logs` on integration failure | 7 days |

CI does not deploy the Worker. External Firebase and Cloudflare settings,
signed app capabilities, notification delivery and real-device playback need
their own checks.

## Verify the release on phones

Run the [phone test plan](phone-test.md) with the actual build and deployment.
Include guest and Google sign-in, invite links, friend invites, network changes
and voice cleanup. Save the report before changing title or handing over the
remote.

The Phase 0 playback gate requires each guest's 95th percentile of absolute
drift to stay below 0.25 seconds during a run including phones in India and
abroad. Play YouTube for at least ten minutes, including seeks, pauses and
Wi-Fi/mobile-data changes. In **Sync stats**, inspect sample span and gaps,
clock offset, ping, corrections and voice timings, then use **Copy report**.
The report holds up to 600 steady-playback samples and includes CSV rows with
`at_ms,drift_s,corrected,rtt_ms`.

Use the [roadmap](roadmap.md) for the remaining release criteria and keep
device evidence alongside the build being evaluated.
