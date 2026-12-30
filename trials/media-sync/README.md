# Media sync trial

A test-only Android app that answers two questions before we build automatic
sync into Watch Party:

1. Can an ordinary app with notification access read and control Netflix and
   JioHotstar? The first check on 30 December 2026 used adb.
2. Does a jump sent from outside really move the picture?

It is a separate app (`app.watchparty.synctrial`), so installing or removing
it never touches Watch Party or its account. It has no internet permission,
looks only at Netflix, JioHotstar, SonyLIV and Prime Video, and never logs a
title. It isn't built by CI and must not be distributed.

## Run it

Use the Gradle version in `gradle/wrapper` and an Android SDK with platform 36.

```sh
cd trials/media-sync
gradle wrapper && ./gradlew :app:testDebugUnitTest :app:assembleDebug
adb install app/build/outputs/apk/debug/app-debug.apk
```

Open **Sync trial**, turn on notification access, then play a title. Use the
buttons in the notification, or send the same commands from adb:

```sh
adb shell am broadcast -n app.watchparty.synctrial/.ShellReceiver --es command jump --el delta_ms 30000
adb logcat -s SyncTrial
```

Commands are `read`, `pause`, `play` and `jump`. After each one the log shows
the state at 0.5, 2 and 5 seconds. `off_by_ms` is how far a jump landed from
its target. Check the picture as well: a session can report a position the
video never reached.

## When it's done

Remove it from the phone with `adb uninstall app.watchparty.synctrial`. The
logic in `Reading.kt` is meant to move into the app if the trial succeeds.
Delete this folder then.
