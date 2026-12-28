# Create room suggestions

From `app/`, run `flutter run --debug --dart-define=WP_INPUT_ASSIST=true`.
The flag defaults to off and has no effect in profile or release builds.

1. Choose Netflix and paste `Watch Midnight Train on Netflix https://www.netflix.com/watch/80100172?trackId=999` into the link field.
2. Review the proposed title and room name. Tap the suggestion to use the clean link and fill eligible fields. A custom room name or existing show title should survive.
3. Edit the values before inviting or launching. Neither action runs on suggestion acceptance.
4. Try two links, an unsupported host or a malformed URL. The helper should not extract a title from those links. A standalone title can still suggest a room name.

The Dart classifier scores the visible words surrounding a single supported link or a title entered by the user. The normal provider checks still apply. The model does not read the clipboard, fetch metadata, persist input or learn from edits. An opaque content ID alone cannot identify a show. The normal room submission shares the fields the user accepts.

Reproduce the six weights with `dart tool/train_title_classifier.dart` from `app/`. Training and test examples are synthetic. The model can miss titles and mistake ordinary text for a title, particularly where share phrasing differs from the English examples. Review the text before sending it.

Run `flutter test --dart-define=WP_INPUT_ASSIST=true test/room_input_assist_test.dart test/title_classifier_test.dart test/create_video_validation_test.dart` to exercise local classification, validation and field updates.
