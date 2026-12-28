import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/party/reaction_overlay.dart';
import 'package:watch_party/party/room_full_view.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// A socket the test drives: what the server "sends" goes in [incoming].
class _FakeSink implements WebSocketSink {
  final sent = <Object?>[];
  @override
  void add(Object? data) => sent.add(data);
  @override
  Future close([int? closeCode, String? closeReason]) async {}

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _FakeChannel implements WebSocketChannel {
  final incoming = StreamController<dynamic>();
  @override
  final _FakeSink sink = _FakeSink();
  @override
  int? closeCode;
  @override
  Stream get stream => incoming.stream;
  @override
  Future<void> get ready async {}

  /// The server sends [msg] then closes with [code].
  Future<void> serverClose(int code, [Map<String, Object?>? msg]) async {
    if (msg != null) incoming.add(jsonEncode(msg));
    closeCode = code;
    await incoming.close();
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  group('reaction protocol', () {
    test('Outgoing.react', () {
      expect(Outgoing.react('🔥'), {'t': 'react', 'e': '🔥'});
    });

    test('decodes a reaction', () {
      final m = ServerMessage.fromJson({
        't': 'react',
        'from': 'u2',
        'e': '😂',
        'at': 1234,
      });
      expect(m, isA<ReactionReceived>());
      final r = m! as ReactionReceived;
      expect((r.from, r.emoji, r.at), ('u2', '😂', 1234));
    });

    test('mirrors the server constants', () {
      expect(maxMembers, 8);
      expect(roomFullCloseCode, 4002);
      expect(reactions, ['❤️', '😂', '😮', '😢', '🔥', '👏', '🎉', '👍']);
      final err = ServerMessage.fromJson({
        't': 'err',
        'code': 'room_full',
        'msg': 'This party is full',
      });
      expect((err! as ServerError).code, ErrorCodes.roomFull);
    });
  });

  group('PartyClient', () {
    late List<_FakeChannel> opened;
    late PartyClient client;

    setUp(() {
      opened = [];
      client = PartyClient(
        uri: () async => Uri.parse('ws://test'),
        connect: (_) {
          final c = _FakeChannel();
          opened.add(c);
          return c;
        },
        pingInterval: const Duration(hours: 1),
      );
    });

    test('streams reactions and sends them', () async {
      client.start();
      await pumpEventQueue();
      final got = <String>[];
      final sub = client.reactions.listen((r) => got.add(r.emoji));
      opened.single.incoming.add(
        jsonEncode({'t': 'react', 'from': 'u1', 'e': '🎉', 'at': 1}),
      );
      opened.single.incoming.add(
        jsonEncode({
          't': 'chat',
          'id': 'c',
          'from': {'id': 'u1', 'name': 'A'},
          'text': 'hi',
          'at': 1,
        }),
      );
      await pumpEventQueue();
      expect(got, ['🎉']);
      client.send(Outgoing.react('🎉'));
      expect(
        opened.single.sink.sent,
        contains(jsonEncode({'t': 'react', 'e': '🎉'})),
      );
      await sub.cancel();
    });

    test('chat and reactions notify different listeners', () async {
      final session = PartySession('ABCDEFGH', client);
      addTearDown(session.dispose);
      await pumpEventQueue();
      var roomUpdates = 0;
      var chatUpdates = 0;
      session.addListener(() => roomUpdates++);
      session.roomChat.addListener(() => chatUpdates++);
      final reaction = session.reactions.first;
      opened.single.incoming.add(
        jsonEncode({
          't': 'chat',
          'id': 'first',
          'text': 'Hello',
          'at': 1,
          'from': {'id': 'u1', 'name': 'A'},
        }),
      );
      opened.single.incoming.add(
        jsonEncode({'t': 'react', 'from': 'u1', 'e': '🔥', 'at': 2}),
      );
      expect((await reaction).emoji, '🔥');
      expect(session.chat.single.id, 'first');
      expect(chatUpdates, 1);
      expect(roomUpdates, 0);
    });

    test(
      'a room reaction feeds private moments without extra room rebuilds',
      () async {
        var now = 1000;
        final channel = _FakeChannel();
        final session = PartySession(
          'ABCDEFGH',
          PartyClient(
            uri: () async => Uri.parse('ws://test'),
            connect: (_) => channel,
            now: () => now,
          ),
          enableMoments: true,
          enableReactionMoments: true,
        );
        addTearDown(session.dispose);
        await pumpEventQueue();
        void receive(Map<String, Object?> data) =>
            channel.incoming.add(jsonEncode(data));
        final me = {'id': 'u1', 'name': 'One'};
        receive({
          't': 'welcome',
          'you': me,
          'host': 'u1',
          'members': [
            me,
            {'id': 'u2', 'name': 'Two'},
          ],
          'now': 1000,
          'state': {
            'mediaId': 'nf:12345',
            'playing': true,
            'position': 20,
            'refTime': 1000,
            'rate': 1,
            'version': 1,
          },
        });
        receive({'t': 'pong', 'c': now, 's': now});
        await pumpEventQueue();
        var updates = 0;
        session.addListener(() => updates++);
        now += 1000;
        for (final user in ['u1', 'u1', 'u2']) {
          receive({'t': 'react', 'from': user, 'e': '🔥', 'at': now});
        }
        await pumpEventQueue();
        expect(session.moments!.markers.single, (seconds: 21, viewers: 2));
        expect(updates, 0);
        expect(
          channel.sink.sent.every(
            (message) => jsonDecode(message as String)['t'] == 'ping',
          ),
          isTrue,
        );
      },
    );

    test('stops retrying when the room is full', () async {
      client.start();
      await pumpEventQueue();
      await opened.single.serverClose(roomFullCloseCode, {
        't': 'err',
        'code': 'room_full',
        'msg': 'This party is full',
      });
      await pumpEventQueue();
      expect(client.roomFull, isTrue);
      expect(client.currentStatus, ConnectionStatus.closed);
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect(opened, hasLength(1));
    });

    test('the close code alone is enough', () async {
      client.start();
      await pumpEventQueue();
      await opened.single.serverClose(roomFullCloseCode);
      await pumpEventQueue();
      expect(client.roomFull, isTrue);
      expect(client.currentStatus, ConnectionStatus.closed);
    });

    test('still retries after an ordinary drop', () async {
      client.start();
      await pumpEventQueue();
      await opened.single.serverClose(1006);
      await pumpEventQueue();
      expect(client.roomFull, isFalse);
      expect(client.currentStatus, ConnectionStatus.reconnecting);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(opened, hasLength(2));
    });
  });

  group('ReactionOverlay', () {
    Future<(StreamController<ReactionReceived>, ReactionOverlayState)> pump(
      WidgetTester tester, {
      bool reduceMotion = false,
    }) async {
      final reactions = StreamController<ReactionReceived>.broadcast();
      addTearDown(reactions.close);
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(disableAnimations: reduceMotion),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: SizedBox(
              width: 300,
              height: 200,
              child: ReactionOverlay(reactions: reactions.stream),
            ),
          ),
        ),
      );
      return (
        reactions,
        tester.state<ReactionOverlayState>(find.byType(ReactionOverlay)),
      );
    }

    ReactionReceived r(String e) =>
        ReactionReceived(from: 'u1', emoji: e, at: 0);

    testWidgets('shows a reaction, floats it up, then removes it', (
      tester,
    ) async {
      final (reactions, state) = await pump(tester);
      reactions.add(r('🔥'));
      await tester.pump(); // deliver
      await tester.pump(); // build
      expect(find.text('🔥'), findsOneWidget);
      final start = tester.getTopLeft(find.text('🔥')).dy;
      await tester.pump(const Duration(milliseconds: 1000));
      expect(tester.getTopLeft(find.text('🔥')).dy, lessThan(start));
      await tester.pump(const Duration(milliseconds: 1500));
      expect(find.text('🔥'), findsNothing);
      expect(state.visible, isEmpty);
    });

    testWidgets(
      'reactions leave the lower third clear and retire with their stream',
      (tester) async {
        final (stream, _) = await pump(tester);
        stream.add(r('🔥'));
        await tester.pump();
        await tester.pump();
        final area = tester.getRect(find.byType(ReactionOverlay));
        final emoji = tester.getRect(find.text('🔥'));
        expect(emoji.bottom, lessThanOrEqualTo(area.top + area.height * 2 / 3));
        expect(
          (emoji.center.dx - area.center.dx).abs(),
          greaterThan(area.width * .27),
        );
        await pump(tester);
        expect(find.text('🔥'), findsNothing);
      },
    );

    testWidgets('does not move with reduce motion', (tester) async {
      final (reactions, _) = await pump(tester, reduceMotion: true);
      reactions.add(r('👏'));
      await tester.pump();
      await tester.pump();
      final start = tester.getTopLeft(find.text('👏'));
      await tester.pump(const Duration(milliseconds: 700));
      expect(tester.getTopLeft(find.text('👏')), start);
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('👏'), findsNothing);
    });

    testWidgets('ignores unknown emoji and caps a flood', (tester) async {
      final (reactions, state) = await pump(tester);
      reactions.add(r('💩'));
      for (var i = 0; i < 40; i++) {
        reactions.add(r('👍'));
      }
      await tester.pump();
      expect(state.visible, hasLength(24));
      expect(state.visible, isNot(contains('💩')));
      await tester.pump(const Duration(seconds: 3));
    });
  });

  testWidgets('room full state', (tester) async {
    var back = false;
    await tester.pumpWidget(
      MaterialApp(
        home: RoomFullView(title: 'Movie night', onBack: () => back = true),
      ),
    );
    expect(find.text('This party is full (8 people max)'), findsOneWidget);
    await tester.tap(find.text('Back'));
    expect(back, isTrue);
  });
}
