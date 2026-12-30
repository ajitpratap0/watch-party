import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/apps/companion.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/party/companion_room.dart';
import 'package:watch_party/party/companion_time.dart';
import 'package:watch_party/party/create_party_screen.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/ui/glass.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:watch_party/sync/protocol.dart';

import 'support/harness.dart';

PlaybackState _state({
  String? mediaId = 'nf:80100172',
  bool playing = true,
  double position = 754,
  int refTime = 10000,
  int version = 4,
}) => PlaybackState(
  mediaId: mediaId,
  playing: playing,
  position: position,
  refTime: refTime,
  rate: 1,
  version: version,
  mediaTitle: 'Stranger Things',
);

/// Records what the panel sends instead of sending it.
class _RecordingSession extends FakeSession {
  final sent = <String>[];
  int nowMs = 0;
  @override
  int serverNow() {
    clockReads++;
    return nowMs;
  }

  int clockReads = 0;
  @override
  void countdown([double? pos]) => sent.add('countdown $pos');
  @override
  void reportPosition(double pos) => sent.add('at $pos');
  @override
  void pause(double pos) => sent.add('pause $pos');
  void changed() => notifyListeners();
}

class _CompanionSink implements WebSocketSink {
  final sent = <Map<String, dynamic>>[];
  bool fail = false;
  @override
  void add(Object? data) {
    if (fail) throw StateError('socket write failed');
    sent.add(jsonDecode(data! as String) as Map<String, dynamic>);
  }

