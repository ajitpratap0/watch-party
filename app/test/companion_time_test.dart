import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/party/companion_time.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/prefs/app_prefs.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/ui/glass.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'support/harness.dart';

class _Sink implements WebSocketSink {
  final actions = <Map<String, dynamic>>[];
  bool fail = false;

  @override
  void add(Object? data) {
    final frame = jsonDecode(data as String) as Map<String, dynamic>;
    if (frame['t'] == 'ping') return;
    if (fail) throw StateError('connection lost');
    actions.add(frame);
  }

  @override
  Future<void> close([int? closeCode, String? closeReason]) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Socket implements WebSocketChannel {
  final input = StreamController<dynamic>();
  @override
  final _Sink sink = _Sink();
  @override
  int? closeCode;
  @override
  Stream<dynamic> get stream => input.stream;
  @override
  Future<void> get ready async {}
  void send(Map<String, Object?> message) => input.add(jsonEncode(message));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, Object?> _state({
  bool playing = false,
  double pos = 754,
  int ref = 10000,
  double rate = 1,
  String title = 'Episode 1',
  int version = 1,
}) => {
  'mediaId': 'nf:123456',
  'mediaTitle': title,
  'playing': playing,
  'position': pos,
  'refTime': ref,
  'rate': rate,
  'version': version,
};

void main() {
  test('timestamps require complete fields, bounded minutes and seconds', () {
    for (final entry in {
      '00:00': 0,
      '12:34': 754,
      '59:59': 3599,
      '1:00:00': 3600,
      '47:59:59': 172799,
      '48:00:00': 172800,
    }.entries) {
      expect(parseCompanionStartTime(entry.key), entry.value);
    }
    for (final invalid in [
      '',
      '  ',
      '12',
      '1:2',
      '1:02',
      '4218',
      '10203',
      '480000',
      '60:00',
      '00:60',
      '0:60:00',
      '01:2:03',
      '48:00:01',
      '49:00:00',
      '-1:20',
      '12:34.0',
      '+1:02',
      '12:34:56:78',
      '01:00x',
      'NaN',
      '000:00:00',
    ]) {
      expect(parseCompanionStartTime(invalid), isNull, reason: invalid);
    }
  });

  late PartySession room;
  late AppPrefs prefs;
  late _Socket socket;
  late int now;
  const members = [
    {'id': 'me', 'name': 'Ari'},
    {'id': 'host', 'name': 'Maya'},
  ];

  void welcome(String host, Map<String, Object?> state) => socket.send({
    't': 'welcome',
    'you': members.first,
    'host': host,
    'members': members,
    'state': state,
    'now': now,
  });

  void pong([int? sent]) =>
      socket.send({'t': 'pong', 'c': sent ?? now, 's': now});

  Future<void> mount(
    WidgetTester tester, {
    bool host = false,
    bool measured = true,
    Map<String, Object?>? state,
  }) async {
    now = 10000;
    prefs = await testPrefs();
    await prefs.bindAccount('first');
    room = PartySession(
      'ABCDEFGH',
      PartyClient(
        uri: () async => Uri.parse('ws://test'),
        now: () => now,
        connect: (_) => socket = _Socket(),
      ),
    );
    addTearDown(room.dispose);
    await tester.pump();
    welcome(host ? 'me' : 'host', state ?? _state(playing: !host));
    if (measured) pong();
    await tester.pumpWidget(
      app(
        prefs,
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => host
                  ? showCompanionStartTime(context, room)
                  : showCompanionCatchUp(context, room),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  VoidCallback submit(WidgetTester tester) =>
      tester.widget<PrimaryPill>(find.byType(PrimaryPill)).onPressed!;

  testWidgets('host validates, sends one pause and waits for server state', (
    tester,
  ) async {
    await mount(tester, host: true, measured: false);
    await tester.enterText(find.byType(TextField), '48:00:01');
    await tester.tap(find.text('Set time'));
    await tester.pump();
    expect(find.textContaining('48:00:00'), findsWidgets);
    expect(socket.sink.actions, isEmpty);
    await tester.enterText(find.byType(TextField), '1:02:03');
    final save = submit(tester);
    save();
    save();
    await tester.pump();
    expect(socket.sink.actions, [Outgoing.pause(3723)]);
    expect(room.state.position, 754);
    expect(find.byType(TextField), findsOneWidget);
    socket.send({
      't': 'state',
      'by': 'me',
      'state': _state(pos: 3723, version: 2),
    });
    await tester.pumpAndSettle();
    expect(room.state.position, 3723);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets(
    'failed write retains the edit through reconnect without resending',
    (tester) async {
      await mount(tester, host: true);
      await tester.enterText(find.byType(TextField), '22:15');
      socket.sink.fail = true;
      final oldSubmit = submit(tester);
      oldSubmit();
      await tester.pump();
      expect(find.text('22:15'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      welcome('me', _state());
      await tester.pumpAndSettle();
      oldSubmit();
      expect(socket.sink.actions, isEmpty);
      submit(tester)();
      expect(socket.sink.actions, [Outgoing.pause(1335)]);
    },
  );

  testWidgets(
    'a different update never confirms an edit and no retry is automatic',
    (tester) async {
      await mount(tester, host: true, state: _state(playing: true));
      await tester.enterText(find.byType(TextField), '48:00:00');
      submit(tester)();
      socket.send({
        't': 'state',
        'by': 'me',
        'state': _state(pos: 57, version: 2),
      });
      await tester.pumpAndSettle();
      expect(find.text('48:00:00'), findsOneWidget);
      await tester.pump(const Duration(seconds: 9));
      expect(find.textContaining('Time unconfirmed'), findsOneWidget);
      expect(socket.sink.actions, [Outgoing.pause(172800, now)]);
      expect(room.state.position, 57);
      submit(tester)();
      expect(socket.sink.actions, hasLength(2));
    },
  );

  for (final change in ['account', 'host', 'episode', 'disconnect']) {
    Future<void> changeRoom(WidgetTester tester) async {
      switch (change) {
        case 'account':
          await prefs.bindAccount('second');
        case 'host':
          socket.send({
            't': 'members',
            'members': members,
            'host': room.isHost ? 'host' : 'me',
          });
        case 'episode':
          socket.send({
            't': 'state',
            'by': 'host',
            'state': _state(title: 'Episode 2', version: 2),
          });
        case 'disconnect':
          unawaited(socket.input.close());
      }
      await tester.pumpAndSettle();
    }

    testWidgets('stale edit is blocked after a change in $change', (
      tester,
    ) async {
      await mount(tester, host: true);
      await tester.enterText(find.byType(TextField), '22:15');
      final save = submit(tester);
      await changeRoom(tester);
      save();
      expect(socket.sink.actions, isEmpty);
      if (change != 'disconnect') expect(find.text('22:15'), findsNothing);
    });

    testWidgets('the old private cue disappears after a change in $change', (
      tester,
    ) async {
      await mount(tester);
      expect(find.text('12:49'), findsOneWidget);
      await changeRoom(tester);
      expect(find.text('12:49'), findsNothing);
      expect(socket.sink.actions, isEmpty);
    });
  }

  testWidgets('a paused target needs only welcome, even at large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(960, 1800);
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await mount(tester, measured: false, state: _state());
    now += 30000;
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('12:34'), findsOneWidget);
    expect(find.textContaining('Stay paused'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(socket.sink.actions, isEmpty);
  });

  testWidgets(
    'wait for server time, respect rate and countdown, then hold the target',
    (tester) async {
      await mount(
        tester,
        measured: false,
        state: _state(playing: true, ref: 13000, rate: 1.5),
      );
      expect(find.text('12:52'), findsNothing);
      pong();
      await tester.pumpAndSettle();
      expect(find.text('12:52'), findsOneWidget);
      expect(find.textContaining('15 seconds'), findsOneWidget);
      now += 4000;
      await tester.pump(const Duration(seconds: 4));
      expect(find.text('12:52'), findsOneWidget);
      expect(find.textContaining('11 seconds'), findsOneWidget);
      now += 11000;
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Press play now'), findsOneWidget);
      now += 2000;
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('12:52'), findsNothing);
      expect(find.text('Press play now'), findsNothing);
      await tester.tap(find.text('New target'));
      await tester.pump();
      expect(find.text('13:17'), findsOneWidget);
      expect(socket.sink.actions, isEmpty);
    },
  );

  testWidgets('a missed cue never flashes play on a late frame', (
    tester,
  ) async {
    await mount(tester);
    now += 18000;
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('12:49'), findsNothing);
    expect(find.text('Press play now'), findsNothing);
    expect(find.text('New target'), findsOneWidget);
    expect(socket.sink.actions, isEmpty);
  });

  testWidgets(
    'a changed timeline cancels the cue even without a title change',
    (tester) async {
      await mount(tester);
      socket.send({
        't': 'state',
        'by': 'host',
        'state': _state(playing: true, pos: 12, version: 2),
      });
      await tester.pumpAndSettle();
      expect(find.text('12:49'), findsNothing);
      await tester.tap(find.text('New target'));
      await tester.pump();
      expect(find.text('00:27'), findsOneWidget);
      socket.send({'t': 'members', 'members': members, 'host': 'host'});
      await tester.pumpAndSettle();
      expect(find.text('00:27'), findsOneWidget);
      expect(socket.sink.actions, isEmpty);
    },
  );

  testWidgets(
    'foreground return drops the cue and rejects pongs from before resume',
    (tester) async {
      await mount(tester);
      final before = now;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      now += 5000;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      room.refreshCompanionClock();
      await tester.pump();
      pong(before);
      await tester.pump();
      expect(room.clockReady, isFalse);
      expect(find.text('12:49'), findsNothing);
      pong();
      await tester.pumpAndSettle();
      expect(room.clockReady, isTrue);
      expect(find.text('12:49'), findsNothing);
      await tester.tap(find.text('New target'));
      await tester.pump();
      expect(find.text('12:54'), findsOneWidget);
      expect(socket.sink.actions, isEmpty);
    },
  );
}
