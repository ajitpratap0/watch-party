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

  check('a room-full response is terminal even without a socket close', (
    tester,
  ) async {
    client = PartyClient(
      uri: () async => Uri.parse('ws://test'),
      connect: open,
    );
    client.start();
    await tester.pump();
    channels.first.send({'t': 'err', 'code': 'room_full', 'msg': 'Full'});
    await tester.pump();
    expect(client.roomFull, isTrue);
    expect(client.currentStatus, ConnectionStatus.closed);
    await tester.pump(const Duration(seconds: 40));
    expect(channels, hasLength(1));
  });
}
