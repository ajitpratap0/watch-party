# Google Play release

How to get a build onto Google Play, and what must stay true for the Play
Console answers to be correct. Submitting anything to Google needs the owner's
go-ahead each time.

[Deployment](deployment.md) · [Architecture](architecture.md) · [Phone testing](phone-test.md)

## What CI checks

The **Play release bundle** job builds an unsigned release App Bundle and runs
[`check_play_bundle.py`](../.github/scripts/check_play_bundle.py). Nothing is
signed or uploaded. It fails when:

| Check | Why |
| --- | --- |
| Target below Android 16 (API 36) | [Google Play's minimum](https://support.google.com/googleplay/android-developer/answer/11926878) since 31 August 2026 |
| A 64-bit library not built for 16 KB pages | [Required by Google Play](https://developer.android.com/guide/practices/page-sizes) |
| A permission missing from [`play_permissions.json`](../.github/scripts/play_permissions.json) | Every permission needs a reason, and some need a Play Console form |
| A debuggable or test-only build, or another package name | Google Play rejects it, or it would be a different app |

### Adding an Android permission

Add it to `play_permissions.json` with the reason people will be given, in the
same pull request. Then update the privacy page and the table below.

| Permission | Extra Play Console work |
| --- | --- |
| Any `FOREGROUND_SERVICE_*` type | [Foreground service form](https://support.google.com/googleplay/android-developer/answer/13392821): what it does, what breaks without it, and a video of someone starting it |
| Notification access (a listener service, not a `uses-permission`, so CI won't flag it) | A clear in-app explanation and consent first, plus a privacy page and data safety update |

## Policy pages

[`policy.ts`](../server/src/policy.ts) serves `/privacy`, `/terms` and
`/child-safety`. They answer 503 until the Worker has both variables:

| Variable | Value |
| --- | --- |
| `POLICY_PUBLISHER` | The name shown as the owner. Use the same name as the Play developer account. |
| `SUPPORT_EMAIL` | A public address that someone reads. The account deletion page uses it too. |

Set them only when the statements are true of the deployed app. Reporting,
blocking and account deletion must be live first, because the pages promise
them.

### Where each privacy statement comes from

| Statement | Source |
| --- | --- |
| Chat is deleted from the server within 10 minutes | `CHAT_KEEP_MS` in [`chat-log.ts`](../server/src/chat-log.ts); phones keep the last 200 messages in memory |
| Calls are not recorded | [`sfu.ts`](../server/src/sfu.ts) only connects tracks |
| Invite and call logs last up to two days | `dailyCleanup` in [`account.ts`](../server/src/account.ts) deletes what the limits no longer need |
| The notification token is collected only if notifications are allowed, and removed at sign-out | [`push_service.dart`](../app/lib/push/push_service.dart), `device_token` in [`push.ts`](../server/src/push.ts) |
| Request logs last up to 7 days and can include the IP address and room links | `observability` in `wrangler.jsonc` and [Workers Logs](https://developers.cloudflare.com/workers/observability/logs/workers-logs/). Cloudflare hides sign-in headers and parts of an address that look like long IDs, not room codes. |
| Recovery copies last up to 30 days | [D1](https://developers.cloudflare.com/d1/reference/time-travel/): 7 days on the free plan, 30 on the paid one. [Rooms](https://developers.cloudflare.com/durable-objects/api/sqlite-storage-api/#pitr-point-in-time-recovery-api): 30 days. D1’s is always on. Checked 1 January 2027. |
| Reports last 180 days, and what survives account deletion | `REPORT_RETENTION_DAYS` in [`safety.ts`](../server/src/safety.ts), deletion in [`account.ts`](../server/src/account.ts). `/privacy` and `/delete-account` share one list, `KEPT_AFTER_DELETION`. |
| Firebase can refuse to delete a sign-in record | `deleteAccount` in [`auth_service.dart`](../app/lib/auth/auth_service.dart) |
| Following a streaming app reads only play state, position, speed and whether skipping is allowed | [`MediaReading.kt`](../app/android/app/src/main/kotlin/app/watchparty/watch_party/MediaReading.kt); the listener in [`MediaSync.kt`](../app/android/app/src/main/kotlin/app/watchparty/watch_party/MediaSync.kt) has no code that receives notifications. Its manifest entry also asks Android to send none, which Android 11 and older ignore. |
| A guest's position is sent about every 10 seconds and not saved | `_share` in [`auto_sync.dart`](../app/lib/party/auto_sync.dart), `at` case in [`party.ts`](../server/src/party.ts) |
| Analytics and crash reports are off by default | [`telemetry_settings.dart`](../app/lib/profile/telemetry_settings.dart) |
| Sentry keeps errors and timings for 30 days, in the EU, without IP addresses | Free Developer plan ([retention](https://docs.sentry.io/security-legal-pii/security/data-retention-periods/)) and the organisation setting "Prevent Storing of IP Addresses", checked 31 December 2026. Changing the plan or the setting means changing the page. |
| Crash reports hold no location | A Sentry data-scrubbing rule deletes the city it works out from the IP address. New reports checked 31 December 2026 had none. Keep the rule, or declare approximate location. |
| Crash reports go to Sentry without messages, names or room codes | `scrub` in [`sentry_diagnostics.dart`](../app/lib/telemetry/sentry_diagnostics.dart) and [`DiagnosticsBridge.kt`](../app/android/app/src/main/kotlin/app/watchparty/watch_party/DiagnosticsBridge.kt) |
| A live match keeps each person's delay with the room | [`match.ts`](../server/src/match.ts) |

Changing any of these means changing `policy.ts`, its date, and the Play data
safety form together.

## Build for Google Play

Use JDK 21 or later. `VERSION_CODE` must be higher than every build ever
uploaded, on any track. From `app/`:

```sh
flutter build appbundle --release --build-number="$VERSION_CODE" \
  --dart-define=API_BASE=https://watch-party.watchparty-f3678.workers.dev \
  --dart-define=INVITE_BASE=https://watch-party.watchparty-f3678.workers.dev
python3 -B ../.github/scripts/check_play_bundle.py
```

The bundle is unsigned. Sign it with the **upload key**, which is separate from
the phone-test key and kept outside the repository. `jarsigner` asks for the
password.

```sh
jarsigner -keystore "$UPLOAD_KEYSTORE" \
  build/app/outputs/bundle/release/app-release.aab upload
```

Google Play then signs what people install with its own **app signing key**.

## After the first upload

1. In Play Console, open the app signing page and copy both SHA-256 and SHA-1
   for the app signing key.
2. Add the SHA-256 to `ANDROID_CERT_SHA256` and deploy the Worker, or invite
   links will open in the browser.
3. Add the SHA-1 to the production Firebase Android app, or Google sign-in will
   fail on Play installs.
4. Install from the Play test link and check sign-in, an invite link, a call
   and a notification.

The package name `app.watchparty.watch_party` can't change after the first
upload.

## App icon

Two popcorn friends in frosted glass. The master is
[`icon/yapcorn_icon.py`](icon/yapcorn_icon.py). After a change, run
`node docs/icon/render.js <folder>` to rewrite every Android and iOS icon and
the 512 px Google Play icon.

- **[Google Play](https://developer.android.com/distribute/google-play/resources/icon-design-specifications):**
  512 px full square with no rounded corners, outer shadow, text or badges.
- **[Android](https://developer.android.com/develop/ui/compose/system/icon_design_adaptive):**
  separate vector layers of 108 dp, artwork inside the 66 dp safe area, and a
  one-colour version for themed icons.
- **[Apple](https://developer.apple.com/design/human-interface-guidelines/app-icons):**
  opaque unmasked 1024 px squares in default, dark and tinted versions, made of
  simple overlapping shapes with no baked-in glow or shine. Before the iPhone
  launch, import `icon/friends.svg` into Icon Composer so iOS can add its own
  Liquid Glass effect.
