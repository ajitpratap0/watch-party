# Netflix sharing on iOS

Runner builds without embedding the extension by default. Paste and manual
entry remain available. The optional channel returns no draft when there is
no shared container. The native extension uses no Flutter engine, sign-in,
room APIs or network calls.

## Check locally

From `app/ios` on macOS with Swift 6 Command Line Tools, run

```sh
work="$(mktemp -d)"
swiftc -swift-version 6 -warnings-as-errors \
  NetflixShare/NetflixShareStore.swift NetflixShare/NetflixShareInput.swift \
  NetflixShare/Tests/main.swift -o "$work/share-tests"
"$work/share-tests"
python3 -B NetflixShare/Tests/test_project.py
python3 -B ../../.github/scripts/test_ios_project.py
```

The Swift executable uses temporary files and macOS file coordination. It
exits silently on success. The project test exercises setup in a temporary
copy with a synthetic identifier. Neither test signs anything or validates
UIKit, the Flutter bridge, real Netflix payloads or device provisioning.

## Opt in for a separately approved build

Use a clean, disposable build checkout. The same approved [App Group](https://developer.apple.com/documentation/xcode/configuring-app-groups)
must be available to both `app.watchparty.watchParty` and
`app.watchparty.watchParty.NetflixShare`. Keep it exclusive to these two
targets. From the repository root, with the approved identifier set locally,
run

```sh
python3 app/ios/NetflixShare/enable.py "$APP_GROUP_ID"
```

This modifies the build copy of `Runner.xcodeproj/project.pbxproj` and
`Runner/Runner.entitlements`. It configures Debug, Profile and Release,
preserving the production push and invite entitlements on Runner Release.
It adds the extension dependency and embeds it [before Flutter’s Run Script](https://docs.flutter.dev/platform-integration/ios/app-extensions).
Repeating the command for the same group is safe. No group, signing profile
or developer account is created. Return to a clean checkout for default
builds. The repository’s default entitlement test expects the original
Release configuration, so run it before opt-in.

Use Xcode to check both the normal and opted-in builds. For an approved
signed-device test, inspect the embedded PlugIns bundle and verify the exact
group in both signed products. Open SyncRoom and sign in, then share one
Netflix link. Cancel should leave the existing draft alone. Save should
replace it. Opening SyncRoom manually should offer the editable draft once,
including on a cold launch. Test logout or account change during review,
unsupported input and a delay of ten minutes. No case should start a room
or change playback automatically.

The [implicit-engine channel](https://docs.flutter.dev/release/breaking-changes/uiscenedelegate)
binds an opaque lifetime token. [Coordinated access](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/ExtensionScenarios.html)
to one protected cache record rechecks that token when saving. Only the
token, a UUID, numeric title reference and timestamp are stored. Expired
drafts are rejected and removed on the next access. iOS may purge the cache
earlier. Launching SyncRoom again restores the account binding.
