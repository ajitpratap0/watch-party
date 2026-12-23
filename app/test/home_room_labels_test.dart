import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/home/home_screen.dart';
import 'package:watch_party/party/create_party_screen.dart';

import 'support/harness.dart';

void main() {
  const title = 'Friday Movie Night with our friends';
  testWidgets(
    'matching titles are distinguished without exposing invite codes',
    (tester) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        app(
          await testPrefs({
            'recent_room_codes': ['ABCDEFGH', 'HGFEDCBA'],
            'recent_room_titles': ['Movie night', 'Movie night'],
          }),
          Scaffold(
            body: HomeScreen(
              api: fakeApi(),
              userName: 'Tester',
              isGuest: false,
              onManageApps: () {},
            ),
          ),
        ),
      );
      expect(find.bySemanticsLabel('1 · Movie night'), findsOneWidget);
      expect(find.bySemanticsLabel('2 · Movie night'), findsOneWidget);
      expect(find.textContaining('ABCDEFGH'), findsNothing);
      expect(find.textContaining('HGFEDCBA'), findsNothing);
      semantics.dispose();
    },
  );
  for (final scale in [1.0, 2.0]) {
    testWidgets('recent room full name and actions at text $scale', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        app(
          await testPrefs({
            'recent_room_codes': ['ABCDEFGH'],
            'recent_room_titles': [title],
          }),
          Scaffold(
            body: HomeScreen(
              api: fakeApi(),
              userName: 'Tester',
              isGuest: false,
              onManageApps: () {},
            ),
          ),
        ),
      );
      final room = find.bySemanticsLabel(title);
      expect(room, findsOneWidget);
      expect(
        tester
            .getSemantics(room)
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isTrue,
      );
      expect(
        tester.getSemantics(room).getSemanticsData().flagsCollection.isButton,
        isTrue,
      );
      expect(find.bySemanticsLabel('F'), findsNothing);
      await tester.longPress(find.text(title));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(title), findsNWidgets(2));
      expect(find.byType(CreatePartyScreen), findsNothing);
      await tester.pump(const Duration(seconds: 3));
      await tester.tap(find.text(title).first);
      await tester.pumpAndSettle();
      expect(find.text('No room with that code'), findsOneWidget);
      await tester.tap(find.text('New party'));
      await tester.pumpAndSettle();
      expect(find.byType(CreatePartyScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      semantics.dispose();
    });
  }
}
