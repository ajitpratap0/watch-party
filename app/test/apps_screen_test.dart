import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/apps/apps_screen.dart';
import 'package:watch_party/apps/streaming_apps.dart';

import 'support/harness.dart';

void main() {
  testWidgets('keyboard focus follows the saved service when it moves', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final prefs = await testPrefs();
    await tester.pumpWidget(app(prefs, const Scaffold(body: AppsScreen())));
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(prefs.linkedApps, [StreamingApp.jioHotstar, StreamingApp.youtube]);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(prefs.linkedApps, [StreamingApp.youtube]);
  });

  testWidgets('saved apps expose a named bookmark state at large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final prefs = await testPrefs();
    await tester.pumpWidget(app(prefs, const Scaffold(body: AppsScreen())));
    expect(
      tester.getSize(find.text('Your streaming apps')).height,
      lessThan(568 / 3),
      reason: 'Leave space for the playback guidance at large text',
    );
    await tester.scrollUntilVisible(find.text('Netflix'), 200);
    await tester.pumpAndSettle();
    final action = find.bySemanticsLabel('Netflix');
    final before = tester.getSemantics(action).getSemanticsData();
    expect(before.hasAction(SemanticsAction.tap), isTrue);
    expect(before.flagsCollection.isToggled, Tristate.isFalse);
    expect(before.hint, contains('Save'));
    await tester.tap(find.text('Netflix'));
    await tester.pumpAndSettle();
    expect(prefs.isLinked(StreamingApp.netflix), isTrue);
    await tester.scrollUntilVisible(find.text('Netflix'), -200);
    await tester.pumpAndSettle();
    final after = tester.getSemantics(action).getSemanticsData();
    expect(after.flagsCollection.isToggled, Tristate.isTrue);
    expect(after.hint, contains('Remove'));
    await tester.tap(find.text('Netflix'));
    await tester.pumpAndSettle();
    expect(prefs.isLinked(StreamingApp.netflix), isFalse);
    expect(prefs.isLinked(StreamingApp.youtube), isTrue);
    expect(tester.takeException(), isNull);
  });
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
