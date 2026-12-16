import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/apps/apps_screen.dart';
import 'package:watch_party/apps/streaming_apps.dart';

import 'support/harness.dart';

void main() {
  testWidgets(
    'streaming apps are saved locally with honest companion guidance',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final prefs = await testPrefs();
      await tester.pumpWidget(app(prefs, const Scaffold(body: AppsScreen())));

      expect(find.text('Your streaming apps'), findsOneWidget);
      expect(find.text('Saved on this phone'), findsOneWidget);
      expect(find.textContaining('shared countdown'), findsOneWidget);
      expect(find.textContaining('own subscription'), findsOneWidget);
      expect(find.text('Connect'), findsNothing);
      expect(find.textContaining('LINKED'), findsNothing);

      final netflixRow = find
          .ancestor(of: find.text('Netflix'), matching: find.byType(Row))
          .first;
      await tester.tap(
        find.descendant(of: netflixRow, matching: find.text('Save')),
      );
      await tester.pumpAndSettle();
      expect(prefs.isLinked(StreamingApp.netflix), isTrue);
      expect(find.text('Saved • play in your own app'), findsOneWidget);

      await tester.tap(find.byTooltip('Options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(prefs.isLinked(StreamingApp.netflix), isFalse);
      expect(prefs.isLinked(StreamingApp.youtube), isTrue);
    },
  );
}
