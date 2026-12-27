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
          await testRecentRooms({
            'ABCDEFGH': 'Movie night',
            'HGFEDCBA': 'Movie night',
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
      expect(find.bySemanticsLabel('Blue Pine · Movie night'), findsOneWidget);
      expect(find.bySemanticsLabel('Gold Pine · Movie night'), findsOneWidget);
      expect(find.textContaining('ABCDEFGH'), findsNothing);
      expect(find.textContaining('HGFEDCBA'), findsNothing);
      semantics.dispose();
    },
  );
  testWidgets('literal names cannot collide with generated room cues', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final prefs = await testRecentRooms({
      'ABCDEFGH': 'Movie night',
      'HGFEDCBA': 'Movie night',
      'K7Q2MXAB': 'Blue Pine · Movie night',
    });
    await tester.pumpWidget(
      app(
        prefs,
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
    final labels = prefs.recentRooms.map(prefs.recentRoomLabel).toList();
    expect(labels.toSet(), hasLength(3));
    expect(labels.last, 'Blue Pine · Movie night');
    for (final label in labels) {
      expect(find.bySemanticsLabel(label), findsOneWidget);
    }
    expect(find.textContaining('ABCDEFGH'), findsNothing);
    expect(find.textContaining('HGFEDCBA'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    semantics.dispose();
  });

  for (final title in ['New party', 'Start party', 'Join with code']) {
    testWidgets('a room called $title cannot hide the Home action', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        app(
          await testRecentRooms({'ABCDEFGH': title}),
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
      final action = title == 'New party' ? 'Start party' : title;
      expect(find.bySemanticsLabel(action), findsOneWidget);
      expect(find.text(action), findsOneWidget);
      expect(find.text('New party'), findsNothing);
      expect(find.bySemanticsLabel('Pine · $title'), findsOneWidget);
      expect(find.text('Pine · $title'), findsOneWidget);
      expect(find.textContaining('ABCDEFGH'), findsNothing);
      await tester.ensureVisible(find.text(action));
      await tester.pumpAndSettle();
      expect(find.text(action).hitTestable(), findsOneWidget);
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      if (action == 'Join with code') {
        expect(find.byType(BottomSheet), findsOneWidget);
        expect(find.text('Preview room'), findsOneWidget);
      } else {
        expect(find.byType(CreatePartyScreen), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      semantics.dispose();
    });
  }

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
          await testRecentRooms({'ABCDEFGH': title}),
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
      await tester.ensureVisible(find.text(title));
      await tester.pumpAndSettle();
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
      await tester.ensureVisible(find.text('Start party'));
      await tester.pumpAndSettle();
      expect(find.text('Start party').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Start party'));
      await tester.pumpAndSettle();
      expect(find.byType(CreatePartyScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      semantics.dispose();
    });
  }
}
