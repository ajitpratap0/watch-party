# Text and translation

All text people see belongs in `app/lib/l10n/app_en.arb`. `flutter pub get`
turns the `.arb` files into `AppText`; the Dart files it writes are not
committed. Run it again after editing a message.

```dart
Text(AppText.of(context).tabHome)
```

- Name a message for where it is used (`friendsEmptyTitle`), not for its words.
- Write whole sentences. Never build one by joining pieces or adding an "s":
  use a placeholder or a plural, because other languages change the word order.
- Add a `description` when the English alone could mean two things, such as
  "Remove".
- Names of people, rooms and streaming services are never translated. Pass
  them in as placeholders.
- Developer messages, logs and the technical rows under Sync stats stay in
  English.

To add a language, copy `app_en.arb` to `app_<code>.arb` and translate every
message. `test/translation_files_test.dart` fails if one is missing. Adding the
file switches the language on for phones set to it, so merge it only once a
fluent reader has checked it.
