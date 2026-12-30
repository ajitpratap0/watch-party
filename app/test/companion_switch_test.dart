import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/party/companion_room.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/prefs/app_prefs.dart';
import 'package:watch_party/ui/glass.dart';

import 'support/harness.dart';

class _Session extends FakeSession {
  _Session() {
    client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
  }

  final reports = <double>[];
  final countdowns = <double?>[];
  int now = 10000;

  @override
  int serverNow() => now;
  @override
  void reportPosition(double pos) => reports.add(pos);
  @override
  void countdown([double? pos]) => countdowns.add(pos);

  void showTitle(
    String mediaId, {
    String? title,
    bool playing = false,
    int? refTime,
    int version = 1,
    double position = 0,
  }) {
    const me = Member(id: 'me', name: 'Me');
    show(
      me: me,
      members: const [me],
      host: me.id,
      state: PlaybackState(
        mediaId: mediaId,
        mediaTitle: title,
        playing: playing,
        position: position,
        refTime: refTime ?? now,
        rate: 1,
        version: version,
      ),
    );
  }
}

void main() {
  void expectManualReset(WidgetTester tester, String appName) {
    expect(
      find.text(
        'Match your manual time to $appName before starting the countdown.',
      ),
      findsOneWidget,
    );
    final manual = tester.widget<Text>(find.byKey(const ValueKey('my-clock')));
    final room = tester.widget<Text>(find.byKey(const ValueKey('host-clock')));
    expect(manual.data, room.data);
    expect(find.text('You’re in sync with the host'), findsNothing);
  }

  Future<_Session> mount(WidgetTester tester) async {
    final session = _Session()..showTitle('nf:first');
    addTearDown(session.dispose);
    await tester.pumpWidget(
      app(
        await testPrefs({'watch_place': 'phone'}),
        Scaffold(
          body: ListenableBuilder(
            listenable: session,
            builder: (_, _) => CompanionPanel(session: session),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Manual time'));
    await tester.pump();
    return session;
  }

  testWidgets(
    'a continuous heartbeat while typing uses the current room clock',
    (tester) async {
      final session = await mount(tester);
      session.showTitle('nf:first', playing: true);
      await tester.pump();
      await tester.tap(find.byTooltip('Edit manual time'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '4218');
      session.now += 1250;
      session.showTitle('nf:first', playing: true, version: 2, position: 1.25);
      await tester.pump();
      await tester.tap(find.text('Use time'));
      await tester.pumpAndSettle();
      expect(session.reports, isEmpty);
      session.now += 500;
      await tester.tap(find.text('I’m here'));
      expect(session.reports, [2538.5]);
    },
  );

  for (final change in ['episode', 'seek', 'account', 'clock', 'handover']) {
    testWidgets(
      'a delayed manual confirmation cannot survive a changed $change',
      (tester) async {
        final session = await mount(tester);
        session.showTitle('nf:first', playing: true);
        await tester.pump();
        final start = tester
            .widget<PrimaryPill>(find.byType(PrimaryPill))
            .onPressed!;
        await tester.tap(find.byTooltip('Edit manual time'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), '4218');
        await tester.pump();
        final confirm = tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Use time'))
            .onPressed!;
        switch (change) {
          case 'episode':
            session.showTitle('nf:first', title: 'Next', version: 2);
          case 'seek':
            session.showTitle(
              'nf:first',
              playing: true,
              position: 60,
              version: 2,
            );
          case 'account':
            final prefs = PrefsScope.of(tester.element(find.byType(TextField)));
            await prefs.bindAccount('new');
          case 'clock':
            session.client.clock.reset();
          case 'handover':
            session.show(
              me: session.me!,
              members: session.members,
              host: 'other',
            );
        }
        confirm();
        start();
        await tester.pumpAndSettle();
        expect(session.countdowns, isEmpty);
        expect(session.reports, isEmpty);
        expect(find.text('42:18'), findsNothing);
        expect(find.text('Preview 42:18'), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final next in ['nf:second', 'pv:another']) {
    testWidgets('new title $next resets the previous title offset', (
      tester,
    ) async {
      final session = await mount(tester);
      await tester.tap(find.text('+10'));
      await tester.pump();
      await tester.tap(find.text('I’m here'));
      expect(session.reports, [10]);

      session.showTitle(next, version: 2);
      await tester.pump();
      expectManualReset(
        tester,
        next.startsWith('pv:') ? 'Prime Video' : 'Netflix',
      );
      await tester.tap(find.text('I’m here'));
      await tester.tap(find.textContaining('Start 3-2-1'));
      expect(session.reports, [10, 0]);
      expect(session.countdowns, [0]);
    });
  }

  testWidgets('a new episode title resets offsets for the same provider ID', (
    tester,
  ) async {
    final session = await mount(tester);
    session.showTitle('nf:first', title: 'Episode 1');
    await tester.pump();
    await tester.tap(find.text('+10'));
    await tester.pump();
    session.showTitle('nf:first', title: 'Episode 2', version: 2);
    await tester.pump();
    expectManualReset(tester, 'Netflix');
    await tester.tap(find.text('I’m here'));
    expect(session.reports, [0]);
  });

  testWidgets('pause and play on the same title preserve the viewer offset', (
    tester,
  ) async {
    final session = await mount(tester);
    await tester.tap(find.text('+10'));
    await tester.pump();
    session.showTitle('nf:first', playing: true, version: 2);
    await tester.pump();
    await tester.tap(find.text('I’m here'));
    session.showTitle('nf:first', version: 3);
    await tester.pump();
    await tester.tap(find.text('I’m here'));
    expect(session.reports, [10, 10]);
    expect(find.text('You’re 10s ahead, pause for 10s'), findsOneWidget);
  });

  testWidgets('same-title seek and countdown reset manual advice', (
    tester,
  ) async {
    final session = await mount(tester);
    for (final pending in [false, true]) {
      await tester.tap(find.text('+10'));
      await tester.pump();
      session.showTitle(
        'nf:first',
        playing: true,
        position: 60,
        refTime: session.now + (pending ? 3500 : 0),
        version: pending ? 3 : 2,
      );
      await tester.pump();
      expect(find.text('You’re 10s ahead, pause for 10s'), findsNothing);
      await tester.tap(find.text('I’m here'));
    }
    expect(session.reports, [60, 60]);
  });

  testWidgets('continuous playback preserves manual advice', (tester) async {
    final session = await mount(tester);
    session.showTitle('nf:first', playing: true);
    await tester.pump();
    await tester.tap(find.text('+10'));
    await tester.pump();
    session.now += 1000;
    session.showTitle('nf:first', playing: true, position: 1, version: 2);
    await tester.pump();
    expect(find.text('You’re 10s ahead, pause for 10s'), findsOneWidget);
    await tester.tap(find.text('I’m here'));
    expect(session.reports, [11]);
  });

  testWidgets('new title does not inherit the previous countdown completion', (
    tester,
  ) async {
    final session = await mount(tester);
    session.showTitle('nf:first', playing: true, refTime: session.now + 1000);
    await tester.pump();
    expect(find.text('1'), findsOneWidget);
    session.showTitle('nf:second', playing: true);
    await tester.pump();
    expect(find.text('Play!'), findsNothing);
    expect(find.text('Room clock running'), findsOneWidget);
  });
}
