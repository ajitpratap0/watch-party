// Run against the local Worker and Auth emulator; see party_e2e_test.dart.
@Tags(['e2e'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';

import 'party_e2e_test.dart' show emulatorGuest, until;

const _deadline = Duration(seconds: 5);

/// Order assertions after earlier socket writes and server broadcasts.
Future<void> _barrier(PartyClient client, int marker) async {
  final pong = client.messages
      .firstWhere((m) => m is Pong && m.clientSent == marker)
      .timeout(_deadline);
  client.send(Outgoing.ping(marker));
  await pong;
}

Future<void> _deliver(
  PartySession sender,
  PartySession receiver,
  String text,
) async {
  Future<ServerMessage> received(PartySession session) => session
      .client
      .messages
      .firstWhere((m) => m is ChatReceived && m.message.text == text)
      .timeout(_deadline);
  final echo = received(sender);
  final delivery = received(receiver);
  sender.sendChat(text);
  await Future.wait([echo, delivery]);
}

/// Drop one incoming sender echo after it arrives from the real Worker.
/// All outgoing frames, connection setup and subsequent traffic are unchanged.
class _DropEcho implements WebSocketChannel {
  _DropEcho(this.inner, this.text);
  final WebSocketChannel inner;
  final String text;
  final dropped = Completer<void>();

  @override
  late final Stream<dynamic> stream = inner.stream.where((data) {
    if (!dropped.isCompleted && data is String) {
      final message = jsonDecode(data) as Map<String, dynamic>;
      if (message['t'] == 'chat' && message['text'] == text) {
        dropped.complete();
        return false;
      }
    }
    return true;
  });

  @override
  WebSocketSink get sink => inner.sink;
  @override
  Future<void> get ready => inner.ready;
  @override
  int? get closeCode => inner.closeCode;
  @override
  String? get closeReason => inner.closeReason;
  @override
  String? get protocol => inner.protocol;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Suppress one outgoing chat frame before the real socket accepts it.
class _DropSend implements WebSocketChannel {
  _DropSend(this.inner, String text) : sink = _DropChatSink(inner.sink, text);
  final WebSocketChannel inner;
  @override
  final _DropChatSink sink;
  @override
  Stream<dynamic> get stream => inner.stream;
  @override
  Future<void> get ready => inner.ready;
  @override
  int? get closeCode => inner.closeCode;
  @override
  String? get closeReason => inner.closeReason;
  @override
  String? get protocol => inner.protocol;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DropChatSink implements WebSocketSink {
  _DropChatSink(this.inner, this.text);
  final WebSocketSink inner;
  final String text;
  final dropped = Completer<void>();

  @override
  void add(dynamic data) {
    if (!dropped.isCompleted && data is String) {
      final message = jsonDecode(data) as Map<String, dynamic>;
      if (message['t'] == 'chat' && message['text'] == text) {
        dropped.complete();
        return;
      }
    }
    inner.add(data);
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      inner.addError(error, stackTrace);
  @override
  Future<void> addStream(Stream<dynamic> stream) async {
    await for (final data in stream) {
      add(data);
    }
  }

  @override
  Future<void> close([int? closeCode, String? closeReason]) =>
      inner.close(closeCode, closeReason);
  @override
  Future<void> get done => inner.done;
}

/// Cut a loopback connection after the client writes a chat, before the
/// Worker sees it. The client must discover the loss through its own socket.
class _LoseChatRelay {
  _LoseChatRelay(this.server, this.upstream, this.text) {
    server.listen((request) async {
      if (_accepted || !WebSocketTransformer.isUpgradeRequest(request)) {
        request.response.statusCode = HttpStatus.badRequest;
        await request.response.close();
        return;
      }
      _accepted = true;
      final socket = await WebSocketTransformer.upgrade(request);
      downstream = socket;
      upstream.listen(
        (data) {
          // A pong can already be queued when the test cuts both sockets.
          if (_closing == null && socket.readyState == WebSocket.open) {
            socket.add(data);
          }
        },
        onDone: () => unawaited(socket.close()),
        onError: (Object _) => unawaited(socket.close()),
      );
      socket.listen(
        (data) {
          if (dropped.isCompleted ||
              _closing != null ||
              upstream.readyState != WebSocket.open) {
            return;
          }
          if (data is String) {
            final message = jsonDecode(data) as Map<String, dynamic>;
            if (message['t'] == 'chat' && message['text'] == text) {
              dropped.complete();
              return;
            }
          }
          upstream.add(data);
        },
        onDone: () => unawaited(upstream.close()),
        onError: (Object _) => unawaited(upstream.close()),
      );
    });
  }

  final HttpServer server;
  final WebSocket upstream;
  final String text;
  bool _accepted = false;
  WebSocket? downstream;
  final dropped = Completer<void>();

  static Future<_LoseChatRelay> start(Uri worker, String text) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    try {
      final upstream = await WebSocket.connect(worker.toString());
      return _LoseChatRelay(server, upstream, text);
    } catch (_) {
      await server.close(force: true);
      rethrow;
    }
  }

  Uri get uri => Uri.parse('ws://127.0.0.1:${server.port}');

  Future<void>? _closing;
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    await Future.wait([
      if (downstream != null) downstream!.close(),
      upstream.close(),
      server.close(force: true),
    ]);
  }
}

void main() {
  final base = Platform.environment['WP_API'];
  final emulator = Platform.environment['WP_AUTH_EMULATOR'] ?? '127.0.0.1:9099';
  test(
    'a guest reconnects after a host change and gets the chat they missed',
    () async {
      final owner = ApiClient(
        base: Uri.parse(base!),
        token: await emulatorGuest(emulator),
      );
      final viewer = ApiClient(
        base: Uri.parse(base),
        token: await emulatorGuest(emulator),
      );
      final party = await owner.createParty(title: 'Chat reconnect');
      final host = PartySession(
        party.id,
        PartyClient(uri: () => owner.partySocketUri(party.id)),
      );
      addTearDown(host.dispose);
      await until(() => host.ready && host.isHost, what: 'host welcomed');

      final successor = ApiClient(
        base: Uri.parse(base),
        token: await emulatorGuest(emulator),
      );
      final nextHost = PartySession(
        party.id,
        PartyClient(uri: () => successor.partySocketUri(party.id)),
      );
      addTearDown(nextHost.dispose);
      await until(() => nextHost.ready, what: 'successor joined');

      // Hold only the replacement connection before obtaining a fresh ticket.
      // The initial connection and all messages use real Worker WebSockets.
      final reconnectEntered = Completer<void>();
      final releaseReconnect = Completer<void>();
      var attempts = 0;
      final guest = PartySession(
        party.id,
        PartyClient(
          uri: () async {
            if (++attempts > 1) {
              if (!reconnectEntered.isCompleted) reconnectEntered.complete();
              await releaseReconnect.future;
            }
            return viewer.partySocketUri(party.id);
          },
        ),
      );
      addTearDown(() {
        guest.dispose();
        if (!releaseReconnect.isCompleted) releaseReconnect.complete();
      });
      await until(
        () => guest.ready && host.members.length == 3,
        what: 'guest welcomed',
      );
      final guestId = guest.me!.id;
      host.load('aqz-KE-bpKQ');
      await until(() => guest.state.mediaId == 'aqz-KE-bpKQ');
      host.play(15);
      await until(() => guest.state.playing && guest.clockReady);
      await _deliver(guest, host, 'before the drop');

      final disconnected = guest.client.status
          .firstWhere((s) => s == ConnectionStatus.reconnecting)
          .timeout(_deadline);
      await guest.client.debugDropConnection();
      await disconnected;
      await reconnectEntered.future.timeout(_deadline);
      expect(guest.ready, isFalse);
      expect(guest.clockReady, isFalse);
      expect(guest.client.currentStatus, ConnectionStatus.reconnecting);
      expect(attempts, 2);

      await until(
        () => host.members.length == 2 && nextHost.members.length == 2,
        what: 'Worker removed the offline guest',
      );
      // The guest misses the new authority as well as a title change and seek.
      // Only a fresh welcome can replace its cached host and playback state.
      host.handOver(nextHost.me!.id);
      await until(
        () => nextHost.isHost && host.hostId == nextHost.me!.id,
        what: 'remote transferred while the guest was offline',
      );
      nextHost.load('dQw4w9WgXcQ', title: 'Replacement title');
      await until(() => nextHost.state.mediaId == 'dQw4w9WgXcQ');
      nextHost.seek(73);
      await until(
        () => host.state.position == 73 && nextHost.state.position == 73,
      );
      expect(nextHost.state.playing, isFalse);
      expect(guest.state.mediaId, 'aqz-KE-bpKQ');
      expect(guest.hostId, host.me!.id);

      // Send attempts are separate from a screen's saved draft. Neither entry
      // point may queue a message or optimistically append it while offline.
      guest.sendChat('manual resend');
      guest.client.send(Outgoing.chat('raw offline send'));
      final hostEcho = host.client.messages
          .firstWhere(
            (m) => m is ChatReceived && m.message.text == 'while disconnected',
          )
          .timeout(_deadline);
      host.sendChat('while disconnected');
      await hostEcho;
      await _barrier(host.client, 10000000000001);
      expect(host.chat.map((m) => m.text), [
        'before the drop',
        'while disconnected',
      ]);
      expect(guest.chat.map((m) => m.text), ['before the drop']);
      expect(guest.ready, isFalse);
      expect(attempts, 2);

      releaseReconnect.complete();
      await until(
        () => guest.ready && guest.clockReady,
        what: 'fresh guest welcome and clock estimate',
      );
      expect(guest.me!.id, guestId);
      // Pong orders these checks after the welcome snapshot and earlier writes.
      await _barrier(guest.client, 10000000000002);
      await _barrier(host.client, 10000000000003);
      expect(guest.isHost, isFalse);
      expect(guest.hostId, nextHost.me!.id);
      expect(guest.members.map((m) => m.id).toSet(), {
        host.me!.id,
        nextHost.me!.id,
        guestId,
      });
      expect(guest.state.mediaId, 'dQw4w9WgXcQ');
      expect(guest.state.mediaTitle, 'Replacement title');
      expect(guest.state.playing, isFalse);
      expect(guest.state.position, 73);
      final paused = nextHost.state;
      expect(guest.state.version, paused.version);
      expect(guest.state.refTime, paused.refTime);

      // Check that the Worker still rejects playback commands from both
      // the former host and the returning guest.
      for (final session in [host, guest]) {
        final rejected = session.client.messages
            .firstWhere((m) => m is ServerError)
            .timeout(_deadline);
        session.client.send(Outgoing.play(999));
        expect(
          await rejected,
          isA<ServerError>().having((e) => e.code, 'code', ErrorCodes.notHost),
        );
      }
      await _barrier(nextHost.client, 10000000000006);
      await _barrier(guest.client, 10000000000007);
      expect(nextHost.state.version, paused.version);
      expect(guest.state.version, paused.version);
      expect(guest.state.playing, isFalse);
      expect(guest.state.position, 73);

      nextHost.play(73);
      await until(
        () =>
            guest.state.playing &&
            guest.state.version > paused.version &&
            guest.state.version == nextHost.state.version &&
            host.state.version == nextHost.state.version,
        what: 'the reconnected guest followed the new host and title',
      );
      // The Worker can advance Play by up to five seconds of transport lag.
      // Agreement alone would also pass if every client reset to zero.
      expect(nextHost.state.version, paused.version + 1);
      expect(nextHost.state.position, inInclusiveRange(73, 78));
      final at = nextHost.state.refTime + 10000;
      for (final session in [host, guest, nextHost]) {
        expect(session.hostId, nextHost.me!.id);
        expect(session.state.mediaId, 'dQw4w9WgXcQ');
        expect(session.state.mediaTitle, 'Replacement title');
        expect(session.state.playing, isTrue);
        expect(session.state.position, nextHost.state.position);
        expect(session.state.refTime, nextHost.state.refTime);
        expect(session.state.rate, nextHost.state.rate);
        expect(session.lastChangeBy, nextHost.me!.id);
        expect(
          session.state.expectedPosition(at),
          nextHost.state.position + 10,
        );
      }
      expect(guest.chat.map((m) => m.id), host.chat.map((m) => m.id));
      expect(host.chat.map((m) => m.text), [
        'before the drop',
        'while disconnected',
      ]);

      // Only an explicit retry sends the text. Check sender echo and recipient,
      // including matching server message IDs, in both directions.
      await _deliver(guest, host, 'manual resend');
      await _deliver(host, guest, 'reply after reconnect');
      await _barrier(guest.client, 10000000000004);
      await _barrier(host.client, 10000000000005);
      expect(guest.chat.map((m) => m.text), [
        'before the drop',
        'while disconnected',
        'manual resend',
        'reply after reconnect',
      ]);
      expect(host.chat.map((m) => m.text), [
        'before the drop',
        'while disconnected',
        'manual resend',
        'reply after reconnect',
      ]);
      for (final text in ['manual resend', 'reply after reconnect']) {
        final sent = host.chat.singleWhere((m) => m.text == text);
        final received = guest.chat.singleWhere((m) => m.text == text);
        expect(received.id, sent.id);
        expect(received.from.id, sent.from.id);
        expect(sent.from.id, text == 'manual resend' ? guestId : host.me!.id);
      }
      expect(attempts, 2);
    },
    skip: base == null ? 'set WP_API to run against a server' : false,
  );
  test(
    'shared-account sender gets a lost echo and a handoff on return',
    () async {
      final owner = ApiClient(
        base: Uri.parse(base!),
        token: await emulatorGuest(emulator),
      );
      final viewer = ApiClient(
        base: Uri.parse(base),
        token: await emulatorGuest(emulator),
      );
      final party = await owner.createParty(title: 'In-flight chat');
      final host = PartySession(
        party.id,
        PartyClient(uri: () => owner.partySocketUri(party.id)),
      );
      addTearDown(host.dispose);
      await until(() => host.ready && host.isHost, what: 'host welcomed');

      const original = 'accepted before disconnect';
      late _DropEcho first;
      final reconnectEntered = Completer<void>();
      final releaseReconnect = Completer<void>();
      var attempts = 0;
      var connections = 0;
      final guest = PartySession(
        party.id,
        PartyClient(
          uri: () async {
            if (++attempts > 1) {
              if (!reconnectEntered.isCompleted) reconnectEntered.complete();
              await releaseReconnect.future;
            }
            return viewer.partySocketUri(party.id);
          },
          connect: (uri) {
            final channel = WebSocketChannel.connect(uri);
            if (++connections == 1) {
              first = _DropEcho(channel, original);
              return first;
            }
            return channel;
          },
        ),
      );
      addTearDown(() {
        guest.dispose();
        if (!releaseReconnect.isCompleted) releaseReconnect.complete();
      });
      await until(() => guest.ready, what: 'guest welcomed');
      final guestId = guest.me!.id;
      final otherDevice = PartySession(
        party.id,
        PartyClient(uri: () => viewer.partySocketUri(party.id)),
      );
      addTearDown(otherDevice.dispose);
      await until(
        () => otherDevice.ready && host.members.length == 2,
        what: 'second sender device joined the same account seat',
      );
      expect(otherDevice.me!.id, guestId);
      final accepted = host.client.messages
          .firstWhere((m) => m is ChatReceived && m.message.text == original)
          .timeout(_deadline);
      final otherReceipt = otherDevice.client.messages
          .firstWhere((m) => m is ChatReceived && m.message.text == original)
          .timeout(_deadline);
      guest.sendChat(original);
      await Future.wait([
        accepted,
        otherReceipt,
        first.dropped.future.timeout(_deadline),
      ]);
      await _barrier(guest.client, 10000000000101);
      expect(host.chat.map((m) => m.text), [original]);
      expect(guest.chat, isEmpty);
      // Same-account delivery is server evidence, not the first device's echo.
      expect(otherDevice.chat.single.id, host.chat.single.id);
      expect(otherDevice.chat.single.from.id, guestId);

      final disconnected = guest.client.status
          .firstWhere((s) => s == ConnectionStatus.reconnecting)
          .timeout(_deadline);
      await guest.client.debugDropConnection();
      await disconnected;
      await reconnectEntered.future.timeout(_deadline);
      expect(guest.ready, isFalse);
      // The account remains present through its other socket. Transfer control
      // while this device still has the former host cached.
      host.handOver(guestId);
      await until(
        () => otherDevice.isHost && host.hostId == guestId,
        what: 'connected sender device received the remote',
      );
      expect(host.members.map((m) => m.id).toSet(), {host.me!.id, guestId});
      expect(guest.hostId, host.me!.id);
      expect(guest.chat, isEmpty);
      releaseReconnect.complete();
      await until(
        () => guest.ready && guest.isHost,
        what: 'fresh welcome restored the account host role',
      );
      await _barrier(guest.client, 10000000000102);
      await _barrier(host.client, 10000000000103);
      expect(guest.me!.id, guestId);
      expect(guest.members.map((m) => m.id).toSet(), {host.me!.id, guestId});
      expect(otherDevice.isHost, isTrue);
      expect(host.isHost, isFalse);
      expect(otherDevice.chat.map((m) => m.text), [original]);
      expect(host.chat.map((m) => m.text), [original]);
      expect(guest.chat.single.id, host.chat.single.id);

      // The returning device must be able to use its new role, even though
      // the transfer reached the other connection while this one was offline.
      guest.load('aqz-KE-bpKQ', title: 'After the handoff');
      await until(
        () => [guest, otherDevice, host].every(
          (session) =>
              session.state.mediaTitle == 'After the handoff' &&
              session.lastChangeBy == guestId,
        ),
        what: 'all three sockets received the returning host’s title',
      );

      await _deliver(guest, host, 'after reconnect');
      await _deliver(host, guest, 'former host reply');
      await _barrier(guest.client, 10000000000104);
      await _barrier(host.client, 10000000000105);
      expect(host.chat.map((m) => m.text), [
        original,
        'after reconnect',
        'former host reply',
      ]);
      expect(guest.chat.map((m) => m.text), [
        original,
        'after reconnect',
        'former host reply',
      ]);
      for (final text in ['after reconnect', 'former host reply']) {
        final delivered = host.chat.singleWhere((m) => m.text == text);
        final echoed = guest.chat.singleWhere((m) => m.text == text);
        expect(echoed.id, delivered.id);
        expect(echoed.from.id, delivered.from.id);
      }
      await _barrier(otherDevice.client, 10000000000106);
      expect(otherDevice.chat.map((m) => m.text), [
        original,
        'after reconnect',
        'former host reply',
      ]);
      for (final message in otherDevice.chat) {
        final authoritative = host.chat.singleWhere((m) => m.id == message.id);
        expect(message.text, authoritative.text);
        expect(message.from.id, authoritative.from.id);
      }
      expect(attempts, 2);
      expect(connections, 2);
    },
    skip: base == null ? 'set WP_API to run against a server' : false,
  );
  for (final afterSocketWrite in [false, true]) {
    test('chat lost ${afterSocketWrite ? 'after' : 'before'} the socket write '
        'requires an explicit resend after reconnect', () async {
      final owner = ApiClient(
        base: Uri.parse(base!),
        token: await emulatorGuest(emulator),
      );
      final viewer = ApiClient(
        base: Uri.parse(base),
        token: await emulatorGuest(emulator),
      );
      final party = await owner.createParty(title: 'Chat before acceptance');
      final host = PartySession(
        party.id,
        PartyClient(uri: () => owner.partySocketUri(party.id)),
      );
      addTearDown(host.dispose);
      await until(() => host.ready && host.isHost, what: 'host welcomed');

      const text = 'send lost before acceptance';
      late _DropSend first;
      _LoseChatRelay? relay;
      final reconnectEntered = Completer<void>();
      final releaseReconnect = Completer<void>();
      var attempts = 0;
      var connections = 0;
      final guest = PartySession(
        party.id,
        PartyClient(
          uri: () async {
            if (++attempts > 1) {
              if (!reconnectEntered.isCompleted) reconnectEntered.complete();
              await releaseReconnect.future;
            }
            final worker = await viewer.partySocketUri(party.id);
            if (afterSocketWrite && attempts == 1) {
              relay = await _LoseChatRelay.start(worker, text);
              return relay!.uri;
            }
            return worker;
          },
          connect: (uri) {
            final channel = WebSocketChannel.connect(uri);
            if (++connections == 1 && !afterSocketWrite) {
              first = _DropSend(channel, text);
              return first;
            }
            return channel;
          },
        ),
      );
      addTearDown(() async {
        await relay?.close();
      });
      addTearDown(() {
        guest.dispose();
        if (!releaseReconnect.isCompleted) releaseReconnect.complete();
      });
      await until(
        () => guest.ready && host.members.length == 2,
        what: 'guest welcomed',
      );
      final guestId = guest.me!.id;
      guest.sendChat(text);
      await (afterSocketWrite ? relay!.dropped : first.sink.dropped).future
          .timeout(_deadline);
      // A send returned normally and the transport still appears connected,
      // even though the Worker has not received this chat.
      expect(guest.ready, isTrue);
      expect(guest.client.currentStatus, ConnectionStatus.connected);
      if (!afterSocketWrite) {
        await _barrier(guest.client, 10000000000201);
        await _barrier(host.client, 10000000000202);
      }
      expect(guest.chat, isEmpty);
      expect(host.chat, isEmpty);

      final disconnected = guest.client.status
          .firstWhere((s) => s == ConnectionStatus.reconnecting)
          .timeout(_deadline);
      if (afterSocketWrite) {
        await relay!.close().timeout(_deadline);
      } else {
        await guest.client.debugDropConnection();
      }
      await disconnected;
      await reconnectEntered.future.timeout(_deadline);
      // All chat broadcasts from the old connection would precede its
      // departure on the host socket. Keep the new connection gated.
      await until(
        () => host.members.length == 1,
        what: 'the Worker removed the disconnected guest',
      );
      expect(guest.ready, isFalse);
      expect(guest.chat, isEmpty);
      expect(host.chat, isEmpty);
      expect(attempts, 2);
      expect(connections, 1);

      releaseReconnect.complete();
      await until(() => guest.ready, what: 'guest reconnected');
      await _barrier(guest.client, 10000000000203);
      await _barrier(host.client, 10000000000204);
      expect(guest.me!.id, guestId);
      expect(guest.chat, isEmpty);
      expect(host.chat, isEmpty);

      await _deliver(guest, host, text);
      await _barrier(guest.client, 10000000000205);
      await _barrier(host.client, 10000000000206);
      expect(guest.chat.map((m) => m.text), [text]);
      expect(host.chat.map((m) => m.text), [text]);
      expect(guest.chat.single.id, host.chat.single.id);
      expect(guest.chat.single.from.id, guestId);
      expect(host.chat.single.from.id, guestId);
      expect(attempts, 2);
      expect(connections, 2);
    }, skip: base == null ? 'set WP_API to run against a server' : false);
  }
}
