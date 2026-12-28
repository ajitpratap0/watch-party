import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';

class _Socket extends PartyClient {
  _Socket() : super(uri: () async => Uri.parse('ws://test')) {
    calibrate();
  }

  int now = 10000;
  void calibrate() => clock.addSample(sentMs: 0, receivedMs: 0, serverMs: 1000);
  @override
  int serverNow() => clock.serverNow(now);

  final frames = StreamController<ServerMessage>.broadcast(sync: true);
  final states = StreamController<ConnectionStatus>.broadcast(sync: true);
  final sent = <Map<String, Object?>>[];
  @override
  Stream<ServerMessage> get messages => frames.stream;
  @override
  Stream<ConnectionStatus> get status => states.stream;
  @override
  ConnectionStatus currentStatus = ConnectionStatus.connected;
  @override
  void start() => states.add(currentStatus);
  @override
  void send(Map<String, Object?> msg) => sent.add(msg);
  @override
  Future<void> close() async {
    await states.close();
    await frames.close();
    await super.close();
  }

  void receive(Map<String, dynamic> frame) =>
      frames.add(ServerMessage.fromJson(frame)!);

  void welcome({
    String you = 'guest',
    Object? capability = true,
    String? media = 'nf:series',
    bool playing = false,
  }) {
    receive({
      't': 'welcome',
      'you': _member(you),
      'host': 'host',
      'members': [_member('host'), _member('guest'), _member('other')],
      'now': serverNow(),
      'appId': 'netflix',
      'chatOn': false,
      'voiceOn': false,
      'watchTogether': ?capability,
      'state': _state(media: media, playing: playing),
    });
  }

  void watch({
    int version = 4,
    String host = 'host',
    List<String> ready = const [],
    List<String> requests = const [],
  }) {
    receive({
      't': 'watch',
      'host': host,
      'version': version,
      'ready': [
        for (final id in ready)
          {
            'from': id,
            'status': id == 'guest' ? 'wait' : 'ready',
            'expiresAt': 131000,
          },
      ],
      'requests': [
        for (final id in requests)
          {'from': id, 'id': 'req-$id', 'expiresAt': 41000},
      ],
    });
  }

  void members(String host, List<String> ids) => receive({
    't': 'members',
    'host': host,
    'members': ids.map(_member).toList(),
  });
}

Map<String, dynamic> _member(String id) => {'id': id, 'name': id};

Map<String, dynamic> _state({
  String? media = 'nf:series',
  int version = 4,
  bool playing = false,
  int refTime = 10000,
}) => {
  'mediaId': media,
  'playing': playing,
  'position': 20,
  'refTime': refTime,
  'rate': 1,
  'version': version,
};

