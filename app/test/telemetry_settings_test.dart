import 'dart:async';
import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/profile/telemetry_settings.dart';
import 'package:watch_party/theme/syncroom.dart';

void main() {
  const usage = 'Usage analytics';
  const diagnostics = 'Diagnostics';
  const saving = 'Saving choice…';
  const failure = 'Couldn’t save this choice. Try again.';
  late List<(bool, bool)> requests;
  late ValueNotifier<(bool, bool)> choices;

  setUp(() {
    requests = [];
    choices = ValueNotifier((false, false));
    addTearDown(choices.dispose);
  });

  Future<void> mount(WidgetTester tester, {Future<bool> Function()? save}) =>
      tester.pumpWidget(
        MaterialApp(
          theme: SyncRoom.dark(),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(SyncRoom.pageMargin),
              child: ListenableBuilder(
                listenable: choices,
                builder: (context, _) => TelemetrySettings(
                  analytics: choices.value.$1,
                  diagnostics: choices.value.$2,
                  onChanged:
                      ({required analytics, required diagnostics}) async {
                        requests.add((analytics, diagnostics));
                        if (save != null && !await save()) return false;
                        choices.value = (analytics, diagnostics);
                        return true;
                      },
                ),
              ),
            ),
          ),
        ),
      );

  void expectSwitch(
    WidgetTester tester,
    String name,
    bool value, {
    bool enabled = true,
  }) {
    final node = tester.getSemantics(find.text(name)).getSemanticsData();
    expect(node.label, contains(name));
    expect(node.hasAction(SemanticsAction.tap), enabled);
    expect(
      node.flagsCollection.isToggled,
      value ? Tristate.isTrue : Tristate.isFalse,
    );
    expect(
      node.flagsCollection.isEnabled,
      enabled ? Tristate.isTrue : Tristate.isFalse,
    );
  }

  testWidgets('explains device-wide consent without requesting a change', (
    tester,
  ) async {
    await mount(tester);
    expectSwitch(tester, usage, false);
    expectSwitch(tester, diagnostics, false);
    for (final disclosure in [
      'off by default',
      'everyone on this device',
      'Google Firebase',
      'Sentry',
      'random installation number',
      'app interactions',
      'kind of crash',
      'phone model',
      'how long room requests take',
      'Never chat, names or room codes',
      'reports already sent',
    ]) {
      expect(find.textContaining(disclosure), findsWidgets, reason: disclosure);
    }
    expect(requests, isEmpty);
  });

  testWidgets('leaves diagnostics out when there is nowhere to send them', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TelemetrySettings(
            analytics: false,
            diagnostics: null,
            onChanged: ({required analytics, required diagnostics}) async =>
                true,
          ),
        ),
      ),
    );
    expect(find.text(usage), findsOneWidget);
    expect(find.text(diagnostics), findsNothing);
    expect(find.textContaining('Sentry'), findsNothing);
  });

  testWidgets('either choice can be changed without changing the other', (
    tester,
  ) async {
    await mount(tester);
    for (final name in [usage, diagnostics, usage, diagnostics]) {
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
    }
    expect(requests, [
      (true, false),
      (true, true),
      (false, true),
      (false, false),
    ]);
    choices.value = (false, true);
    await tester.pumpAndSettle();
    expectSwitch(tester, usage, false);
    expectSwitch(tester, diagnostics, true);
  });

  testWidgets('announces a pending save and blocks overlapping changes', (
    tester,
  ) async {
    final pending = Completer<bool>();
    await mount(tester, save: () => pending.future);
    await tester.tap(find.text(usage));
    await tester.pump();
    expect(
      tester.getSemantics(find.text(saving)).flagsCollection.isLiveRegion,
      isTrue,
    );
    expectSwitch(tester, usage, false, enabled: false);
    expectSwitch(tester, diagnostics, false, enabled: false);
    await tester.tap(find.text(diagnostics));
    expect(requests, [(true, false)]);
    pending.complete(true);
    await tester.pumpAndSettle();
    expect(find.text(saving), findsNothing);
    expectSwitch(tester, usage, true);
    expectSwitch(tester, diagnostics, false);
  });

  for (final throws in [false, true]) {
    testWidgets(
      'failed save is announced safely and can be retried (throws: $throws)',
      (tester) async {
        choices.value = (true, true);
        await mount(
          tester,
          save: () async {
            if (requests.length > 1) return true;
            if (throws) throw StateError('private detail');
            return false;
          },
        );
        await tester.tap(find.text(diagnostics));
        await tester.pumpAndSettle();
        expect(
          tester.getSemantics(find.text(failure)).flagsCollection.isLiveRegion,
          isTrue,
        );
        expect(find.textContaining('private detail'), findsNothing);
        expectSwitch(tester, usage, true);
        expectSwitch(tester, diagnostics, true);
        await tester.tap(find.text(diagnostics));
        await tester.pumpAndSettle();
        expect(find.text(failure), findsNothing);
        expectSwitch(tester, diagnostics, false);
        expect(requests, [(true, false), (true, false)]);
      },
    );
  }

  testWidgets('leaving Profile while saving ignores late failure', (
    tester,
  ) async {
    final pending = Completer<bool>();
    await mount(tester, save: () => pending.future);
    await tester.tap(find.text(diagnostics));
    await tester.pumpWidget(const SizedBox.shrink());
    pending.complete(false);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'both switches remain reachable at 320 pixels and double text size',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await mount(tester);
      for (final name in [usage, diagnostics]) {
        await tester.ensureVisible(find.text(name));
        await tester.pumpAndSettle();
        await tester.tap(find.text(name));
        await tester.pumpAndSettle();
        expectSwitch(tester, name, true);
      }
      expect(requests, [(true, false), (true, true)]);
      expect(tester.takeException(), isNull);
    },
  );
}
