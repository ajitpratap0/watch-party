import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/party/join_party_screen.dart';
import 'package:watch_party/prefs/app_prefs.dart';
import 'package:watch_party/ui/glass.dart';

import 'support/harness.dart';

// Exercise Navigator route lifetimes without opening a native video player.
class _RoomNavigator extends Navigator {
  const _RoomNavigator({required super.onGenerateRoute});

  @override
  NavigatorState createState() => _RoomNavigatorState();
}

class _RoomNavigatorState extends NavigatorState {
  @override
  Future<T?> pushReplacement<T extends Object?, TO extends Object?>(
    Route<T> newRoute, {
    TO? result,
  }) => super.pushReplacement<T, TO>(
    MaterialPageRoute<T>(
      builder: (_) => const Scaffold(body: Text('Watching')),
    ),
    result: result,
  );
}

void main() {
  Future<NavigatorState> mount(WidgetTester tester, AppPrefs prefs) async {
    await tester.pumpWidget(
      app(
        prefs,
        _RoomNavigator(
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Home')),
          ),
        ),
      ),
    );
    final navigator = tester.state<NavigatorState>(find.byType(_RoomNavigator));
    unawaited(
      navigator.push(
        JoinPartyRoute(
          accountGeneration: prefs.accountGeneration,
          api: fakeApi({
            'GET /api/voice': {'enabled': false},
          }),
          party: PartyInfo(
            id: 'ABCDEFGH',
            title: 'Invited room',
            hostUserId: 'host',
            appId: 'netflix',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return navigator;
  }

  for (final next in ['B', 'A', 'signed out']) {
    testWidgets('old preview cannot join after switching to $next', (
      tester,
    ) async {
      final prefs = await testPrefs();
      await prefs.bindAccount('A');
      await mount(tester, prefs);
      final staleJoin = tester
          .widget<PrimaryPill>(find.byType(PrimaryPill))
          .onPressed!;
      // Auth changes synchronously; callbacks must be safe before any rebuild.
      unawaited(prefs.bindAccount('B'));
      if (next != 'B') {
        unawaited(prefs.bindAccount(next == 'A' ? 'A' : null));
      }
      staleJoin();
      expect(prefs.recentRooms, isEmpty);
      await tester.pumpAndSettle();
      expect(find.text('Watching'), findsNothing);
      expect(find.byType(JoinPartyScreen), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.byType(PrimaryPill), findsNothing);
      expect(find.text('Invited room'), findsNothing);
      expect(find.textContaining('ABCDEFGH'), findsNothing);
      expect(find.textContaining('Netflix'), findsNothing);
      expect(
        find.text('Your account changed. Reopen the invite to join.'),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text('Home'), findsOneWidget);
      staleJoin();
      expect(prefs.recentRooms, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('invalidating a covered preview preserves unrelated routes', (
    tester,
  ) async {
    final prefs = await testPrefs();
    await prefs.bindAccount('A');
    final navigator = await mount(tester, prefs);
    final staleJoin = tester
        .widget<PrimaryPill>(find.byType(PrimaryPill))
        .onPressed!;
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Settings')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await prefs.bindAccount('B');
    staleJoin();
    expect(prefs.recentRooms, isEmpty);
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsOneWidget);
    navigator.pop();
    await tester.pumpAndSettle();
    staleJoin();
    expect(prefs.recentRooms, isEmpty);
    expect(find.byType(JoinPartyScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dismissing a preview cancels late accessibility activation', (
    tester,
  ) async {
    final prefs = await testPrefs();
    await prefs.bindAccount('A');
    await mount(tester, prefs);
    final join = tester.getSemantics(find.text('Join watch room'));
    expect(join.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    await tester.tap(find.text('Maybe later'));
    // The semantics tree updates on the next frame after dismissal.
    tester.binding.renderViews.single.owner!.semanticsOwner!.performAction(
      join.id,
      SemanticsAction.tap,
    );
    await tester.pumpAndSettle();
    expect(prefs.recentRooms, isEmpty);
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Watching'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final action in ['Back', 'Maybe later']) {
    for (final timing in [
      'before first frame',
      'during animation',
      'after transition',
    ]) {
      testWidgets('queued $action cannot close the room $timing', (
        tester,
      ) async {
        final prefs = await testPrefs();
        await prefs.bindAccount('A');
        await mount(tester, prefs);
        final exit = tester.getSemantics(
          action == 'Back' ? find.byTooltip(action) : find.text(action),
        );
        expect(exit.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
        await tester.tap(find.text('Join watch room'));
        if (timing == 'during animation') await tester.pump();
        if (timing == 'after transition') await tester.pumpAndSettle();
        tester.binding.renderViews.single.owner!.semanticsOwner!.performAction(
          exit.id,
          SemanticsAction.tap,
        );
        await tester.pumpAndSettle();
        expect(find.text('Watching'), findsOneWidget);
        expect(find.text('Home'), findsNothing);
        expect(prefs.recentRooms.single.code, 'ABCDEFGH');
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'short landscape previews show room identity before joining at ${scale}x',
      (tester) async {
        tester.view.physicalSize = const Size(568, 320);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final prefs = await testPrefs();
        await prefs.bindAccount('A');
        await mount(tester, prefs);
        expect(find.text('Invited room').hitTestable(), findsOneWidget);
        expect(find.text('ROOM ABCDEFGH').hitTestable(), findsOneWidget);
        expect(find.text('Join watch room').hitTestable(), findsOneWidget);
        expect(find.text('Maybe later').hitTestable(), findsOneWidget);
        final instructions = find.textContaining('Press Play yourself');
        await tester.ensureVisible(instructions);
        await tester.pumpAndSettle();
        expect(instructions.hitTestable(), findsOneWidget);
        await tester.tap(find.text('Maybe later'));
        await tester.pumpAndSettle();
        expect(find.text('Home'), findsOneWidget);
        expect(prefs.recentRooms, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final bind in [false, true]) {
    testWidgets('fresh ${bind ? 'account' : 'cold'} preview can still join', (
      tester,
    ) async {
      final prefs = await testPrefs();
      if (bind) await prefs.bindAccount('B');
      await mount(tester, prefs);
      await tester.tap(find.text('Join watch room'));
      await tester.pumpAndSettle();
      expect(prefs.recentRooms.single.code, 'ABCDEFGH');
      expect(find.text('Watching'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'ticket explains external playback and leaves without joining or saving',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final prefs = await testPrefs();
      await prefs.bindAccount('A');
      await mount(tester, prefs);
      expect(find.text('Invited room'), findsOneWidget);
      expect(find.text('host'), findsNothing);
      expect(find.textContaining('Hosted by'), findsNothing);
      expect(find.textContaining('Press Play yourself'), findsOneWidget);
      expect(find.textContaining('microphone off'), findsOneWidget);
      expect(find.text('VOICE AVAILABLE'), findsNothing);
      final leave = find.text('Maybe later');
      await tester.ensureVisible(leave);
      await tester.tap(leave);
      await tester.pumpAndSettle();
      expect(find.text('Home'), findsOneWidget);
      expect(prefs.recentRooms, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'YouTube preview explains host control without disclosing a legacy creator or media ID',
    (tester) async {
      await tester.pumpWidget(
        app(
          await testPrefs(),
          JoinPartyScreen(
            api: fakeApi({
              'GET /api/voice': {'enabled': true},
            }),
            party: PartyInfo(
              id: 'ABCDEFGH',
              title: 'Test night',
              hostUserId: 'legacy-id',
              mediaId: 'media-id-01',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('host controls playback'), findsOneWidget);
      expect(find.textContaining('legacy-id'), findsNothing);
      expect(find.textContaining('media-id-01'), findsNothing);
      expect(find.text('VOICE AVAILABLE'), findsOneWidget);
      expect(find.textContaining('microphone off'), findsOneWidget);
    },
  );
}