void main() {
  late _Socket socket;
  late PartySession room;
  late bool current;
  setUp(() {
    current = true;
    socket = _Socket();
    room = PartySession('ABCDEFGH', socket, isCurrent: () => current);
  });
  tearDown(() => room.dispose());

  test(
    'only a true capability and a loaded Netflix title enable watch actions',
    () {
      for (final capability in [null, false, 1, 'true']) {
        socket.welcome(you: 'host', capability: capability);
        expect(room.watchTogether, isFalse);
        room.setReadiness('ready');
        room.startWatchCountdown(20, 15000);
        room.countdown(20);
        room.pause(20);
        room.reportPosition(20);
        expect(socket.sent, [
          Outgoing.countdown(20),
          Outgoing.pause(20, 11000),
          Outgoing.at(20),
        ]);
        socket.sent.clear();
      }
      for (final media in [null, 'youtuBe1234', 'pv:series']) {
        socket.welcome(you: 'host', media: media);
        expect(room.watchTogether, isFalse);
        room.setReadiness('wait');
        room.startWatchCountdown(20, 15000);
        expect(socket.sent, isEmpty);
      }
      socket.receive({
        't': 'state',
        'by': 'host',
        'state': _state(version: 5, media: 'nf:q-123'),
      });
      expect(room.watchTogether, isTrue);
      socket.welcome(capability: null);
      expect(room.watchTogether, isFalse);
    },
  );

  test(
    'check-ins are voluntary and scoped to the current member list and version',
    () {
      socket.welcome();
      expect(socket.sent, isEmpty);
      for (final status in ['ready', 'wait', 'clear', 'invalid']) {
        room.setReadiness(status);
      }
      room.askToPause();
      room.pause(10);
      room.countdown();
      expect(socket.sent, [
        for (final status in ['ready', 'wait', 'clear'])
          {'t': 'watch', 'op': 'ready', 'version': 4, 'status': status},
      ]);
      expect(room.watchReadiness, isEmpty);
      socket.watch(ready: ['host', 'guest', 'unknown']);
      expect(room.watchReadiness, {'host': 'ready', 'guest': 'wait'});
      socket.watch(version: 3);
      socket.watch(host: 'other');
      expect(room.watchReadiness.length, 2);
      socket.members('host', ['host', 'other']);
      socket.members('host', ['host', 'other', 'guest']);
      expect(room.watchReadiness, {'host': 'ready'});
      socket.watch();
      expect(room.watchReadiness, isEmpty);
      socket.watch(ready: ['guest']);
      socket.receive({'t': 'state', 'by': 'host', 'state': _state(version: 5)});
      expect(room.watchReadiness, isEmpty);
      socket.watch(ready: ['host']);
      expect(room.watchReadiness, isEmpty);
    },
  );

  test(
    'host controls are versioned, bounded and wait for clock confirmation',
    () {
      socket.welcome(you: 'host');
      final before = room.state;
      room.countdown();
      room.startWatchCountdown(42, 15000);
      room.startWatchCountdown(10, 5000);
      room.startWatchCountdown(-1, 3500);
      room.pause(double.nan);
      room.pause(48 * 3600 + 1);
      room.pause(32);
      expect(socket.sent, [
        {
          't': 'watch',
          'op': 'countdown',
          'version': 4,
          'pos': 20,
          'delayMs': 3500,
        },
        {
          't': 'watch',
          'op': 'countdown',
          'version': 4,
          'pos': 42,
          'delayMs': 15000,
        },
        {'t': 'watch', 'op': 'pause', 'version': 4, 'pos': 32},
      ]);
      expect(room.state, same(before));
      socket.receive({
        't': 'state',
        'by': 'host',
        'state': _state(version: 5, playing: true, refTime: 26000),
      });
      expect(room.state.countdownRemaining(room.serverNow()), 15000);
      room.pause(20);
      expect(socket.sent.last, {
        't': 'watch',
        'op': 'pause',
        'version': 5,
        'pos': 20,
      });
      expect(room.state.playing, isTrue);
    },
  );

  test('the host can pause at server time beyond the 48-hour input limit', () {
    socket.welcome(playing: true);
    room.pauseWatch();
    expect(socket.sent, isEmpty);
    socket.welcome(you: 'host', playing: true);
    socket.now += const Duration(hours: 48).inMilliseconds;
    final position = room.state.expectedPosition(room.serverNow());
    expect(position, greaterThan(48 * 3600));
    room.pauseWatch(position);
    expect(socket.sent, isEmpty);
    room.pauseWatch();
    expect(socket.sent.single, {'t': 'watch', 'op': 'pause', 'version': 4});
    expect(room.state.playing, isTrue);
  });

  test('only the requester sees their own request and can withdraw while the host is present', () {
    socket.welcome(playing: true);
    room.setReadiness('ready');
    room.withdrawPause();
    room.askToPause();
    expect(room.pauseRequests, isEmpty);
    socket.watch(requests: ['guest', 'other']);
    expect(room.pauseRequests.single.id, 'req-guest');
    room.resolvePause('req-guest', accept: true);
    room.askToPause();
    room.withdrawPause();
    socket.members('host', ['guest', 'other']);
    room.askToPause();
    expect(room.pauseRequests, isEmpty);
    socket.members('host', ['host', 'guest', 'other']);
    expect(room.pauseRequests, isEmpty);
    expect(socket.sent, [
      {'t': 'watch', 'op': 'ask', 'version': 4, 'host': 'host'},
      {'t': 'watch', 'op': 'withdraw', 'version': 4, 'id': 'req-guest'},
    ]);
    expect(room.state.playing, isTrue);
  });

  test(
    'a fresh pause request targets the new host on an unchanged timeline',
    () {
      socket.welcome(playing: true);
      room.askToPause();
      socket.members('other', ['host', 'guest', 'other']);
      room.askToPause();
      expect(socket.sent, [
        {'t': 'watch', 'op': 'ask', 'version': 4, 'host': 'host'},
        {'t': 'watch', 'op': 'ask', 'version': 4, 'host': 'other'},
      ]);
    },
  );

  test(
    'host resolution checks the live request and waits for authoritative pause',
    () {
      socket.welcome(you: 'host', playing: true);
      room.askToPause();
      socket.watch(requests: ['host', 'guest', 'other', 'absent']);
      expect(room.pauseRequests.map((r) => r.from), ['guest', 'other']);
      room.resolvePause('stale', accept: true);
      room.resolvePause('req-other', accept: false);
      socket.watch(requests: ['guest']);
      room.resolvePause('req-other', accept: true);
      room.resolvePause('req-guest', accept: true);
      expect(room.state.playing, isTrue);
      socket.members('other', ['host', 'guest', 'other']);
      socket.watch(requests: ['guest']);
      expect(room.pauseRequests, isEmpty);
      room.resolvePause('req-guest', accept: true);
      expect(socket.sent, [
        {'t': 'watch', 'op': 'decline', 'version': 4, 'id': 'req-other'},
        {'t': 'watch', 'op': 'accept', 'version': 4, 'id': 'req-guest'},
      ]);
    },
  );

  test(
    'signals wait for fresh clock calibration and cannot outlive a timeline',
    () {
      socket.welcome(playing: true);
      socket.clock.reset();
      socket.watch(requests: ['guest']);
      room.askToPause();
      expect(room.pauseRequests, isEmpty);
      expect(socket.sent, isEmpty);
      socket.calibrate();
      socket.frames.add(const Pong(clientSent: 0, serverTime: 1000));
      expect(room.pauseRequests.single.from, 'guest');
      socket.receive({
        't': 'state',
        'by': 'host',
        'state': _state(version: 5, playing: true, refTime: 26000),
      });
      room.askToPause();
      expect(room.pauseRequests, isEmpty);
      expect(socket.sent, isEmpty);
      socket.now += 15000;
      room.askToPause();
      expect(socket.sent.single, {
        't': 'watch',
        'op': 'ask',
        'version': 5,
        'host': 'host',
      });
    },
  );

  test('malformed snapshots cannot replace valid check-ins', () {
    socket.welcome();
    socket.watch(ready: ['guest']);
    for (final status in ['clear', 'other']) {
      expect(
        () => socket.receive({
          't': 'watch',
          'version': 4,
          'host': 'host',
          'ready': [
            {'from': 'host', 'status': status, 'expiresAt': 120000},
          ],
          'requests': [],
        }),
        throwsFormatException,
      );
    }
    expect(() => socket.watch(ready: ['host', 'host']), throwsFormatException);
    expect(
      () => socket.receive({
        't': 'watch',
        'version': 4,
        'host': 'host',
        'ready': [],
        'requests': [
          for (final id in ['guest', 'other'])
            {'from': id, 'id': 'same-request', 'expiresAt': 41000},
        ],
      }),
      throwsFormatException,
    );
    expect(room.watchReadiness, {'guest': 'wait'});
  });

  testWidgets('server time expires signals and notifies an idle roster', (
    tester,
  ) async {
    // Bind the socket subscriptions inside the widget test's timer zone.
    final socket = _Socket();
    final room = PartySession('ABCDEFGH', socket);
    addTearDown(room.dispose);
    socket.welcome();
    socket.watch(ready: ['guest']);
    var updates = 0;
    room.addListener(() => updates++);
    socket.now += 120000;
    expect(room.watchReadiness, isEmpty);
    await tester.pump(const Duration(seconds: 120));
    expect(updates, 1);
    socket.now = 10000;
    socket.welcome(you: 'host', playing: true);
    socket.watch(requests: ['guest']);
    expect(room.pauseRequests.single.expiresAt, 41000);
    socket.now += 30000;
    expect(room.pauseRequests, isEmpty);
    room.resolvePause('req-guest', accept: true);
    expect(socket.sent, isEmpty);
    await tester.pump(const Duration(seconds: 30));
  });

  test(
    'reconnect or an account switch cannot expose or replay old signals',
    () {
      socket.welcome(playing: true);
      socket.watch(requests: ['guest']);
      socket.states.add(socket.currentStatus = ConnectionStatus.reconnecting);
      expect(room.pauseRequests, isEmpty);
      socket.states.add(socket.currentStatus = ConnectionStatus.connected);
      room.askToPause();
      room.reportPosition(12);
      room.countdown(10);
      room.pause(10);
      socket.welcome(playing: true);
      expect(room.pauseRequests, isEmpty);
      socket.watch(requests: ['guest']);
      current = false;
      expect(room.watchTogether, isFalse);
      expect(room.pauseRequests, isEmpty);
      room.withdrawPause();
      expect(socket.sent, isEmpty);
    },
  );

  test('reports include the Netflix version, reject stale frames and retain legacy reports', () {
    socket.welcome();
    room.reportPosition(18);
    expect(socket.sent.single, {'t': 'at', 'version': 4, 'pos': 18});
    void report(int? version) => socket.receive({
      't': 'at',
      'from': 'host',
      'pos': 20,
      'at': 10000,
      'version': ?version,
    });
    report(3);
    report(5);
    expect(room.positionReports, isEmpty);
    report(4);
    expect(room.positionReports['host']!.version, 4);
    socket.receive({'t': 'state', 'by': 'host', 'state': _state(version: 5)});
    expect(room.positionReports, isEmpty);
    report(null);
    expect(room.positionReports['host']!.version, isNull);
  });
}
