import 'dart:ui' show Tristate;

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/party/create_party_screen.dart';

import 'support/harness.dart';

List<SemanticsNode> serviceNodes(WidgetTester tester) {
  final nodes = <SemanticsNode>[];
  void collect(SemanticsNode node) {
    final data = node.getSemanticsData();
    if (data.flagsCollection.isButton &&
        StreamingApp.all.any((app) => app.name == data.label)) {
      nodes.add(node);
    }
    node.visitChildren((child) {
      collect(child);
      return true;
    });
  }

  collect(
    tester.binding.renderViews.single.owner!.semanticsOwner!.rootSemanticsNode!,
  );
  return nodes;
}

void main() {
  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(
      app(
        await testPrefs(),
        CreatePartyScreen(
          api: fakeApi({
            'POST /api/parties': {
              'id': 'ABCDEFGH',
              'title': 'Watch party',
              'hostUserId': 'me',
              'appId': 'netflix',
              'chatOn': true,
              'voiceOn': true,
            },
          }),
        ),
      ),
    );
    await tester.pump();
  }

  void expectSelected(WidgetTester tester, String name) {
    expect(
      serviceNodes(tester)
          .where(
            (node) =>
                node.getSemanticsData().flagsCollection.isSelected ==
                Tristate.isTrue,
          )
          .map((node) => node.getSemanticsData().label),
      [name],
    );
  }

  testWidgets('each service has one named action and one selected choice', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      tester.view.physicalSize = phone * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await mount(tester);

      for (final service in StreamingApp.all) {
        final matches = serviceNodes(tester)
            .where((node) => node.getSemanticsData().label == service.name);
        expect(matches, hasLength(1), reason: service.name);
        final node = matches.single;
        expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
        expect(
          node.getSemanticsData().hint,
          service.playsInApp ? 'Plays here' : 'Countdown in your own app',
        );
        final childLabels = <String>[];
        node.visitChildren((child) {
          childLabels.add(child.getSemanticsData().label);
          return true;
        });
        expect(
          childLabels,
          isEmpty,
          reason: 'No separate badge or label stops',
        );
      }
      expectSelected(tester, 'YouTube');
      final netflix = serviceNodes(tester)
          .singleWhere((node) => node.getSemanticsData().label == 'Netflix');
      tester.binding.renderViews.single.owner!.semanticsOwner!.performAction(
        netflix.id,
        SemanticsAction.tap,
      );
      await tester.pump();
      expectSelected(tester, 'Netflix');
      expect(find.text('What are you watching?'), findsOneWidget);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('Invite preserves an identifiable selected but locked service', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      tester.view.physicalSize = phone * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await mount(tester);
      await tester.tap(find.text('Netflix'));
      await tester.pump();
      await tester.tap(find.text('Invite'));
      await tester.pumpAndSettle();
      expect(find.byType(InviteSheet), findsOneWidget);
      Navigator.of(tester.element(find.byType(InviteSheet))).pop();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('1. Pick your app'));
      await tester.pumpAndSettle();
      expectSelected(tester, 'Netflix');
      expect(serviceNodes(tester), hasLength(StreamingApp.all.length));
      for (final node in serviceNodes(tester)) {
        expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isFalse);
      }
      expect(find.textContaining('Room settings are saved.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });

  for (final size in [const Size(320, 568), const Size(873, 393)]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('mode and lock cues fit $size at text $scale', (
        tester,
      ) async {
        tester.view.physicalSize = size * 3;
        tester.view.devicePixelRatio = 3;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await mount(tester);
        final modeCue = find.text(
          'YouTube plays here. For other services, press Play '
          'in your own app when the countdown ends.',
        );
        expect(modeCue, findsOneWidget);
        final lockCue = find.text(
          'Invite locks the service, room name, voice and chat settings.',
        );
        await tester.scrollUntilVisible(
          lockCue,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(lockCue.hitTestable(), findsOneWidget);
        for (final service in StreamingApp.all) {
          await tester.scrollUntilVisible(
            find.descendant(
              of: find.byType(GridView),
              matching: find.text(service.shortName ?? service.name),
            ),
            -200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: service.name);
        }
        expect(find.text('Invite').hitTestable(), findsOneWidget);
        expect(find.text('Launch watch room').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
