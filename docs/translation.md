# Text and translation

All text people see belongs in `app/lib/l10n/app_en.arb`. `flutter pub get`
turns the `.arb` files into `AppText`; the Dart files it writes are not
committed. Run it again after editing a message.

```dart
import '../l10n.dart';

Text(context.text.tabHome)     // in a build method
throw Failure(appText.errorX)  // where there is no BuildContext, or after an await
```

Never keep `appText` in a `const`, a `static final` or a top-level `final`: use a
getter, so the text follows the phone's language.

- Start a message's name with where it is used (`friendsAccept`). Use `common`
  when several screens share it.
- Write whole sentences. Never build one by joining pieces or adding an "s":
  use a placeholder or a plural, because other languages change the word order.
- Add a `description` when the English alone could mean two things, such as
  "Remove".
- Names of people, rooms and streaming services are never translated. Pass
  them in as placeholders.
- Developer messages, logs and the technical rows under Sync stats stay in
  English.

Text that Android shows by itself (notification channels and buttons, the chat
bubble) is in `app/android/app/src/main/res/values/chat.xml` and
`notifications.xml`. A new language needs a copy of both in `values-<code>`.

To add a language, copy `app_en.arb` to `app_<code>.arb` and translate every
message. `test/translation_files_test.dart` fails if one is missing. Adding the
file switches the language on for phones set to it, so merge it only once a
fluent reader has checked it.
