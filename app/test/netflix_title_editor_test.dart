import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/party/netflix_title_editor.dart';

import 'support/harness.dart';

void main() {
  late NetflixTitleController editor;

  Future<void> mount(
    WidgetTester tester, {
    String? title,
    String? mediaId,
  }) async {
    editor = NetflixTitleController(
      initialTitle: title,
      initialMediaId: mediaId,
    );
    addTearDown(editor.dispose);
    await tester.pumpWidget(
      app(
        await testPrefs(),
        Scaffold(
          body: SingleChildScrollView(
            child: NetflixTitleEditor(controller: editor),
          ),
        ),
      ),
    );
  }

  Finder field(String name) => find.byKey(ValueKey('$name-netflix'));

  Future<void> edit(WidgetTester tester, String name, String value) async {
    await tester.ensureVisible(field(name));
    await tester.enterText(field(name), value);
    await tester.pump();
  }

  testWidgets('filled fields retain their labels for screen readers', (
    tester,
  ) async {
    await mount(tester, title: 'Dark · S1 E1', mediaId: 'nf:80100172');
    await edit(tester, 'position', '12:34');
    for (final entry in {
      'title': 'What are you watching?',
      'episode': 'Episode (optional)',
      'link': 'Netflix link (optional)',
      'position': 'Start at (optional)',
    }.entries) {
      final input = field(entry.key);
      await tester.ensureVisible(input);
      await tester.pump();
      final editable = find.descendant(
        of: input,
        matching: find.byType(EditableText),
      );
      final data = tester.getSemantics(editable).getSemanticsData();
      expect(data.flagsCollection.isTextField, isTrue);
      expect(data.label, contains(entry.value));
    }
  });

  testWidgets('a link hints at a title and never supplies its display name', (
    tester,
  ) async {
    await mount(tester);
    await edit(
      tester,
      'link',
      'netflix.com/in/watch/80100172?tracking=private',
    );
    expect(find.textContaining('netflix.com/title/80100172'), findsOneWidget);
    expect(find.textContaining('Check the episode'), findsOneWidget);
    expect(editor.validate(), isNull);
    await tester.pump();
    final missing = find.text('Add what you’re watching on Netflix.');
    expect(missing, findsOneWidget);
    // Beside the box to fill in, not under the optional ones.
    expect(
      tester.getTopLeft(missing).dy,
      lessThan(tester.getTopLeft(find.text('Episode (optional)')).dy),
    );
    await edit(tester, 'title', 'Dark');
    final result = editor.validate()!;
    expect(result.title, 'Dark');
    expect(result.mediaId, 'nf:80100172');
    expect(result.position, 0);
  });

  testWidgets('unrecognized links and missing links use title search', (
    tester,
  ) async {
    await mount(tester, title: 'Dark', mediaId: 'nf:q-abc');
    expect(
      find.textContaining(RegExp('search by title', caseSensitive: false)),
      findsOneWidget,
    );
    expect(editor.validate()!.mediaId, startsWith('nf:q-'));
    for (final link in [
      'https://netflix.com.example.org/watch/81231974',
      'https://viewer@netflix.com/title/81231974',
      'https://netflix.com/login?redirect=/watch/81231974',
      'not a link',
    ]) {
      await edit(tester, 'link', link);
      expect(
        find.textContaining(RegExp('search by title', caseSensitive: false)),
        findsOneWidget,
      );
      expect(find.textContaining('unrecognized'), findsOneWidget);
      final result = editor.validate()!;
      expect(result.title, 'Dark');
      expect(result.mediaId, matches(r'^nf:q-[a-z0-9]+$'));
    }
  });

  testWidgets('links in either shared label are rejected', (tester) async {
    await mount(tester, title: 'Dark');
    for (final name in ['title', 'episode']) {
      for (final value in [
        'Dark https://example.org/secret',
        'NETFLIX.com/watch/81231974',
      ]) {
        await edit(tester, name, value);
        expect(editor.validate(), isNull);
        await tester.pump();
        expect(find.textContaining('link field'), findsOneWidget);
      }
      await edit(tester, name, 'Dark');
    }
  });

  testWidgets('the entire episode must fit within 100 UTF-16 code units', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final title = '𐐀' * 44;
    await mount(tester);
    await edit(tester, 'title', title);
    await edit(tester, 'episode', 'Episode 10');
    expect(editor.validate(), isNull);
    await tester.pump();
    expect(find.textContaining('100'), findsOneWidget);
    await edit(tester, 'episode', 'Episode 9');
    final result = editor.validate()!;
    expect(result.title.length, 100);
    expect(result.title, '$title · Episode 9');
    final preview = find.text(result.title);
    await tester.ensureVisible(preview);
    expect(tester.widget<Text>(preview).maxLines, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('change episode prefills the safe link and resets the time', (
    tester,
  ) async {
    await mount(tester, title: 'Dark · S1 E1', mediaId: 'nf:80100172');
    expect(find.text('Dark'), findsOneWidget);
    expect(find.text('S1 E1'), findsOneWidget);
    expect(find.text('https://www.netflix.com/title/80100172'), findsOneWidget);
    await edit(tester, 'episode', 'S1 E2');
    expect(editor.validate()!.title, 'Dark · S1 E2');
    expect(editor.validate()!.position, 0);
    await edit(tester, 'position', '48:00:01');
    expect(editor.validate(), isNull);
    await tester.pump();
    expect(find.textContaining('48:00:00'), findsOneWidget);
    await edit(tester, 'position', '12:34');
    expect(editor.validate()!.position, 754);
  });
}