  @override
  Future<void> close([int? closeCode, String? closeReason]) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CompanionChannel implements WebSocketChannel {
  @override
  int? closeCode;
  final incoming = StreamController<dynamic>();
  @override
  final _CompanionSink sink = _CompanionSink();
  @override
  Stream<dynamic> get stream => incoming.stream;
  @override
  Future<void> get ready async {}
  void welcome({String host = 'me', bool playing = false, int refTime = 0}) =>
      incoming.add(
        jsonEncode({
          't': 'welcome',
          'you': {'id': 'me', 'name': 'Me'},
          'host': host,
          'members': [
            {'id': 'me', 'name': 'Me'},
            {'id': 'other', 'name': 'Other'},
          ],
          'state': {
            'mediaId': 'nf:80100172',
            'mediaTitle': 'Stranger Things',
            'playing': playing,
            'position': 754,
            'refTime': refTime,
            'rate': 1,
            'version': 4,
          },
          'voice': [],
          'now': 0,
        }),
      );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('registry', () {
    test('looks apps up by media id; YouTube ids are not companion', () {
      expect(CompanionApp.forMediaId('nf:80100172')?.name, 'Netflix');
      expect(CompanionApp.forMediaId('pv:0QK1TABCDE')?.appId, 'prime');
      expect(CompanionApp.forMediaId('dQw4w9WgXcQ'), isNull);
      expect(CompanionApp.forMediaId('zz:1'), CompanionApp.unknown);
      expect(isCompanionId('zz:1'), isTrue);
      expect(isCompanionId('hs:q-abc'), isTrue);
      expect(isCompanionId(null), isFalse);
    });

    test('every non-YouTube streaming app has a companion entry', () {
      for (final app in StreamingApp.all.where((a) => !a.playsInApp)) {
        expect(CompanionApp.forAppId(app.id), isNotNull, reason: app.id);
      }
      expect(CompanionApp.forAppId('jiohotstar')?.prefix, 'hs');
      final prefixes = CompanionApp.all.map((a) => a.prefix).toList();
      expect(prefixes.toSet().length, prefixes.length);
    });

    test('mirrors server/src/companion.ts', () {
      final server = File('../server/src/companion.ts');
      if (!server.existsSync()) return;
      final src = server.readAsStringSync();
      final prefixes = RegExp(r'prefix: "([a-z0-9]+)"')
          .allMatches(src)
          .map((m) => m.group(1))
          .toList();
      final packages = RegExp(r'androidPackage: "([^"]+)"')
          .allMatches(src)
          .map((m) => m.group(1))
          .toList();
      expect(prefixes, CompanionApp.all.map((a) => a.prefix).toList());
      expect(packages, CompanionApp.all.map((a) => a.androidPackage).toList());
    });

    test('deep-links a known title id, else searches, else opens the app', () {
      final nf = CompanionApp.forMediaId('nf:1')!;
      expect(
        nf.launchUri('nf:80100172').toString(),
        'https://www.netflix.com/title/80100172',
      );
      expect(
        nf.launchUri('nf:q-abc', 'Stranger Things').toString(),
        'https://www.netflix.com/search?q=Stranger%20Things',
      );
      final hs = CompanionApp.forMediaId('hs:x')!;
      expect(
        hs.launchUri('hs:q-abc', 'RRR & more').toString(),
        'https://www.hotstar.com/in/explore?search_query=RRR%20%26%20more',
      );
      expect(
        CompanionApp.forMediaId('z5:x')!.launchUri('z5:q-abc').toString(),
        'https://www.zee5.com/',
      );
      expect(
        nf.storeUrl,
        'https://play.google.com/store/apps/details?id=com.netflix.mediaclient',
      );
    });

    test('reads title ids from pasted links', () {
      final nf = CompanionApp.forMediaId('nf:1')!;
      final pv = CompanionApp.forMediaId('pv:1')!;
      expect(
        nf.refFromLink('https://www.netflix.com/in/title/80100172'),
        '80100172',
      );
      expect(
        nf.refFromLink('netflix.com/watch/81231974?trackId=1'),
        '81231974',
      );
      expect(
        pv.refFromLink('https://www.primevideo.com/detail/0QK1TABCDEFGH/'),
        '0QK1TABCDEFGH',
      );
      expect(nf.refFromLink('hello'), isNull);
      expect(
        nf.mediaIdFor(link: 'netflix.com/title/80100172', nowMs: 1),
        'nf:80100172',
      );
      final fresh = nf.mediaIdFor(link: '', nowMs: 1700000000000);
      expect(fresh, startsWith('nf:q-'));
      // Fits the server's MEDIA_ID check.
      expect(RegExp(r'^[A-Za-z0-9_:\-]{1,64}$').hasMatch(fresh), isTrue);
    });
  });

  test('manual time accepts compact digits or complete clock fields up to 48 hours', () {
    for (final (entry, seconds) in [
      ('4218', 2538),
      ('42:18', 2538),
      ('0:01', 1),
      ('0000', 0),
      ('1:02:03', 3723),
      ('10203', 3723),
      ('010203', 3723),
      ('48:00:00', 172800),
      ('480000', 172800),
    ]) {
      expect(parseCompanionTime(entry), seconds, reason: entry);
    }
    for (final entry in [
      '',
      '-1',
      '-00:01',
      '+1:00',
      '0:60',
      '1:60:00',
      '12:3',
      '1:2:03',
      '12::34',
      '00:00:60',
      '6000',
      '9999',
      '48:00:01',
      '480001',
      '49:00:00',
      '1e15',
      '1.20',
      '42999x',
      '123456789',
      '1:23:45:00',
    ]) {
      expect(parseCompanionTime(entry), isNull, reason: entry);
    }
  });

  group('countdown math', () {
    test('playback holds at pos until the countdown ends', () {
      final s = _state(refTime: 10000 + countdownMs);
      expect(s.countdownRemaining(10000), countdownMs);
      expect(s.expectedPosition(10000), 754);
      expect(s.expectedPosition(12000), 754);
      expect(s.countdownRemaining(10000 + countdownMs), 0);
      expect(
        s.expectedPosition(10000 + countdownMs + 2000),
        closeTo(756, 1e-9),
      );
      expect(_state(playing: false).countdownRemaining(0), 0);
    });

    test('labels: get ready, 3, 2, 1, then nothing', () {
      expect(countdownLabel(3500), 'Get ready');
      expect(countdownLabel(3000), '3');
      expect(countdownLabel(2001), '3');
      expect(countdownLabel(2000), '2');
      expect(countdownLabel(1000), '1');
      expect(countdownLabel(1), '1');
      expect(countdownLabel(0), isNull);
      expect(countdownLabel(-50), isNull);
    });
  });

  group('offset text', () {
    test('advice says what to do', () {
      expect(offsetAdvice(4.2), 'You’re 4s ahead, pause for 4s');
      expect(offsetAdvice(-3.6), 'You’re 4s behind, skip ahead 4s');
      expect(offsetAdvice(0.4), 'You’re in sync with the host');
      expect(offsetAdvice(65), 'You’re 1:05 ahead, pause for 1:05');
    });

    test('chips and report offsets', () {
      expect(offsetChip(4), '+4s');
      expect(offsetChip(-2.4), '−2s');
      expect(offsetChip(0.2), 'in sync');
      final room = _state(position: 100, refTime: 0);
      // At server time 10 s the room is at 110 s; the member said 114.
      final r = PositionReport(from: 'u2', pos: 114, at: 10000);
      expect(reportOffset(r, room), closeTo(4, 1e-9));
    });
  });

  group('protocol', () {
    test('decodes at reports and mediaTitle', () {
      final m = ServerMessage.fromJson({
        't': 'at',
        'from': 'u2',
        'pos': 754,
        'at': 99,
      });
      expect(m, isA<PositionReport>());
      expect((m as PositionReport).pos, 754.0);
      final s = PlaybackState.fromJson({
        'mediaId': 'nf:1',
        'playing': false,
        'position': 0,
        'refTime': 1,
        'rate': 1,
        'version': 1,
        'mediaTitle': 'Dark',
      });
      expect(s.mediaTitle, 'Dark');
    });

    test('encodes countdown, at and titled load', () {
      expect(Outgoing.countdown(), {'t': 'ctl', 'op': 'countdown'});
      expect(Outgoing.countdown(12.5), {
        't': 'ctl',
        'op': 'countdown',
        'pos': 12.5,
      });
      expect(Outgoing.at(754), {'t': 'at', 'pos': 754.0});
      expect(Outgoing.load('nf:1', title: 'Dark'), {
        't': 'ctl',
        'op': 'load',
        'mediaId': 'nf:1',
        'title': 'Dark',
      });
      expect(Outgoing.load('abc'), {
        't': 'ctl',
        'op': 'load',
        'mediaId': 'abc',
      });
    });
  });

  group('CompanionPanel', () {
    Future<_RecordingSession> pumpPanel(
      WidgetTester tester, {
      required PlaybackState state,
      required int now,
      bool host = true,
      bool manual = true,
    }) async {
      final prefs = await testPrefs();
      final s = _RecordingSession()..nowMs = now;
      s.client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
      const me = Member(id: 'u1', name: 'Kabir');
      const other = Member(id: 'u2', name: 'Priya');
      s.show(
        members: const [me, other],
        me: me,
        host: host ? 'u1' : 'u2',
        state: state,
      );
      await tester.pumpWidget(
        app(
          prefs,
          Scaffold(
            body: SingleChildScrollView(child: CompanionPanel(session: s)),
          ),
        ),
      );
      if (manual) {
        await tester.tap(find.text('Manual time'));
        await tester.pump();
      }
      return s;
    }

    testWidgets('a better clock sample can advance the pending Play cue', (
      tester,
    ) async {
      final channel = _CompanionChannel();
      final client = PartyClient(
        uri: () async => Uri.parse('ws://test'),
        now: () => 10000,
        connect: (_) => channel,
      );
      final session = PartySession('ABCDEFGH', client);
      addTearDown(() async {
        session.dispose();
        await client.close();
        await channel.incoming.close();
      });
      await tester.pump();
      channel.welcome(host: 'other', playing: true, refTime: 10500);
      channel.incoming.add(jsonEncode({'t': 'pong', 'c': 8800, 's': 9400}));
      await tester.pump();
      await tester.pumpWidget(
        app(
          await testPrefs({'watch_place': 'phone'}),
          Scaffold(body: CompanionPanel(session: session)),
        ),
      );
      expect(find.text('1'), findsOneWidget);
      // The second sample has a lower RTT and moves the server estimate
      // ahead of the start before the previous 500 ms timer fires.
      channel.incoming.add(jsonEncode({'t': 'pong', 'c': 9990, 's': 10505}));
      await tester.pump();
      expect(session.serverNow(), 10510);
      expect(find.text('Play!'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('idle paused panel requests no periodic clock refresh', (
      tester,
    ) async {
      final s = await pumpPanel(
        tester,
        state: _state(playing: false),
        now: 10000,
      );
      final start = s.clockReads;
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(s.clockReads - start, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
      'report, start and pause use the clock at tap, between frames',
      (tester) async {
        final s = await pumpPanel(tester, state: _state(), now: 10000);
        s.nowMs += 250;
        await tester.tap(find.text('I’m here'));
        s.nowMs += 250;
        await tester.tap(find.textContaining('Start 3-2-1'));
        // Netflix holds further commands until an authoritative update.
        await tester.tap(find.byTooltip('Pause room clock'));
        expect(s.sent, ['at 754.25', 'countdown 754.5']);
        s.state = _state(version: 5);
        s.changed();
        await tester.pump();
        s.nowMs += 250;
        await tester.tap(find.byTooltip('Pause room clock'));
        expect(s.sent, ['at 754.25', 'countdown 754.5', 'pause 754.75']);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('paused manual time previews, cancels and confirms locally', (
      tester,
    ) async {
      final s = await pumpPanel(tester, state: _state(playing: false), now: 0);
      s.client.clock.reset();
      s.changed();
      await tester.pump();
      await tester.tap(find.text('+10'));
      await tester.pump();
      await tester.tap(find.byTooltip('Edit manual time'));
      await tester.pumpAndSettle();
      final input = find.byType(TextField);
      await tester.enterText(input, '4218');
      await tester.pump();
      expect(find.text('Preview 42:18'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('12:44'), findsOneWidget);
      await tester.tap(find.byTooltip('Edit manual time'));
      await tester.pumpAndSettle();
      await tester.enterText(input, '1:02:03');
      await tester.pump();
      expect(find.text('Preview 1:02:03'), findsOneWidget);
      await tester.tap(find.text('Use time'));
      await tester.pumpAndSettle();
      expect(s.sent, isEmpty);
      expect(find.text('1:02:03'), findsOneWidget);
      await tester.tap(find.text('I’m here'));
      expect(s.sent, ['at 3723.0']);
      await tester.tap(find.textContaining('Start 3-2-1'));
      expect(s.sent, ['at 3723.0', 'countdown 3723.0']);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    for (final host in [false, true]) {
      testWidgets('paused controls work before calibration (host=$host)', (
        tester,
      ) async {
        final session = await pumpPanel(
          tester,
          state: _state(playing: false),
          now: -86400000,
          host: host,
        );
        session.client.clock.reset();
        await tester.pump(const Duration(milliseconds: 250));
        expect(session.clockReady, isFalse);
        expect(find.text('Room clock paused'), findsOneWidget);
        await tester.tap(find.text('+1'));
        await tester.pump();
        await tester.tap(find.text('I’m here'));
        expect(session.sent, ['at 755.0']);
        if (host) {
          await tester.tap(find.textContaining('Start 3-2-1'));
          expect(session.sent, ['at 755.0', 'countdown 755.0']);
          session.state = _state(position: 755, refTime: 20000, version: 5);
          session.changed();
          await tester.pump(const Duration(milliseconds: 250));
          expect(find.text('Calibrating clock…'), findsOneWidget);
          expect(
            tester.widget<PrimaryPill>(find.byType(PrimaryPill)).onPressed,
            isNull,
          );
          final report = tester.widget<GlassPillButton>(
            find.widgetWithText(GlassPillButton, 'I’m here'),
          );
          expect(report.onPressed, isNull);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    testWidgets(
      'Netflix start is single-send and a pending countdown can be canceled',
      (tester) async {
        final s = await pumpPanel(
          tester,
          state: _state(playing: false),
          now: 10000,
          manual: false,
        );
        expect(find.text('2 together'), findsOneWidget);
        expect(find.byTooltip('Set starting time'), findsOneWidget);
        final start = find.textContaining('Start 3-2-1');
        await tester.tap(start);
        await tester.tap(start);
        expect(s.sent, ['countdown 754.0']);
        s.state = _state(refTime: 10000 + countdownMs, version: 5);
        s.changed();
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.text('Cancel countdown'));
        await tester.tap(find.text('Cancel countdown'));
        expect(s.sent, ['countdown 754.0', 'pause 754.0']);
        s.state = _state(playing: false, version: 6);
        s.nowMs += countdownMs;
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('Play!'), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('Pause is single-send until the room responds or times out', (
      tester,
    ) async {
      final session = await pumpPanel(
        tester,
        state: _state(),
        now: 10000,
        manual: false,
      );
      final pause = find.text('Pause room clock');
      await tester.tap(pause);
      await tester.tap(pause);
      await tester.pump();
      expect(session.sent, ['pause 754.0']);
      await tester.pump(const Duration(seconds: 6));
      await tester.tap(pause);
      expect(session.sent, ['pause 754.0', 'pause 754.0']);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
      'Netflix guest can see the host and catch up without room controls',
      (tester) async {
        final s = await pumpPanel(
          tester,
          state: _state(),
          now: 10000,
          manual: false,
          host: false,
        );
        expect(find.text('Change episode'), findsNothing);
        expect(find.byTooltip('Set starting time'), findsNothing);
        await tester.tap(find.text('2 together'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('Priya'), findsOneWidget);
        expect(find.text('Host'), findsOneWidget);
        Navigator.of(tester.element(find.text('Priya'))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.text('Catch up'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.textContaining('12:49'), findsWidgets);
        expect(s.sent, isEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('a guest cannot get a Play cue from a disconnected clock', (
      tester,
    ) async {
      final s = await pumpPanel(
        tester,
        state: _state(refTime: 13000),
        now: 10000,
        host: false,
      );
      expect(find.text('3'), findsOneWidget);
      s.status = ConnectionStatus.reconnecting;
      s.nowMs = 13000;
      s.changed();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Play!'), findsNothing);
      expect(find.text('Press play in Netflix now.'), findsNothing);
      expect(find.text('Calibrating clock…'), findsOneWidget);
    });

    testWidgets('shows the countdown, then the host clock', (tester) async {
      final s = await pumpPanel(
        tester,
        state: _state(refTime: 10000 + countdownMs),
        now: 10000,
      );
      expect(find.text('Get ready'), findsOneWidget);
      expect(find.text('Open in Netflix'), findsOneWidget);
      expect(find.text('Stranger Things'), findsOneWidget);
      for (final (wait, beat) in [(500, '3'), (1000, '2')]) {
        s.nowMs += wait;
        await tester.pump(Duration(milliseconds: wait));
        expect(find.text(beat), findsOneWidget);
      }
      final instruction = find.text(
        'Press play in Netflix when the countdown ends.',
      );
      expect(
        tester.getTopLeft(instruction).dy,
        lessThan(tester.getTopLeft(find.text('+1')).dy),
      );
      s.nowMs += 1000;
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('1'), findsOneWidget);
      s.nowMs += 1000;
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Play!'), findsOneWidget);
      expect(find.text('Press play in Netflix now.'), findsOneWidget);
      s.nowMs += 1499;
      await tester.pump(const Duration(milliseconds: 1499));
      expect(find.text('Play!'), findsOneWidget);
      s.nowMs += 1;
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.text('Play!'), findsNothing);
      s.nowMs += 3500;
      await tester.pump(const Duration(milliseconds: 3500));
      expect(find.text('12:39'), findsWidgets);
      expect(find.text('Your manual time'), findsOneWidget);
      expect(find.byKey(const ValueKey('host-clock')), findsOneWidget);
      expect(find.text('You’re in sync with the host'), findsNothing);
      expect(find.text('Room clock running'), findsOneWidget);
    });

    testWidgets(
      'moving time rebases at confirmation and follows the live clock',
      (tester) async {
        final s = await pumpPanel(
          tester,
          state: _state(),
          now: 10000,
          host: false,
        );
        await tester.tap(find.byTooltip('Edit manual time'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), '4218');
        await tester.pump();
        s.nowMs = 12500;
        await tester.tap(find.text('Use time'));
        await tester.pumpAndSettle();
        expect(find.text('42:18'), findsOneWidget);
        expect(find.textContaining('Start 3-2-1'), findsNothing);
        expect(s.sent, isEmpty);
        s.nowMs += 1250;
        await tester.tap(find.text('I’m here'));
        expect(s.sent, ['at 2539.25']);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('manual time cannot share beyond the cap even between frames', (
      tester,
    ) async {
      final s = await pumpPanel(
        tester,
        state: _state(position: 172800),
        now: 10000,
      );
      await tester.tap(find.text('I’m here'));
      s.nowMs++;
      await tester.tap(find.text('I’m here'));
      await tester.tap(find.textContaining('Start 3-2-1'));
      expect(s.sent, ['at 172800.0']);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
      'visible clock changes at the next second and skips idle frames',
      (tester) async {
        final s = await pumpPanel(tester, state: _state(), now: 10250);
        final start = s.clockReads;
        for (final step in [200, 200, 200, 149]) {
          s.nowMs += step;
          await tester.pump(Duration(milliseconds: step));
        }
        expect(s.clockReads, start);
        expect(find.text('12:34'), findsWidgets);
        s.nowMs += 1;
        await tester.pump(const Duration(milliseconds: 1));
        expect(find.text('12:35'), findsWidgets);
        expect(s.clockReads, start + 1);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'a hidden panel stops moving clock and report timers, then catches up',
      (tester) async {
        final s = await pumpPanel(tester, state: _state(), now: 10000);
        s.positionReports['u2'] = const PositionReport(
          from: 'u2',
          pos: 754,
          at: 10000,
        );
        final visible = ValueNotifier(true);
        addTearDown(visible.dispose);
        await tester.pumpWidget(
          app(
            await testPrefs(),
            Scaffold(
              body: SingleChildScrollView(
                child: ValueListenableBuilder<bool>(
                  valueListenable: visible,
                  builder: (_, show, _) => Offstage(
                    offstage: !show,
                    child: CompanionPanel(session: s, visible: show),
                  ),
                ),
              ),
            ),
          ),
        );
        expect(find.text('Reported just now'), findsOneWidget);
        visible.value = false;
        await tester.pump();
        final start = s.clockReads;
        s.nowMs += 30000;
        await tester.pump(const Duration(seconds: 30));
        expect(s.clockReads, start);
        visible.value = true;
        await tester.pump();
        expect(find.text('Older report · 30s ago'), findsOneWidget);
        expect(find.text('13:04'), findsWidgets);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('the stepper reports a position and advises', (tester) async {
      final s = await pumpPanel(
        tester,
        state: _state(playing: false, position: 754),
        now: 0,
        host: false,
      );
      expect(find.textContaining('Pause Netflix at 12:34'), findsOneWidget);
      await tester.tap(find.text('+1'));
      await tester.tap(find.text('+1'));
      await tester.tap(find.text('+1'));
      await tester.tap(find.text('+1'));
      await tester.pump();
      expect(find.text('You’re 4s ahead, pause for 4s'), findsOneWidget);
      expect(find.text('12:38'), findsOneWidget);
      await tester.tap(find.text('I’m here'));
      expect(s.sent, ['at 758.0']);
      // Guests can't start a countdown.
      expect(find.textContaining('Start 3-2-1'), findsNothing);
    });

    testWidgets('the host starts a countdown from the stepper', (tester) async {
      final s = await pumpPanel(
        tester,
        state: _state(playing: false, position: 754),
        now: 0,
      );
      await tester.tap(find.text('−10'));
      await tester.pump();
      await tester.tap(find.textContaining('Start 3-2-1'));
      expect(s.sent, ['countdown 744.0']);
      await tester.pump();
      expect(find.text('12:24'), findsOneWidget);
      s.state = _state(position: 744, refTime: countdownMs, version: 5);
      s.changed();
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('my-clock'))).data,
        '12:24',
      );
      expect(find.text('Get ready'), findsOneWidget);
    });

    testWidgets('offline pause and report controls reject stale callbacks', (
      tester,
    ) async {
      final s = await pumpPanel(tester, state: _state(), now: 10000);
      final pause = tester
          .widget<GlassIconButton>(
            find.byWidgetPredicate(
              (widget) =>
                  widget is GlassIconButton &&
                  widget.tooltip == 'Pause room clock',
            ),
          )
          .onPressed!;
      final report = tester
          .widget<GlassPillButton>(
            find.widgetWithText(GlassPillButton, 'I’m here'),
          )
          .onPressed!;
      s.status = ConnectionStatus.reconnecting;
      pause();
      report();
      s.changed();
      await tester.pump();
      expect(s.sent, isEmpty);
      expect(
        tester
            .widget<GlassIconButton>(
              find.byWidgetPredicate(
                (widget) =>
                    widget is GlassIconButton &&
                    widget.tooltip == 'Pause room clock',
              ),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<GlassPillButton>(
              find.widgetWithText(GlassPillButton, 'I’m here'),
            )
            .onPressed,
        isNull,
      );
      // The local stepper remains usable during reconnect.
      await tester.tap(find.text('−10'));
      await tester.pump();
      expect(find.text('12:24'), findsOneWidget);
    });

    for (final writeFailure in [false, true]) {
      testWidgets(
        '${writeFailure ? 'failed write' : 'disconnect'} preserves adjustment until explicit retry after welcome',
        (tester) async {
          final channels = <_CompanionChannel>[];
          final client = PartyClient(
            uri: () async => Uri.parse('ws://test'),
            now: () => 0,
            connect: (_) {
              final channel = _CompanionChannel();
              channels.add(channel);
              return channel;
            },
          );
          final session = PartySession('ABCDEF', client);
          addTearDown(() async {
            session.dispose();
            await client.close();
            for (final channel in channels) {
              await channel.incoming.close();
            }
          });
          await tester.pump();
          channels.single.welcome();
          await tester.pump();
          await tester.pumpWidget(
            app(
              await testPrefs({'watch_place': 'phone'}),
              Scaffold(body: CompanionPanel(session: session)),
            ),
          );
          await tester.tap(find.text('Manual time'));
          await tester.pump();
          await tester.tap(find.text('−10'));
          await tester.pump();
          final countdown = tester
              .widget<PrimaryPill>(find.byType(PrimaryPill))
              .onPressed!;
          if (writeFailure) {
            channels.first.sink.fail = true;
          } else {
            channels.first.incoming.addError(StateError('disconnected'));
            await tester.pump();
          }
          // Also exercise a callback captured before the status rebuild.
          countdown();
          await tester.pump(const Duration(milliseconds: 250));
          expect(find.text('12:24'), findsOneWidget);
          expect(
            tester.widget<PrimaryPill>(find.byType(PrimaryPill)).onPressed,
            isNull,
          );
          final report = tester.widget<GlassPillButton>(
            find.widgetWithText(GlassPillButton, 'I’m here'),
          );
          expect(report.onPressed, isNull);
          expect(
            channels.first.sink.sent.where((m) => m['op'] == 'countdown'),
            isEmpty,
          );
          await tester.pump(const Duration(milliseconds: 600));
          expect(channels, hasLength(2));
          // A connected transport still needs the new membership snapshot.
          countdown();
          await tester.pump(const Duration(milliseconds: 250));
          expect(
            tester.widget<PrimaryPill>(find.byType(PrimaryPill)).onPressed,
            isNull,
          );
          channels.last.welcome();
          await tester.pump(const Duration(milliseconds: 250));
          expect(find.text('12:24'), findsOneWidget);
          expect(
            channels.last.sink.sent.where((m) => m['op'] == 'countdown'),
            isEmpty,
          );
          await tester.tap(find.textContaining('Start 3-2-1'));
          await tester.pump();
          expect(
            channels.last.sink.sent
                .where((m) => m['op'] == 'countdown')
                .toList(),
            [Outgoing.countdown(744)],
          );
          // Only an authoritative room update should consume the adjustment.
          expect(find.text('12:24'), findsOneWidget);
          channels.last.welcome(host: 'other');
          await tester.pump(const Duration(milliseconds: 250));
          countdown();
          expect(
            channels.last.sink.sent.where((m) => m['op'] == 'countdown'),
            hasLength(1),
          );
          expect(find.textContaining('Start 3-2-1'), findsNothing);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }

    for (final localNow in [-86400000, 86400000]) {
      for (final host in ['me', 'other']) {
        testWidgets(
          'playing clock waits for calibration on welcome and reconnect ($localNow, $host)',
          (tester) async {
            final channels = <_CompanionChannel>[];
            final client = PartyClient(
              uri: () async => Uri.parse('ws://test'),
              now: () => localNow,
              connect: (_) {
                final channel = _CompanionChannel();
                channels.add(channel);
                return channel;
              },
            );
            final session = PartySession('ABCDEF', client);
            addTearDown(() async {
              session.dispose();
              await client.close();
              for (final channel in channels) {
                await channel.incoming.close();
              }
            });
            await tester.pump();
            channels.single.welcome(host: host, playing: true, refTime: 10000);
            await tester.pump();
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
            for (var connection = 0; connection < 2; connection++) {
              expect(session.ready, isTrue);
              expect(session.clockReady, isFalse);
              expect(find.text('Calibrating clock…'), findsOneWidget);
              expect(find.text('Room clock running'), findsNothing);
              expect(find.byKey(const ValueKey('countdown')), findsNothing);
              expect(
                tester
                    .widget<Text>(find.byKey(const ValueKey('host-clock')))
                    .data,
                '12:34',
              );
              expect(
                tester
                    .widget<GlassPillButton>(
                      find.widgetWithText(GlassPillButton, 'I’m here'),
                    )
                    .onPressed,
                isNull,
              );
              if (host == 'me') {
                expect(
                  tester
                      .widget<PrimaryPill>(find.byType(PrimaryPill))
                      .onPressed,
                  isNull,
                );
                expect(
                  tester
                      .widget<GlassIconButton>(
                        find.byWidgetPredicate(
                          (w) =>
                              w is GlassIconButton &&
                              w.tooltip == 'Pause room clock',
                        ),
                      )
                      .onPressed,
                  isNull,
                );
              }
              // The real client calibrates before publishing this pong.
              channels.last.incoming.add(
                jsonEncode({'t': 'pong', 'c': localNow, 's': 12000}),
              );
              await tester.pump();
              expect(session.clockReady, isTrue);
              expect(find.text('Calibrating clock…'), findsNothing);
              expect(find.text('Room clock running'), findsOneWidget);
              expect(
                tester
                    .widget<Text>(find.byKey(const ValueKey('host-clock')))
                    .data,
                '12:36',
              );
              final report = tester
                  .widget<GlassPillButton>(
                    find.widgetWithText(GlassPillButton, 'I’m here'),
                  )
                  .onPressed!;
              final pause = host == 'me'
                  ? tester
                        .widget<GlassIconButton>(
                          find.byWidgetPredicate(
                            (w) =>
                                w is GlassIconButton &&
                                w.tooltip == 'Pause room clock',
                          ),
                        )
                        .onPressed
                  : null;
              final countdown = host == 'me'
                  ? tester
                        .widget<PrimaryPill>(find.byType(PrimaryPill))
                        .onPressed
                  : null;
              channels.last.sink.sent.clear();
              // A retained callback must recheck readiness before a rebuild.
              client.clock.reset();
              report();
              pause?.call();
              countdown?.call();
              expect(channels.last.sink.sent, isEmpty);
              if (connection == 0) {
                channels.last.incoming.addError(StateError('offline'));
                await tester.pump();
                await tester.pump(const Duration(milliseconds: 600));
                expect(channels, hasLength(2));
                channels.last.welcome(
                  host: host,
                  playing: true,
                  refTime: 10000,
                );
                await tester.pump();
              }
            }
            await tester.pumpWidget(const SizedBox.shrink());
          },
        );
      }
    }

    testWidgets('countdown starts displaying only after calibration', (
      tester,
    ) async {
      final s = await pumpPanel(
        tester,
        state: _state(refTime: 10000 + countdownMs),
        now: -86400000,
      );
      s.client.clock.reset();
      s.changed();
      await tester.pump();
      expect(find.byKey(const ValueKey('countdown')), findsNothing);
      expect(find.text('Calibrating clock…'), findsOneWidget);
      s.nowMs = 12000;
      s.client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
      s.changed();
      await tester.pump();
      expect(find.text('2'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('member reports show as chips', (tester) async {
      final s = await pumpPanel(
        tester,
        state: _state(playing: false, position: 754),
        now: 0,
      );
      s.positionReports['u2'] = const PositionReport(
        from: 'u2',
        pos: 758,
        at: 0,
      );
      s.changed();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Priya +4s'), findsOneWidget);
    });
  });

  testWidgets('create offers SonyLIV alongside the other companion services', (
    tester,
  ) async {
    tester.view.physicalSize = phone * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      app(await testPrefs(), CreatePartyScreen(api: fakeApi())),
    );
    expect(find.text('SonyLIV'), findsOneWidget);
    await tester.ensureVisible(find.text('SonyLIV'));
    await tester.tap(find.text('SonyLIV'));
    await tester.pump();
    expect(find.text('Paste a SonyLIV link (optional)'), findsOneWidget);
  });

  testWidgets('create: picking Netflix asks what you are watching', (
    tester,
  ) async {
    tester.view.physicalSize = phone * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final prefs = await testPrefs();
    await tester.pumpWidget(app(prefs, CreatePartyScreen(api: fakeApi())));
    expect(find.text('Paste a YouTube link'), findsOneWidget);
    await tester.tap(find.text('Netflix'));
    await tester.pump();
    expect(find.text('What are you watching?'), findsOneWidget);
    expect(find.text('Paste a Netflix link (optional)'), findsOneWidget);
    await tester.tap(find.text('Launch watch room'));
    await tester.pump();
    expect(find.text('Add what you’re watching on Netflix.'), findsOneWidget);
  });
}
