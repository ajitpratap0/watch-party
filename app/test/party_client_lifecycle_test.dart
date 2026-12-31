import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class _Sink implements WebSocketSink {
  final sent = <Object?>[];
  int closes = 0;
  @override
  void add(Object? data) => sent.add(data);
  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    closes++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Channel implements WebSocketChannel {
  _Channel({this.handshake});
  final Completer<void>? handshake;
  final incoming = StreamController<dynamic>();
  @override
  final _Sink sink = _Sink();
  @override
  int? closeCode;
  @override
  Stream<dynamic> get stream => incoming.stream;
  @override
  Future<void> get ready => handshake?.future ?? Future.value();
  void send(Map<String, Object?> message) => incoming.add(jsonEncode(message));
  void welcome() => send({
    't': 'welcome',
    'you': {'id': 'me', 'name': 'Me'},
    'host': 'me',
    'members': [
      {'id': 'me', 'name': 'Me'},
    ],
    'state': {
      'mediaId': null,
      'playing': false,
      'position': 0,
      'refTime': 0,
      'rate': 1,
      'version': 0,
    },
    'voice': [],
    'now': 0,
  });
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late PartyClient client;
  late List<_Channel> channels;
  setUp(() => channels = []);
  tearDown(() {
    for (final channel in channels) {
      unawaited(channel.incoming.close());
    }
  });

  Future<void> stop(WidgetTester tester) async {
    var closed = false;
    unawaited(client.close().then((_) => closed = true));
    for (var i = 0; i < 10 && !closed; i++) {
      await tester.pump();
    }
    expect(closed, isTrue);
  }

  void check(String name, Future<void> Function(WidgetTester) body) {
    testWidgets(name, (tester) async {
      try {
        await body(tester);
      } finally {
        await stop(tester);
      }
    });
  }

  _Channel open(Uri _) {
    final channel = _Channel();
    channels.add(channel);
    return channel;
  }

  check('a stalled ticket lookup times out and its late result is ignored', (
    tester,
  ) async {
    final first = Completer<Uri>();
    var lookups = 0;
    client = PartyClient(
      uri: () => ++lookups == 1
          ? first.future
          : Future.value(Uri.parse('ws://current')),
      connect: open,
    );
    client.start();
    await tester.pump();
    await tester.pump(const Duration(seconds: 11));
    await tester.pump(const Duration(milliseconds: 600));
    expect(lookups, 2);
    expect(channels, hasLength(1));
    expect(client.currentStatus, ConnectionStatus.connected);
    first.complete(Uri.parse('ws://expired'));
    await tester.pump();
    expect(channels, hasLength(1));
  });

  check(
    'a stalled handshake closes and a late ready cannot replace the retry',
    (tester) async {
      final first = Completer<void>();
      client = PartyClient(
        uri: () async => Uri.parse('ws://test'),
        connect: (_) {
          final channel = _Channel(handshake: channels.isEmpty ? first : null);
          channels.add(channel);
          return channel;
        },
      );
      client.start();
      await tester.pump();
      await tester.pump(const Duration(seconds: 11));
      await tester.pump(const Duration(milliseconds: 600));
      expect(channels, hasLength(2));
      expect(channels.first.sink.closes, 1);
      first.complete();
      await tester.pump();
      client.send(Outgoing.chat('current'));
      expect(channels.first.sink.sent, isEmpty);
      expect(
        channels.last.sink.sent,
        contains(jsonEncode(Outgoing.chat('current'))),
      );
    },
  );

  check('a failed reconnect cannot replay its buffered room data', (
    tester,
  ) async {
    final failedHandshake = Completer<void>();
    client = PartyClient(
      uri: () async => Uri.parse('ws://test'),
      connect: (_) {
        final channel = _Channel(
          handshake: channels.length == 1 ? failedHandshake : null,
        );
        channels.add(channel);
        return channel;
      },
    );
    final messages = <ServerMessage>[];
    final sub = client.messages.listen(messages.add);
    client.start();
    await tester.pump();
    channels.first.welcome();
    await tester.pump();
    expect(messages, hasLength(1));

    unawaited(channels.first.incoming.close());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(channels, hasLength(2));
    final failed = channels.last;
    // These arrive while ready is pending and must not reach the room after
    // this handshake times out, even if ready later completes successfully.
    failed.welcome();
    failed.send({'t': 'pong', 'c': 0, 's': 9000});
    failed.send({'t': 'err', 'code': 'room_full', 'msg': 'Stale rejection'});
    await tester.pump();
    await tester.pump(const Duration(seconds: 11));
    await tester.pump(const Duration(milliseconds: 1100));
    expect(channels, hasLength(3));
    channels.last.welcome();
    await tester.pump();
    expect(messages, hasLength(2));
    failedHandshake.complete();
    await tester.pump(const Duration(seconds: 1));

    expect(messages.every((message) => message is Welcome), isTrue);
    expect(messages, hasLength(2));
    expect(client.clock.hasEstimate, isFalse);
    expect(client.roomFull, isFalse);
    expect(client.currentStatus, ConnectionStatus.connected);
    expect(failed.sink.closes, 1);
    client.send(Outgoing.chat('rejoined'));
    expect(failed.sink.sent, isEmpty);
    expect(
      channels.last.sink.sent,
      contains(jsonEncode(Outgoing.chat('rejoined'))),
    );
    unawaited(sub.cancel());
    await tester.pump();
  });

  check('a synchronous connection failure retries', (tester) async {
    var attempts = 0;
    client = PartyClient(
      uri: () async => Uri.parse('ws://test'),
      connect: (url) =>
          ++attempts == 1 ? throw StateError('connection failed') : open(url),
    );
    client.start();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(attempts, 2);
    expect(client.currentStatus, ConnectionStatus.connected);
  });

  check(
    'silent sockets retry within the 20-second host grace and reset the clock',
    (tester) async {
      client = PartyClient(
        uri: () async => Uri.parse('ws://test'),
        connect: open,
      );
      final statuses = <ConnectionStatus>[];
      final sub = client.status.listen(statuses.add);
      client.start();
      await tester.pump();
      channels.first.welcome();
      channels.first.send({'t': 'pong', 'c': 0, 's': 0});
      await tester.pump();
      expect(client.clock.hasEstimate, isTrue);
      await tester.pump(const Duration(seconds: 16));
      expect(statuses, contains(ConnectionStatus.reconnecting));
      expect(client.clock.hasEstimate, isFalse);
      await tester.pump(const Duration(milliseconds: 600));
      expect(channels, hasLength(2));
      expect(channels.first.sink.closes, 1);
      unawaited(sub.cancel());
      await tester.pump();
    },
  );

  check('a silent open socket retries within four seconds of a path hint', (
    tester,
  ) async {
    client = PartyClient(
      uri: () async => Uri.parse('ws://test'),
      connect: open,
    );
    client.start();
    await tester.pump();
    channels.single.welcome();
    await tester.pump(const Duration(seconds: 1));
    client.probeConnection();
    await tester.pump(const Duration(seconds: 4));
    expect(channels, hasLength(2));
    expect(channels.first.sink.closes, 1);
    expect(client.currentStatus, ConnectionStatus.connected);
  });

  int lastPing(_Channel channel) {
    final frame = jsonDecode(channel.sink.sent.last as String) as Map;
    expect(frame['t'], 'ping');
    return frame['c'] as int;
  }

  for (final delayMs in [0, 20]) {
    check(
      'a probe sent $delayMs ms before refresh proves liveness but cannot calibrate',
      (tester) async {
        var now = 100;
        client = PartyClient(
          uri: () async => Uri.parse('ws://test'),
          connect: open,
          now: () => now,
        );
        final pongs = <Pong>[];
        final sub = client.messages.listen((message) {
          if (message is Pong) pongs.add(message);
        });
        client.start();
        await tester.pump();
        final channel = channels.single;
        channel.welcome();
        await tester.pump(const Duration(seconds: 1));
        final initial = lastPing(channel);
        channel.send({'t': 'pong', 'c': initial, 's': 200});
        await tester.pump();
        expect(client.clock.hasEstimate, isTrue);

        now++;
        client.probeConnection();
        final probe = lastPing(channel);
        now += delayMs;
        client.refreshClock();
        final refresh = lastPing(channel);
        expect(refresh, now);
        expect(client.clock.hasEstimate, isFalse);
        channel.send({'t': 'pong', 'c': initial, 's': 8000});
        channel.send({'t': 'pong', 'c': probe, 's': 9000});
        await tester.pump();
        expect(client.clock.hasEstimate, isFalse);
        expect(pongs, hasLength(1));

        channel.send({'t': 'pong', 'c': refresh, 's': now + 25});
        await tester.pump();
        expect(client.clock.offsetMs, 25);
        expect(pongs, hasLength(2));
        expect(pongs.last.clientSent, refresh);
        await tester.pump(const Duration(seconds: 4));
        expect(client.currentStatus, ConnectionStatus.connected);
        expect(channel.sink.closes, 0);
        expect(channels, hasLength(1));

        // A new probe in the same millisecond as a reset is a fresh sample.
        client.refreshClock();
        client.probeConnection();
        final fresh = lastPing(channel);
        expect(fresh, isNot(probe));
        channel.send({'t': 'pong', 'c': fresh, 's': now + 50});
        await tester.pump();
        expect(client.clock.offsetMs, 50);
        expect(pongs.last.clientSent, now);
        unawaited(sub.cancel());
      },
    );
  }

  check('a pre-epoch clock pong calibrates without answering the probe', (
    tester,
  ) async {
    client = PartyClient(
      uri: () async => Uri.parse('ws://test'),
      connect: open,
      now: () => -1,
    );
    client.start();
    await tester.pump();
    final channel = channels.single;
    channel.welcome();
    await tester.pump(const Duration(seconds: 1));
    final normal = lastPing(channel);
    client.probeConnection();
    expect(lastPing(channel), isNot(normal));
    channel.send({'t': 'pong', 'c': normal, 's': 100});
    await tester.pump();
    expect(client.serverNow(), 100);
    await tester.pump(const Duration(seconds: 3));
    expect(client.currentStatus, ConnectionStatus.reconnecting);
  });

  check('only the current probe can save a silent socket after a handoff', (
    tester,
  ) async {
    var tickets = 0;
    client = PartyClient(
      uri: () async => Uri.parse('ws://test/${++tickets}'),
      connect: open,
      now: () => 42, // Force a collision with every normal ping timestamp.
    );
    client.start();
    await tester.pump();
    final old = channels.single;
    old.welcome();
    await tester.pump(const Duration(seconds: 1));
    final normal = lastPing(old);
    client.probeConnection();
    final first = lastPing(old);
    expect(first, isNot(normal));
    old.send({'t': 'pong', 'c': first, 's': 42});
    await tester.pump(const Duration(seconds: 1));

    final before = old.sink.sent.length;
    client.probeConnection();
    final current = lastPing(old);
    expect(current, isNot(first));
    await tester.pump(const Duration(milliseconds: 1500));
    client.probeConnection();
    expect(old.sink.sent.length, before + 1);
    old.send({'t': 'pong', 'c': normal, 's': 42});
    old.send({'t': 'pong', 'c': current - .5, 's': 42});
    old.send({'t': 'pong', 'c': first, 's': 42});
    await tester.pump();
    expect(client.currentStatus, ConnectionStatus.connected);

    // Neither the old replies nor the duplicate hint extended the deadline.
    await tester.pump(const Duration(milliseconds: 1500));
    expect(client.currentStatus, ConnectionStatus.reconnecting);
    expect(client.clock.hasEstimate, isFalse);
    expect(old.sink.closes, 1);
    client.probeConnection();
    old.send({'t': 'pong', 'c': current, 's': 42});
    await tester.pump(const Duration(milliseconds: 600));
    expect(tickets, 2);
    final fresh = channels.last;
    fresh.welcome();
    await tester.pump(const Duration(seconds: 4));
    expect(channels, hasLength(2));
    expect(fresh.sink.sent, hasLength(5));
    expect(client.clock.hasEstimate, isFalse);
  });

  check('a 2.5 s probe reply keeps a healthy connection and ping cadence', (
    tester,
  ) async {
    var now = 100;
    client = PartyClient(
      uri: () async => Uri.parse('ws://test'),
      connect: open,
      now: () => now,
    );
    client.start();
    await tester.pump();
    final channel = channels.single;
    channel.welcome();
    await tester.pump(const Duration(seconds: 1));
    expect(channel.sink.sent, hasLength(5));
    client.probeConnection();
    final probe = lastPing(channel);
    await tester.pump(const Duration(milliseconds: 2500));
    now += 2500;
    channel.send({'t': 'pong', 'c': probe, 's': 1350});
    await tester.pump();
    expect(client.clock.bestRttMs, 2500);
    expect(client.clock.offsetMs, 0);
    await tester.pump(const Duration(milliseconds: 1500));
    expect(channel.sink.sent, hasLength(7));
    expect(lastPing(channel), now);
    expect(channel.sink.closes, 0);
    expect(channels, hasLength(1));
  });

  check('a stream failure, then disposal cancel the outstanding probes', (
    tester,
  ) async {
    client = PartyClient(
      uri: () async => Uri.parse('ws://test'),
      connect: open,
    );
    client.start();
    client.probeConnection();
    await tester.pump();
    channels.single.welcome();
    await tester.pump(const Duration(seconds: 1));
    expect(channels.single.sink.sent, hasLength(5));
    client.probeConnection();
    unawaited(channels.single.incoming.close());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    channels.last.welcome();
    await tester.pump(const Duration(seconds: 4));
    expect(channels, hasLength(2));
    expect(channels.last.sink.closes, 0);
    client.probeConnection();
    await stop(tester);
    client.probeConnection();
    await tester.pump(const Duration(seconds: 20));
    expect(channels, hasLength(2));
    expect(channels.last.sink.closes, 1);
  });

  check('a socket replying to pings without a welcome is retried', (
    tester,
  ) async {
    client = PartyClient(
      uri: () async => Uri.parse('ws://test'),
      connect: open,
    );
    client.start();
    await tester.pump();
    for (var i = 0; i < 3; i++) {
      channels.first.send({'t': 'pong', 'c': i, 's': i});
      await tester.pump(const Duration(seconds: 4));
    }
    await tester.pump(const Duration(milliseconds: 600));
    expect(channels, hasLength(2));
    expect(channels.first.sink.closes, 1);
  });

  check('welcomed clients receiving regular pongs stay in the room', (
    tester,
  ) async {
    client = PartyClient(
      uri: () async => Uri.parse('ws://test'),
      connect: open,
    );
    client.start();
    await tester.pump();
    channels.single.welcome();
    for (var i = 0; i < 8; i++) {
      channels.single.send({'t': 'pong', 'c': i, 's': i});
      await tester.pump(const Duration(seconds: 5));
    }
    expect(channels, hasLength(1));
    expect(client.currentStatus, ConnectionStatus.connected);
  });

  check('malformed typed messages do not break subsequent valid messages', (
    tester,
  ) async {
    client = PartyClient(
      uri: () async => Uri.parse('ws://test'),
      connect: open,
    );
    final messages = <ServerMessage>[];
    final sub = client.messages.listen(messages.add);
    client.start();
    await tester.pump();
    channels.first.send({'t': 'pong', 'c': 'invalid', 's': 0});
    channels.first.send({'t': 'welcome', 'you': null});
    channels.first.send({'t': 'pong', 'c': 0, 's': 0});
    await tester.pump();
    expect(messages, hasLength(1));
    expect(messages.single, isA<Pong>());
    expect(tester.takeException(), isNull);
    unawaited(sub.cancel());
    await tester.pump();
  });

  check('old handshake stream errors cannot add a second retry', (
    tester,
  ) async {
    final ready = Completer<void>();
    client = PartyClient(
      uri: () async => Uri.parse('ws://test'),
      connect: (_) {
        final channel = _Channel(handshake: channels.isEmpty ? ready : null);
        channels.add(channel);
        return channel;
      },
    );
    client.start();
    await tester.pump();
    channels.first.incoming.addError(StateError('stream failed'));
    ready.completeError(StateError('handshake failed'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(channels, hasLength(2));
    expect(client.currentStatus, ConnectionStatus.connected);
    expect(tester.takeException(), isNull);
  });

  check('prolonged failures keep retrying with bounded backoff', (
    tester,
  ) async {
    var attempts = 0;
    client = PartyClient(
      uri: () async => Uri.parse('ws://test'),
      connect: (_) {
        attempts++;
        throw StateError('offline');
      },
    );
    client.start();
    await tester.pump();
    for (var i = 0; i < 80; i++) {
      await tester.pump(const Duration(seconds: 9));
    }
    expect(attempts, greaterThan(70));
    expect(client.currentStatus, ConnectionStatus.reconnecting);
    expect(tester.takeException(), isNull);
  });

  check('messages arriving before ready preserve welcome and voice state', (
    tester,
  ) async {
    final ready = Completer<void>();
    client = PartyClient(
      uri: () async => Uri.parse('ws://test'),
      connect: (_) {
        final channel = _Channel(handshake: ready);
        channels.add(channel);
        return channel;
      },
    );
    final messages = <ServerMessage>[];
    final sub = client.messages.listen((message) {
      messages.add(message);
      if (message is Welcome) client.send(Outgoing.voiceLeave());
    });
    client.start();
    await tester.pump();
    channels.single.welcome();
    channels.single.send({'t': 'voice', 'peers': []});
    channels.single.send({'t': 'pong', 'c': 0, 's': 0});
    await tester.pump();
    expect(messages, isEmpty);
    ready.complete();
    await tester.pump();
    expect(messages.map((m) => m.runtimeType), [Welcome, VoiceUpdate, Pong]);
    expect(client.clock.hasEstimate, isTrue);
    expect(client.currentStatus, ConnectionStatus.connected);
    expect(
      channels.single.sink.sent,
      contains(jsonEncode(Outgoing.voiceLeave())),
    );
    unawaited(sub.cancel());
    await tester.pump();
  });

  check('every connection of one client carries the same random id', (
    tester,
  ) async {
    final opened = <Uri>[];
    PartyClient make() => PartyClient(
      uri: () async => Uri.parse('ws://test/room?ticket=t${opened.length}'),
      connect: (uri) {
        opened.add(uri);
        return open(uri);
      },
    );
    client = make()..start();
    await tester.pump();
    channels.first.closeCode = 1006;
    unawaited(channels.first.incoming.close());
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await stop(tester);
    client = make()..start();
    await tester.pump();
    expect(
      [for (final uri in opened) uri.queryParameters['ticket']],
      ['t0', 't1', 't2'],
    );
    final ids = [for (final uri in opened) uri.queryParameters['client']];
    expect(ids.first, matches(RegExp(r'^[0-9a-f]{32}$')));
    expect(ids[1], ids.first);
    expect(ids[2], isNot(ids.first));
  });

  check('old ping bursts never send on a replacement channel', (tester) async {
    client = PartyClient(
      uri: () async => Uri.parse('ws://test'),
      connect: open,
    );
    client.start();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
    channels.first.closeCode = 1006;
    unawaited(channels.first.incoming.close());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(seconds: 1));
    expect(channels, hasLength(2));
    expect(channels.last.sink.sent, hasLength(5));
  });

  check('close is idempotent and start cannot reopen a disposed client', (
    tester,
  ) async {
    final ticket = Completer<Uri>();
    client = PartyClient(uri: () => ticket.future, connect: open);
    client.start();
    await tester.pump();
    await stop(tester);
    await stop(tester);
    client.start();
    ticket.complete(Uri.parse('ws://test'));
    await tester.pump(const Duration(seconds: 40));
    expect(channels, isEmpty);
    expect(client.currentStatus, ConnectionStatus.closed);
  });

  check(
    'a reconnect rejected by close code stops retrying and sending controls',
    (tester) async {
      client = PartyClient(
        uri: () async => Uri.parse('ws://test'),
        connect: open,
      );
      final messages = <ServerMessage>[];
      final sub = client.messages.listen(messages.add);
      client.start();
      await tester.pump();
      channels.first.welcome();
      await tester.pump();
      unawaited(channels.first.incoming.close());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(channels, hasLength(2));
      channels.last.closeCode = roomFullCloseCode;
      unawaited(channels.last.incoming.close());
      await tester.pump();

      expect(client.roomFull, isTrue);
      expect(client.currentStatus, ConnectionStatus.closed);
      client.send(Outgoing.play(90));
      await tester.pump(const Duration(seconds: 40));
      expect(channels, hasLength(2));
      expect(messages, hasLength(1));
      expect(
        channels.last.sink.sent,
        isNot(contains(jsonEncode(Outgoing.play(90)))),
      );
      unawaited(sub.cancel());
      await tester.pump();
    },
  );

  check('a room-full response is terminal even without a socket close', (
    tester,
  ) async {
    client = PartyClient(
      uri: () async => Uri.parse('ws://test'),
      connect: open,
    );
    client.start();
    await tester.pump();
    client.probeConnection();
    channels.first.send({'t': 'err', 'code': 'room_full', 'msg': 'Full'});
    await tester.pump();
    expect(client.roomFull, isTrue);
    expect(client.currentStatus, ConnectionStatus.closed);
    await tester.pump(const Duration(seconds: 40));
    expect(channels, hasLength(1));
  });
}
