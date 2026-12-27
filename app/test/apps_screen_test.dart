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

      expect(
        find.textContaining('without connecting a streaming account'),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Save Netflix on this phone'));
      await tester.pumpAndSettle();
      expect(prefs.isLinked(StreamingApp.netflix), isTrue);
      expect(find.text('Saved • play in your own app'), findsOneWidget);

      expect(find.byTooltip('Remove YouTube from saved apps'), findsNothing);
      await tester.tap(find.byTooltip('Remove Netflix from saved apps'));
      await tester.pumpAndSettle();
      expect(prefs.isLinked(StreamingApp.netflix), isFalse);
      expect(prefs.isLinked(StreamingApp.youtube), isTrue);
    },
  );
}
