# Deploy and configure Yapcorn

**For Yapcorn Beta, start with the [isolated Android preflight](#private-android-beta-preflight).**
The default Worker, database, Google sign-in, voice, push and phone build
instructions below target production. Keep the two environments separate.

For a production release, deploy the Worker and its database changes before
distributing the updated app. Verify the signed app against the same Firebase
project and invite host. Check voice, push and platform links on devices.

[Project overview](../README.md) · [Local development](development.md) ·
[Architecture](architecture.md) · [Flutter app](../app/README.md) ·
[Phone testing](phone-test.md) · [Roadmap](roadmap.md)

[Worker](#apply-migrations-and-publish-the-worker) ·
[Sign-in](#firebase-and-google-sign-in) · [Voice](#configure-voice) ·
[Push](#configure-push-invites) · [Invites](#invite-links) ·
[Builds](#build-an-app-for-phone-testing) · [CI](#what-ci-verifies)

## Prepare the target environment

The production deployment target is defined in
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
| `WATCH_TOGETHER` | Optional Worker `vars`, defaults to enabled | Set to `"false"` to disable Netflix check-ins, pause requests and the longer start |
| `POLICY_PUBLISHER`, `SUPPORT_EMAIL` | Worker `vars`, unset until launch | Owner named on the [policy pages](play-store.md#policy-pages) |
| `ANDROID_CERT_SHA256` | Worker `vars`, comma-separated signing fingerprints | Android App Links association |
| `APPLE_TEAM_ID` | Worker `vars`, ten-character developer team ID | iOS Universal Links association |

Roll out the compatible Worker before the updated mobile clients. The
Netflix controls appear when the socket welcome advertises
`watchTogether: true`. To roll back, set `WATCH_TOGETHER` to `"false"` in
the Worker environment and reconnect test clients. Confirm that the
short countdown, room clock and manual reports still work. This feature
adds no database migration or notification permission.

Use Cloudflare authentication authorized for the intended Worker and D1
database. Keep account tokens, service-account keys and signing material out
of source control. The Firebase client configuration in the app contains
public app identifiers and is included in builds.

Keep `FIREBASE_AUTH_EMULATOR_HOST` in local `server/.dev.vars`. Production
requests verify Firebase tokens against Google's public keys and the configured
project's audience and issuer. The Worker needs no Firebase service-account
secret for this verification.

## Apply migrations and publish the Worker

**Production only.** The default deploy script migrates `watch-party` and
publishes the production Worker. From the repository root, install the locked
server dependencies and run the local quality checks before deployment.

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
`wrangler d1 migrations apply watch-party --remote && wrangler deploy`, with
the address for [server error reports](#server-error-reports). It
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
| [0008_safety.sql](../server/migrations/0008_safety.sql) | Blocks, reports and recently deleted account IDs |

Migration `0007` must be applied before the updated Worker handles room-creation
retries. The same user and creation key can retrieve the original room even if
the first attempt filled the hourly quota. Reusing that key with different
room settings returns HTTP 409. An older Worker can create another room on a
retry.

Migration `0008` must also be applied first: the updated Worker reads its
tables on sign-in and when anyone opens a room.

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

The production app supports Google and anonymous guest sign-in. Enable the
providers you intend to use in the production project's Authentication settings.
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
that signs the installed build. For local testing, check the development
machine's debug certificate. Skip the CI runner's temporary certificate.
Repeat for the release certificate when one is provisioned.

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

For iOS, the Release target requests production push notifications. The app
declares background fetch and remote notifications for [Firebase messaging](https://firebase.google.com/docs/cloud-messaging/flutter/client).
The Apple team must enable push for the app ID, authorize the provisioning
profile and configure APNs in Firebase. Check the exported app before installation.

With two accepted friends signed in, enter a room on the sending phone, select
the recipient in the invite sheet and tap **Send**. On the recipient, tapping
the notification or **Join** on the foreground banner should open the room's
join flow. Check both a running app and a closed app.

Use a distinctive test name and room title. Check an explicit invite and,
if enabled, a party-start alert. With previews visible, check the lock screen
and the foreground banner. The message should say **You’re invited to a
watch party** or **A watch party has started**, followed by **Open Yapcorn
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

## Netflix sharing on iPhone

The standard Runner build supports manual entry and pasted links. Embedding
the share extension requires an approved [App Group](https://developer.apple.com/documentation/xcode/configuring-app-groups)
for Runner and NetflixShare. Use the [opt-in build steps](../app/ios/NetflixShare/README.md)
in a disposable build checkout. Verify both signed products, including
push and Universal Links on Runner Release. Check the normal build first
and repeat the [phone checklist](phone-test.md#receive-a-netflix-link)
on the opted-in build. The extension requires no Worker deployment.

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

The production Worker's `ANDROID_CERT_SHA256` setting in `server/wrangler.jsonc` lists
the signing certificate fingerprints for Android App Links. Check that
the installed app's package name and signing certificate match the deployed
association file. A local debug build may use a different key.

Before distributing through Play, add the Play app signing certificate’s
SHA-256 fingerprint. Separate fingerprints with commas while multiple
approved builds need access. Omit temporary CI certificates. Keep the
isolated beta certificate off this host.

After deployment, inspect the association file.

```sh
curl -f https://watch-party.watchparty-f3678.workers.dev/.well-known/assetlinks.json
```

It should identify package `app.watchparty.watch_party` and the expected
fingerprints. Empty or malformed certificate settings produce an empty
association list. Install the matching signed build and tap an invite to check
that the app opens its preview.

### iOS Universal Links

The Runner Release target requests `applinks:watch-party.watchparty-f3678.workers.dev`
in [Runner.entitlements](../app/ios/Runner/Runner.entitlements). Debug and
Profile builds can still use a room code. Confirm that the approved Apple team
and profile authorize **Associated Domains** and production push. The deployed
Worker needs the matching ten-character `APPLE_TEAM_ID`.

On a Mac, check the exported, signed device app from the repository root.
Use the team ID from the approved release record and the HTTPS invite origin.

```sh
python3 -B .github/scripts/check_ios_candidate.py \
  --app "$EXPORTED_APP" --team-id "$APPLE_TEAM_ID" --invite-origin "$INVITE_BASE"
```

This checks the signature, bundle and team, push environment, invite host,
Google callback, messaging modes and reporting defaults. It assumes the
team ID is the app ID prefix. A successful result leaves profile validity,
the distribution channel, APNs delivery and real link routing to verify.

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

For a production domain change, set `INVITE_BASE` when building the app and
serve the landing pages and association files from that host. Update the
production `linkHost` in [Gradle](../app/android/app/build.gradle.kts), which
supplies `inviteHost` to the [manifest](../app/android/app/src/main/AndroidManifest.xml),
and the iOS Associated Domains capability. If the API also moves, set
`API_BASE` to its Worker endpoint. An app build define alone does not change
the platform's associated hosts.

Review the matching package's host in `INVITE_DATA` in
[`check_beta_apk.py`](../.github/scripts/check_beta_apk.py) and update its
[test fixtures](../.github/scripts/test_check_beta_apk.py) in the same change.
The isolated Android build pins both origins to staging.

## Handle reports and deletion requests

Set `SUPPORT_EMAIL` in [`wrangler.jsonc`](../server/wrangler.jsonc) to a public
address. Until then `/delete-account` says that email requests aren't
available, which doesn't meet Google Play's account deletion rule.

Reports don't notify anyone. Read the newest ones from `server/`:

```sh
npx wrangler d1 execute watch-party --remote --command \
  "SELECT datetime(created_at / 1000, 'unixepoch') AS at, * FROM report ORDER BY created_at DESC LIMIT 20"
```

Read `child_safety` reports first. To stop an account, disable its user ID in
the Firebase console under Authentication. A sign-in token it already has can
keep working for up to an hour.

For a deletion request by email, confirm that it comes from the account's
owner. Google accounts must write from the account's address. A friend code
alone doesn't prove who a guest is, because friends know it too, so ask for a
detail that only the owner would have, such as their room names. Then:

1. Note the user ID, then disable the user in the Firebase console.
2. Queue the deletion from `server/`. Don't delete their `user` or `party` rows
   by hand: without them nothing can find and wipe their rooms.

   ```sh
   npx wrangler d1 execute watch-party --remote --command \
     "INSERT INTO deleted_account (id, deleted_at) VALUES ('<user id>', unixepoch() * 1000) ON CONFLICT(id) DO UPDATE SET deleted_at = excluded.deleted_at"
   ```

   This shuts out any token they still have. The daily job at 03:17 UTC then
   runs the same deletion as the app: it ends and wipes their rooms, then
   deletes their data. It takes 5 accounts a day and 80 rooms from each, and
   continues the next day if there are more.
3. The next day, check that it finished. This must return no row:

   ```sh
   npx wrangler d1 execute watch-party --remote --command \
     "SELECT id FROM user WHERE id = '<user id>'"
   ```

4. Delete the user in Firebase.

The app tells people when Firebase refused to delete their sign-in record. If
they write in, find it in the Firebase console and delete it. A Google record
shows their address. A guest record has only an ID and dates: match it with the
time they give, and delete it only if D1 has no `user` row with that ID.

The daily job also deletes reports after 180 days (`REPORT_RETENTION_DAYS`),
deleted account IDs after one day, and old invite and call logs. The public
pages show the report period from the same constant.

## If a smoke check fails

These checks apply to production. Guest-only access, unavailable voice and
push, and unverified App Links are expected in the current isolated beta.

| Symptom | Next check |
| --- | --- |
| `/health` succeeds but signed-in API calls return HTTP 401 | Match the app's Firebase project and the Worker's `FIREBASE_PROJECT_ID`. Production app builds should omit `AUTH_EMULATOR`. |
| Google sign-in fails on one Android build | Compare the installed build's signing SHA-1 with the fingerprints registered in Firebase. |
| Voice is hidden | Check the room's voice setting and `/api/voice`, then confirm both Realtime settings are configured. |
| Voice allocation returns HTTP 429 | Wait for a reservation to expire. Repeated taps do not clear the hourly quota. |
| A deployment reports a missing table or column | Check the target database and the migration step's output, including `0006` for voice `0007` for creation retries and `0008` for blocks and reports. |
| Invites stay in the browser | Inspect the association file for the installed app's signing identity and check the build's invite host. Use the room code while resolving association. |
| Invite returns `push_unavailable` | Check the deployed Worker’s service account and signing key. Link and code sharing still work. |
| An invite request succeeds but no notification arrives | Check provider authorization, token registration, notification permission and the recipient's platform setup. Check APNs provisioning on iOS. |
| A custom-domain invite opens no preview | Align `INVITE_BASE`, Android's manifest host, iOS Associated Domains and the host serving association files. |

## Private Android beta preflight

**Stop at the unsigned APK for now.** This setup needs no billing change,
production deployment, signing key or tester distribution. The package
installs separately from the production app and has its own guest accounts
and local state. Do not rely on a production account or room code in staging.

| Isolated beta setting | Required value |
| --- | --- |
| Android application ID and label | `app.watchparty.watch_party.beta` · **Yapcorn Beta** |
| Firebase project and sign-in | `watch-party-beta-f3678` · anonymous guests only |
| API and invite origin | `https://watch-party-beta.watchparty-f3678.workers.dev` |
| Worker and D1 database | Both named `watch-party-beta`, using [`server/wrangler.beta.json`](../server/wrangler.beta.json) |
| Worker variables | `WP_ANDROID_BETA="true"`, `FIREBASE_PROJECT_ID="watch-party-beta-f3678"`, `NOTIFY_FRIENDS_ON_START="false"` |
| Android App Links | `ANDROID_BETA_CERT_SHA256` set to the beta signing certificate fingerprint |

For staging Worker operations, explicitly select `--config wrangler.beta.json`
from `server/`. Check the D1 binding and migration target against the beta
database. **Never use `npm run deploy` for staging.** With the locked server
dependencies present, this CI check from `server/` bundles the beta Worker
without applying migrations or publishing it.

```sh
./node_modules/.bin/wrangler deploy --config wrangler.beta.json --dry-run --outdir dist-beta
```

Confirm Anonymous is the only enabled provider in the beta Firebase project.
The staging API accepts guest identities from this project. Anyone who has
the client configuration can request a guest account. Restricting the APK
download does not restrict API access to named testers. Use synthetic data.

Keep Google sign-in, push and voice unconfigured. The beta release disables
FCM auto-initialization and skips push registration and permission prompts.
The staging configuration pins the public beta signing certificate fingerprint
in `ANDROID_BETA_CERT_SHA256`. The [beta link handler](../server/src/links.ts)
uses only this fingerprint for the beta package and publishes no iOS app
association. The browser landing page and manual room code remain available.
Neither proves verified App Links.

### Build the unsigned staging APK

1. Record the app revision, staging Worker revision and schema, both origins
   and build number in the private [candidate record](candidate-run.md).
   Set `VERSION_CODE` to a positive integer above the previous beta build.
   Use the locked Flutter dependencies and a JDK that passes release lint.
   JDK 17 previously failed in `lintVitalAnalyzeRelease` on `List.removeLast()`.
   JDK 27 passed that check. Keep lint enabled.
2. Set `INPUT_GOOGLE_SERVICES_JSON` to the beta Android app's
   `google-services.json` and `OUTPUT_PATH` to a new JSON file. Use absolute paths
   outside the checkout and owner-only permissions (`0600`) for both files.
   Use the Android client configuration only. Keep service-account and
   signing material out of build inputs. Run the helper from the repository root.

   ```sh
   python3 -B .github/scripts/prepare_beta_defines.py \
     "$INPUT_GOOGLE_SERVICES_JSON" "$OUTPUT_PATH"
   ```

   The generated JSON supplies `WP_ANDROID_BETA=true` and the registered
   Android client value for `WP_BETA_FIREBASE_API_KEY`.
   [Gradle](../app/android/app/build.gradle.kts) pins the SDK key's SHA-256
   digest. Keep the value out of shell commands, logs and source control.
   The client configuration is packaged in the app.
   Leave `API_BASE`, `INVITE_BASE`, `AUTH_EMULATOR` and `GOOGLE_SERVER_CLIENT_ID`
   unset. The [beta configuration](../app/lib/build_config.dart) selects the
   staging origin for both API requests and invitations.
3. From the repository root, build one release APK.

   ```sh
   cd app
   flutter build apk --no-pub --release --build-number="$VERSION_CODE" \
     --dart-define-from-file="$OUTPUT_PATH"
   ```

   Keep `app/build/app/outputs/flutter-apk/app-release.apk` private. Record
   the unsigned file SHA-256. Separately check the compiled Dart API and
   invite origins against the staging host and record the evidence. The
   manifest's invite filter cannot establish where Dart sends requests.
   This unsigned APK is unsuitable for installation or distribution.

### Verify a future signed beta

Proceed only after separate signing approval. Use a dedicated beta signer
independent of production and both phone-test identities. Obtain its expected
certificate SHA-256 from the approved record independently of the APK.
Keep the unsigned file and set `APK` to a separate signed copy. Set
`PREVIOUS_VERSION_CODE` to the last distributed beta code, or zero for the
first build. From the repository root on macOS or Linux, with `ANDROID_HOME`
pointing to the SDK with command-line tools (`latest`) and stable Build Tools,
run the offline verifier.

```sh
python3 -B .github/scripts/check_beta_apk.py --isolated-beta --apk "$APK" \
  --signer-sha256 "$EXPECTED_CERT_SHA256" --version-code "$VERSION_CODE" \
  --previous-version-code "$PREVIOUS_VERSION_CODE"
```

**`--isolated-beta` is mandatory.** Omitting it selects the legacy package
and production invite host. The verifier checks one non-debug signer, rejects
both phone-test certificates and requires a standalone, non-debuggable build
with an increasing version code. It checks the beta application ID and label,
the registered Firebase app ID, the launcher and staging HTTPS `/j/` filter
on `app.watchparty.watch_party.MainActivity`, reporting defaults and backup
exclusions. Record the signed **file** SHA-256 separately. Signing changes it.

Before distribution, verify the compiled Dart origins again. Confirm the staging
`/.well-known/assetlinks.json` lists only `app.watchparty.watch_party.beta`
with the signed APK’s certificate SHA-256 (ignore case and colon separators).
Verify Android reports the staging domain as verified and opens a staging
invite in the beta app without manual link overrides.
Check installation, compatible upgrades, guest sign-in and link routing on
controlled Android phones. Complete the [Android entry checklist](roadmap.md#private-android-beta-entry)
and record unresolved checks, including unavailable push and voice.

Only with explicit distribution approval, confirm the support contact, tester
group, expiry and withdrawal plan. Recheck the signed digest and select the
beta app in [Firebase App Distribution](https://firebase.google.com/docs/app-distribution/android/distribute-console).
Review recipients and release notes before sending invitations. Keep the
release ID, recipients, build assignments and download links private. To stop
distribution, pause invitations, withdraw access and notify the group.
Withdrawing a download leaves installed copies on devices.

## Optional reporting

In an Android release, open **Profile → Optional sharing**.
The choices are stored on the device and apply across account changes.
Both start off. The basic room, invite and sign-in flows must work with
both off. Never require sharing as a condition of beta access.

| Choice | What the app submits | What to check |
|---|---|---|
| Usage analytics | Attempts to create or look up a room. The two event names are `room_create_attempt` and `room_lookup_attempt`, without parameters. | These count attempts, including lookups that return no room. The SDK also records standard app events. Screen reporting and advertising consent stay off. |
| Diagnostics | Crashes, freezes and unhandled errors in the app and in Android code, app sessions, and two timings, `room_create` and `room_lookup`, all to Sentry. | A report holds the error type, code locations, phone model, processor type, memory, Android and app version. Messages, breadcrumbs, requests, user details, time zone, language and the phone's own name are removed on the phone. Room addresses contain codes, so requests are never followed. |

Both services can group reports by a random installation number. Never add user
IDs, exception text, response bodies, chat, URLs, titles, tokens or invitation
codes to custom events, traces or errors. SDK-generated records need their
own review on the [candidate](candidate-run.md#optional-sharing).
Turning sharing off cannot retract reports already sent. It closes Sentry and
deletes its unsent reports and installation number from the phone, and the
same happens before a new grant. Confirm the result after restart on a
controlled build.

The Sentry client address is in `app/lib/build_config.dart`, for the project
`yapcorn-app` (EU region, free plan: 5,000 errors a month, kept for 30 days, IP
addresses not stored). It can submit reports but not read them. Build with
`--dart-define=SENTRY_DSN=` to leave the Diagnostics switch out. The filters are `SentryDiagnostics.scrub`
for Dart, `SentryDiagnostics.scrubSpan` for timings and `DiagnosticsBridge.scrub`
for Android; a new phone or app detail stays out until it is added there.
Reports carry `infer_ip: never`, which asks Sentry not to derive an address, and
so a city, from the connection. The project also has the scrubbing rule
`[Remove] [Anything] from [$user.geo.**]`; keep both. Check a real report for `user.geo` after SDK updates. R8 shortens Java and Kotlin names in a release build:
keep `build/app/outputs/mapping/release/mapping.txt` with each candidate to read them.

Android backup rules exclude the consent DataStore and selected SDK
preferences and report files. Recheck the paths after SDK updates. Test
cloud restore and direct phone transfer separately. An older backup or a
different device transfer implementation may still restore state. A new
installation must ask again before sharing. Check for uploads from native
startup onward, including the interval before Dart runs.

If a settings write fails, use **Retry turning off sharing** when prompted.
The app records a pending withdrawal before replacing a saved grant. If it
finds that marker after restart, it turns both options off and retries cleanup.
Test a restart before tapping Retry. If both the marker write and grant
removal fail, the previous choice can survive. Hold distribution if the
SDK still sends data or an earlier grant returns. Keep iOS collection disabled until
a separate signed review. Use `FIREBASE_ANALYTICS_WITHOUT_ADID=true` for
the iOS Swift package build, as in CI.

See [Analytics collection](https://firebase.google.com/docs/analytics/configure-data-collection),
and [Sentry for Flutter](https://docs.sentry.io/platforms/dart/guides/flutter/).

## Server error reports

With `SENTRY_DSN` set as a Worker variable, unexpected server errors go to
Sentry (`server/src/report.ts`). Without it nothing is sent. The address can
submit reports but not read them.

`npm run deploy` sets it. It isn't in `wrangler.jsonc`, because tests and local
servers read that file and would report their errors too. A plain
`wrangler deploy` turns reports off.

A report holds the error type, code locations and a fixed label such as
`room onMessage` or the matched route. Error messages can quote chat, names or
room codes, so they stay in the Worker's own logs. The exception is
database errors starting `D1_ERROR:`, which name tables and columns only. The same error
at the same place is sent at most once a minute per running instance, to stay
inside the free quota. Never add user IDs, addresses or request data.

## Install a test build

**Android development** — [Build a debug APK locally](#build-an-app-for-phone-testing)
from the revision you want to test. Public CI checks compilation with the
runner's temporary debug key and publishes no installable APK. For a tester
build, follow the [private beta preflight](#private-android-beta-preflight).

For a development phone with debugging enabled, run these commands from
`app/`. Replace `DEVICE_ID` with the entry for that phone.

```sh
adb devices -l
adb -s DEVICE_ID install -r build/app/outputs/flutter-apk/app-debug.apk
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

These development builds use the production Worker and Firebase project.
For the isolated Android app, use the [staging build](#build-the-unsigned-staging-apk)
instead. From `app/`, install dependencies and build with `AUTH_EMULATOR` unset.

```sh
flutter pub get
flutter build apk --debug \
  --dart-define=API_BASE=https://watch-party.watchparty-f3678.workers.dev \
  --dart-define=INVITE_BASE=https://watch-party.watchparty-f3678.workers.dev
```

The APK is written to `app/build/app/outputs/flutter-apk/app-debug.apk`.
Follow [the Flutter app guide](../app/README.md) for platform work.

Local Android debug builds use the development machine's debug keystore by default.
For updates on the same phone, keep using the same signing key.

**Android release builds are unsigned.** The production and beta package
IDs differ. A beta build cannot update an installed production app.

For a production Android release, set `API_BASE` and `INVITE_BASE` explicitly
to the approved HTTPS origins. Omit credentials, paths, queries, fragments,
emulator settings and beta defines. Confirm the invite host matches the
production manifest and [association file](#android-app-links).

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
| Lint workflows | GitHub Actions syntax, synthetic job results, candidate verification tests and public artifact restrictions |
| Server | Typecheck, Vitest and separate dry-run bundles for the production and isolated beta Workers |
| App | Dart formatting, analyzer with fatal infos, unit tests and coverage |
| End-to-end | Dart app client against a local Worker and Firebase Auth emulator |
| Android | Compiles a debug APK, runs share intake and routing tests, and checks packaged reporting defaults and backup policies. No APK is uploaded. |
| iOS | Tests native share intake and project configuration, typechecks the extension, then checks Runner Release settings and an unsigned default debug build with packaged messaging, links, Google callback and privacy defaults |
| CI passed | Requires all jobs to succeed except an explicitly filtered iOS build on a pull request |

iOS runs for pull requests changing iOS files, app pubspec files, Firebase
options, iOS verification scripts or the CI workflow. It also runs on `main` pushes and manual runs.
The workflow selects Xcode `latest-stable` on `macos-15-intel` for that job.

CI uses the `API_BASE` repository variable for both `API_BASE` and
`INVITE_BASE` in Android and iOS builds. It defaults to the production
Worker host. The public workflow does not build a signed beta APK.

| Artifact | Retention |
| --- | --- |
| `app-coverage` containing `lcov.info` | 7 days |
| `e2e-logs` on integration failure | 7 days |

CI does not deploy the Worker. External Firebase and Cloudflare settings,
signed app capabilities, notification delivery and real-device playback need
their own checks.

## Verify the release on phones

For production, run the [phone test plan](phone-test.md) with the actual build and deployment.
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
