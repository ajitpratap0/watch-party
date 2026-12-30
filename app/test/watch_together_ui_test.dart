import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/party/companion_room.dart';
import 'package:watch_party/prefs/app_prefs.dart';
import 'package:watch_party/sync/protocol.dart';

import 'support/harness.dart';

const _maya = Member(id: 'm', name: 'Maya');
const _ari = Member(id: 'a', name: 'Ari');

class _Room extends FakeSession {
  final sent = <String>[];
  int now = 11000;
  @override
  bool watchTogether = true;
  @override
  Map<String, String> watchReadiness = {};
  @override
  List<PauseRequest> pauseRequests = [];
  @override
  int serverNow() => now;
  @override
  void setReadiness(String status) => sent.add(status);
  @override
  void askToPause() => sent.add('ask');
  @override
  void withdrawPause() => sent.add('withdraw');
  @override
  void resolvePause(String id, {required bool accept}) =>
      sent.add('resolve $id $accept');
  @override
  void startWatchCountdown(double position, int delayMs) =>
      sent.add('start $position $delayMs');
  @override
  void pause(double pos) => sent.add('pause $pos');
  @override
  void pauseWatch([double? position]) =>
      sent.add(position == null ? 'pause at server time' : 'pause $position');

  void update() => notifyListeners();

  void playback({
    bool playing = false,
    int ref = 11000,
    double position = 720,
  }) {
    state = PlaybackState(
      mediaId: 'nf:123456',
      mediaTitle: 'Night Shift · S1 E3',
      playing: playing,
      position: position,
      refTime: ref,
      rate: 1,
      version: state.version + 1,
    );
    update();
  }
}

