[Yapcorn](../README.md) / Flutter app

# Work on the phone app

Start with the screen you want to change. If two phones disagree, follow
the update from the screen into the room session, then check what the server
sent back. The [room walkthrough](../docs/architecture.md) traces that round trip.

## Run a test first

Use the Flutter version in [CI](../.github/workflows/ci.yml) (currently
3.50.2). From `app/`, run one test with a simulated player and room.

```sh
flutter pub get
flutter test test/party_player_retry_test.dart
```

The cases exercise the **Retry player** button as a host and as a guest.
They check that replacing a stuck player keeps the room, microphone controls
and unsent input. You can run them without a phone, Firebase or a live Worker.

## Find the code

| I’m changing… | Start with | What to check |
| --- | --- | --- |
| App startup and sign-in | [Entry point](lib/main.dart), [session shell](lib/shell/app_shell.dart) | [Pending room recovery](test/pending_creation_restore_test.dart) |
| Entering a room | [Code sheet](lib/party/room_flow.dart), [invite routing](lib/links/invite_links.dart) | [Code edits and retries](test/code_sheet_lookup_test.dart), [incoming links](test/invite_routing_test.dart) |
| The watch screen | [Player and controls](lib/party/party_screen.dart), [room session](lib/party/party_session.dart) | [Compact layouts](test/room_layout_test.dart), [fullscreen controls](test/room_fullscreen_semantics_test.dart) |
| YouTube playback | [Player sync](lib/party/player_sync.dart), [clock](lib/sync/clock.dart), [drift policy](lib/sync/drift.dart), [ad holds](lib/party/ad_hold.dart) | [Stale player callbacks](test/player_sync_race_test.dart), [manual resync](test/manual_resync_test.dart) |
| Companion apps | [Service registry](lib/apps/streaming_apps.dart), [links](lib/apps/companion.dart), [countdown](lib/party/companion_room.dart) | [Title changes and playback](test/companion_test.dart) |
| Reconnecting | [Socket client](lib/sync/party_client.dart), [message types](lib/sync/protocol.dart) | [Socket lifecycle](test/party_client_lifecycle_test.dart), [session state](test/session_reconnect_test.dart) |
| Microphone behavior | [Voice service](lib/voice/voice_service.dart), [availability](lib/party/voice_availability.dart) | [Timing and cancellation](test/voice_timing_test.dart), [reconnects](test/voice_reconnect_test.dart) |
| Friends and push invites | [Friends](lib/friends/friends_screen.dart), [notifications](lib/push/push_service.dart) | [Friend invites](test/friend_invite_phone_test.dart), [foreground taps](test/foreground_invite_routing_test.dart) |

## Choose a test environment

- **Widget and unit tests** use the fixtures in [test/support](test/support/).
  Run `flutter test test` for the entire suite.
- **App-to-Worker tests** use the real Dart client with a disposable local
  database and emulator accounts. Follow the [three-terminal setup](../docs/development.md).
  The [integration cases](integration_server_test/) include host handover and chat delivery.
- **A phone build** needs the right server address, sign-in configuration
  and platform permissions. See [build instructions](../docs/deployment.md#build-an-app-for-phone-testing).
  Use [the phone checklist](../docs/phone-test.md) for playback, audio and network changes.

A local Auth emulator and a deployed Worker use different sign-in settings.
Check the [build flags](../docs/development.md#app-settings-at-build-time)
before installing a build over one that already works.

## Refresh the README screens

The [screenshot harness](screenshots/figma_screens_test.dart) renders Flutter
widgets with the app’s fonts and [sample rooms](test/support/screens.dart).
From `app/`, use the same SDK as the tests. Set `FLUTTER_ROOT` to the SDK
directory so the harness can load the Material icons.

```sh
flutter test screenshots --update-goldens --name '^(home|create_room|room_companion)$'
git diff --stat -- screenshots/out
```

Review the three PNGs in [screenshots/out](screenshots/out/). Check that
the button names match the walkthrough and the text fits at phone width.
Font rendering varies across machines, so CI leaves this comparison to the
reviewer. The sample room has a simulated player. For a playback claim, check
the native player on a device.

For layout work, the [size check](screenshots/audit_test.dart) saves every
screen, sheet and dialog as a picture, at any size and text scale:

```sh
SIZE=844x390 TEXT=1.6 SHOTS=/tmp/shots flutter test screenshots/audit_test.dart
```

## Before sending a change

```sh
dart format --output=none --set-exit-if-changed lib test integration_server_test
flutter analyze --fatal-infos
flutter test test --coverage
```

If you changed a room message, compare the [Dart protocol](lib/sync/protocol.dart)
with the [Worker protocol](../server/src/protocol.ts) and run the integration
suite. For a device issue, include the app revision, platform, steps and
the [measurements](../docs/phone-test.md) you could reproduce.
