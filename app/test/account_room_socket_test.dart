import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class _Sink implements WebSocketSink {
  final sent = <Object?>[];
  int closes = 0;
  Completer<void>? heldClose;
  @override
  void add(Object? data) => sent.add(data);
  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    closes++;
    await heldClose?.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Channel implements WebSocketChannel {
  final incoming = StreamController<dynamic>();
  @override
  final _Sink sink = _Sink();
  @override
  int? closeCode;
  int delivered = 0;
  @override
  Stream<dynamic> get stream => incoming.stream.map((event) {
    delivered++;
    return event;
  });
  @override
  Future<void> get ready => Future.value();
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
  testWidgets(
    'old socket chat delivered during held close is ignored after replacement welcome',
    (tester) async {
      final channels = <_Channel>[];
      final hold = Completer<void>();
      final client = PartyClient(
        uri: () async => Uri.parse('ws://fixture'),
        now: () => tester.binding.clock.now().millisecondsSinceEpoch,
        connect: (_) {
          final c = _Channel();
          if (channels.isEmpty) c.sink.heldClose = hold;
          channels.add(c);
          return c;
        },
      );
      final messages = <ServerMessage>[];
      final sub = client.messages.listen(messages.add);
      try {
        client.start();
        await tester.pump();
        channels.first.welcome();
        await tester.pump();
        await tester.pump(const Duration(seconds: 16));
        await tester.pump(const Duration(milliseconds: 600));

        expect(channels, hasLength(2));
        channels.last.welcome();
        await tester.pump();
        expect(client.currentStatus, ConnectionStatus.connected);
        expect(messages.whereType<Welcome>(), hasLength(2));
        expect(channels.first.sink.closes, 1);
        expect(hold.isCompleted, isFalse);
        final delivered = channels.first.delivered;
        Map<String, Object?> chat(String id) => {
          't': 'chat',
          'id': id,
          'from': {'id': 'me', 'name': 'Me'},
          'text': 'Fixture text',
          'at': 0,
        };
        channels.first.send(chat('old'));
        channels.last.send(chat('current'));
        await tester.pump();
        expect(channels.first.delivered, delivered + 1);
        expect(messages.whereType<ChatReceived>().map((m) => m.message.id), [
          'current',
        ]);

        expect(tester.takeException(), isNull);
      } finally {
        hold.complete();
        await tester.pump();
        var closed = false;
        unawaited(client.close().then((_) => closed = true));
        for (var i = 0; i < 10 && !closed; i++) {
          await tester.pump();
        }
        expect(closed, isTrue);
        unawaited(sub.cancel());
        for (final c in channels) {
          unawaited(c.incoming.close());
        }
      }
    },
  );
}