void main() {
  late _Room room;
  late AppPrefs prefs;
  const request = PauseRequest(from: 'a', id: 'r1', expiresAt: 80000);

  Future<void> mount(
    WidgetTester tester, {
    bool host = false,
    bool enabled = true,
    bool playing = false,
  }) async {
    prefs = await testPrefs();
    await prefs.bindAccount('one');
    room = _Room()
      ..watchTogether = enabled
      ..show(members: const [_maya, _ari], me: host ? _maya : _ari, host: 'm')
      ..playback(playing: playing);
    room.client.clock.addSample(sentMs: 0, serverMs: 1000, receivedMs: 0);
    addTearDown(room.dispose);
    await tester.pumpWidget(
      app(
        prefs,
        Scaffold(
          body: SingleChildScrollView(
            child: ListenableBuilder(
              listenable: room,
              builder: (_, _) =>
                  CompanionPanel(session: room, openUrl: (_) async => true),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> tap(WidgetTester tester, String label) async {
    final target = find.text(label);
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pump();
  }

  testWidgets(
    'opening Netflix is not a check-in, and readiness follows the room',
    (tester) async {
      await mount(tester);
      await tap(tester, 'Open Netflix');
      expect(room.sent, isEmpty);
      expect(find.text('0 of 2 ready'), findsOneWidget);
      await tap(tester, 'I’m ready at 12:00');
      expect(room.sent, ['ready']);
      expect(find.text('0 of 2 ready'), findsOneWidget);
      room.watchReadiness = {'a': 'ready', 'm': 'ready'};
      room.update();
      await tester.pump();
      expect(find.text('Both ready'), findsOneWidget);
      await tap(tester, 'I need a minute');
      expect(room.sent, ['ready', 'wait']);
      room.watchReadiness['a'] = 'wait';
      room.update();
      await tester.pump();
      expect(find.textContaining('1 of 2 ready'), findsOneWidget);
      await tap(tester, 'Clear check-in');
      expect(room.sent.last, 'clear');
      await tap(tester, '2 watching on Netflix');
      await tester.pumpAndSettle();
      expect(find.text('Host · Ready'), findsOneWidget);
      expect(find.text('You · Guest · Needs time'), findsOneWidget);
      room.watchReadiness.clear();
      room.update();
      await tester.pump();
      expect(find.textContaining('Not checked in'), findsNWidgets(2));
      await prefs.bindAccount('two');
      await tester.pump();
      expect(find.text('Ari'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'host can wait or override, start once and cancel on server acknowledgement',
    (tester) async {
      await mount(tester, host: true);
      room.watchReadiness['a'] = 'wait';
      room.update();
      await tester.pump();
      await tap(tester, '15s to switch');
      await tap(tester, 'Start countdown');
      expect(find.textContaining('Ari needs time'), findsOneWidget);
      await tap(tester, 'Wait');
      expect(room.sent, isEmpty);
      await tap(tester, 'Start countdown');
      await tap(tester, 'Start anyway');
      expect(room.sent, ['start 720.0 15000']);
      expect(find.byKey(const ValueKey('countdown')), findsNothing);
      room.playback(playing: true, ref: 26000);
      await tester.pump();
      expect(find.text('15'), findsOneWidget);
      expect(find.textContaining('12:00'), findsWidgets);
      final local = DateTime.fromMillisecondsSinceEpoch(25000);
      expect(
        find.textContaining(
          '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}:25',
        ),
        findsOneWidget,
      );
      await tap(tester, 'Cancel countdown');
      expect(room.sent.last, 'pause 720.0');
      room.playback();
      room.now = 26001;
      await tester.pump(const Duration(seconds: 15));
      expect(find.text('Play!'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'a wait override cannot cross accounts, a handover or a changed version',
    (tester) async {
      await mount(tester, host: true);
      room.watchReadiness['a'] = 'wait';
      room.update();
      await tester.pump();
      await tap(tester, 'Start countdown');
      final override = tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Start anyway'),
          )
          .onPressed!;
      room.hostId = 'a';
      override();
      room.hostId = 'm';
      await prefs.bindAccount('two');
      override();
      room.playback();
      override();
      await tester.pump();
      expect(room.sent, isEmpty);
      expect(find.text('Start anyway'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('short countdown is voluntary and double taps send only once', (
    tester,
  ) async {
    await mount(tester, host: true);
    final start = find.text('Start countdown');
    await tester.ensureVisible(start);
    await tester.tap(start);
    await tester.tap(start);
    expect(room.sent, ['start 720.0 3500']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('manual countdown reads a moving clock at the tap', (
    tester,
  ) async {
    await mount(tester, host: true, playing: true);
    await tap(tester, 'My time');
    await tap(tester, '+10');
    room.now += 800;
    await tap(tester, 'Start from 12:10');
    expect(room.sent, ['start 730.8 3500']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a moving start beyond the manual limit is rejected at the tap', (
    tester,
  ) async {
    await mount(tester, host: true);
    room.playback(playing: true, position: 172800);
    await tester.pump();
    await tap(tester, 'My time');
    room.now += 800;
    await tap(tester, 'Start from 48:00:00');
    expect(room.sent, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a long countdown shows each beat and rejects late cancellation',
    (tester) async {
      await mount(tester, host: true);
      room.playback(playing: true, ref: room.now + 15000);
      await tester.pump();
      for (var beat = 15; beat > 0; beat--) {
        expect(find.text('$beat'), findsOneWidget);
        room.now += 1000;
        if (beat == 1) {
          tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Cancel countdown'),
              )
              .onPressed!();
          expect(room.sent, isEmpty);
        }
        await tester.pump(const Duration(seconds: 1));
      }
      expect(find.text('Play!'), findsOneWidget);
      room.now += 1000;
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Play!'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('a hidden manual offset cannot change the shared start', (
    tester,
  ) async {
    await mount(tester, host: true);
    await tap(tester, 'My time');
    await tap(tester, '+10');
    expect(find.text('Start from 12:10'), findsOneWidget);
    await tap(tester, 'Hide my time');
    expect(find.textContaining('ahead'), findsNothing);
    await tap(tester, 'Start countdown');
    expect(room.sent, ['start 720.0 3500']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a clock reset cannot bypass a needs-time check', (tester) async {
    await mount(tester, host: true);
    final start = tester
        .widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Start countdown'),
        )
        .onPressed!;
    room.client.clock.reset();
    start();
    expect(room.sent, isEmpty);
    // The real session notifies listeners when it refreshes calibration.
    room.update();
    await tester.pump();
    expect(room.sent, isEmpty);
    expect(find.text('Checking readiness…'), findsOneWidget);
    room.watchReadiness['a'] = 'wait';
    room.client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
    room.update();
    await tester.pump();
    await tap(tester, 'Start countdown');
    expect(find.text('Wait'), findsOneWidget);
    expect(room.sent, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('guest requests and withdraws without moving the clock', (
    tester,
  ) async {
    await mount(tester, playing: true);
    await tap(tester, 'Ask to pause');
    expect(find.text('Withdraw request'), findsNothing);
    room.pauseRequests = [request];
    room.update();
    await tester.pump();
    await tap(tester, 'Withdraw request');
    expect(room.sent, ['ask', 'withdraw']);
    expect(find.text('Playing'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('ordinary pause uses server time even beyond the manual limit', (
    tester,
  ) async {
    await mount(tester, host: true, playing: true);
    room.now += maxReportPosition * 1000;
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      room.state.expectedPosition(room.now),
      greaterThan(maxReportPosition),
    );
    await tap(tester, 'Pause for everyone');
    expect(room.sent, ['pause at server time']);
    expect(find.text('Playing'), findsOneWidget);
    room.playback(position: maxReportPosition + 1.25);
    await tester.pump(const Duration(milliseconds: 200));
    final start = find.widgetWithText(FilledButton, 'Start countdown');
    expect(tester.widget<FilledButton>(start).onPressed, isNull);
    expect(find.textContaining('48:00:00'), findsOneWidget);
    await tap(tester, 'My time');
    expect(find.text('Choose a time up to 48:00:00.'), findsOneWidget);
    await tap(tester, 'Hide my time');
    room.playback(position: maxReportPosition.toDouble());
    await tester.pump(const Duration(milliseconds: 200));
    await tap(tester, 'Start countdown');
    expect(room.sent.last, 'start 172800.0 3500');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final accept in [true, false]) {
    testWidgets('host resolves a live pause request (accept=$accept)', (
      tester,
    ) async {
      await mount(tester, host: true, playing: true);
      room.pauseRequests = [request];
      room.update();
      await tester.pump();
      expect(find.text('Ari asked to pause'), findsOneWidget);
      await tap(tester, accept ? 'Pause for everyone' : 'Keep going');
      expect(room.sent, ['resolve r1 $accept']);
      expect(find.text('Playing'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'an expired or replaced request cannot be accepted from an old prompt',
    (tester) async {
      await mount(tester, host: true, playing: true);
      room.pauseRequests = [request];
      room.update();
      await tester.pump();
      final old = tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Pause for everyone'),
          )
          .onPressed!;
      room.pauseRequests = [
        const PauseRequest(from: 'a', id: 'r2', expiresAt: 90000),
      ];
      old();
      expect(room.sent, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'play cue needs a witnessed countdown and a current foreground clock',
    (tester) async {
      await mount(tester);
      room.playback(playing: true, ref: 12000);
      await tester.pump();
      expect(find.text('1'), findsOneWidget);
      room.now = 12000;
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Play!'), findsOneWidget);
      room.playback(playing: true, ref: 13000);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      room.now = 13000;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Play!'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('a sheet covering the deadline must not replay Play', (
    tester,
  ) async {
    await mount(tester);
    room.playback(playing: true, ref: 12000);
    await tester.pump();
    expect(find.text('Ask to pause'), findsNothing);
    await tap(tester, '2 watching on Netflix');
    await tester.pumpAndSettle();
    room.now = 12100;
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Play!'), findsNothing);
    expect(find.text('Ask to pause'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('legacy rooms keep the original controls', (tester) async {
    await mount(tester, host: true, enabled: false);
    expect(find.textContaining('Start 3-2-1'), findsOneWidget);
    expect(find.text('15s to switch'), findsNothing);
    expect(find.text('I need a minute'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('large text on a small phone keeps both roles accessible', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 600);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await mount(tester, host: true);
    await tap(tester, '15s to switch');
    await tap(tester, 'Start countdown');
    room.me = _ari;
    room.playback();
    await tester.pump();
    await tap(tester, 'I’m ready at 12:00');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final host in [false, true]) {
    testWidgets('${host ? 'Pausing' : 'Asking to pause'} comes first on a TV', (
      tester,
    ) async {
      await mount(tester, host: host, playing: true);
      await prefs.setWatchPlace(WatchPlace.tv);
      await tester.pump();
      final label = host ? 'Pause for everyone' : 'Ask to pause';
      final pause = find.text(label);
      expect(
        tester.getTopLeft(pause).dy,
        lessThan(tester.getTopLeft(find.textContaining('I’m at').last).dy),
      );
      await tap(tester, label);
      expect(room.sent, hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final place in [WatchPlace.tv, WatchPlace.laptop]) {
    for (final host in [false, true]) {
      testWidgets('${place.name} keeps ${host ? 'host' : 'guest'} controls', (
        tester,
      ) async {
        await mount(tester, host: host);
        await prefs.setWatchPlace(place);
        await tester.pump();
        Future<void> tap(String label) async {
          await tester.ensureVisible(find.text(label));
          await tester.tap(find.text(label));
          await tester.pump();
        }

        if (host) {
          await tap('+10');
          await tap('15s to switch');
          await tap('+10'); // The longer countdown stays chosen.
          await tap('Start from 12:20');
          expect(room.sent, ['start 740.0 15000']);
        } else {
          await tap('I need a minute');
          expect(room.sent, ['wait']);
          room.watchReadiness = {'a': 'wait'};
          room.update();
          await tester.pump();
          await tap('I’m ready at 12:00');
          expect(room.sent, ['wait', 'ready']);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }
}
