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

void main() {
  final base = Platform.environment['WP_API'];
  final emulator = Platform.environment['WP_AUTH_EMULATOR'] ?? '127.0.0.1:9099';
  test(
    'chat discards offline writes and missed broadcasts, then delivers once',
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
        () => guest.ready && host.members.length == 2,
        what: 'guest welcomed',
      );
      final guestId = guest.me!.id;
      await _deliver(guest, host, 'before the drop');

      final disconnected = guest.client.status
          .firstWhere((s) => s == ConnectionStatus.reconnecting)
          .timeout(_deadline);
      await guest.client.debugDropConnection();
      await disconnected;
      await reconnectEntered.future.timeout(_deadline);
      expect(guest.ready, isFalse);
      expect(guest.client.currentStatus, ConnectionStatus.reconnecting);
      expect(attempts, 2);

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
      await until(() => guest.ready, what: 'fresh guest welcome');
      expect(guest.me!.id, guestId);
      // Pong orders these checks after the welcome snapshot and earlier writes.
      await _barrier(guest.client, 10000000000002);
      await _barrier(host.client, 10000000000003);
      expect(guest.chat.map((m) => m.text), ['before the drop']);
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
    'accepted chat with a dropped sender echo is not replayed on reconnect',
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
      var connections = 0;
      final guest = PartySession(
        party.id,
        PartyClient(
          uri: () => viewer.partySocketUri(party.id),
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
      addTearDown(guest.dispose);
      await until(() => guest.ready, what: 'guest welcomed');
      final guestId = guest.me!.id;
      final accepted = host.client.messages
          .firstWhere((m) => m is ChatReceived && m.message.text == original)
          .timeout(_deadline);
      guest.sendChat(original);
      await Future.wait([accepted, first.dropped.future.timeout(_deadline)]);
      await _barrier(guest.client, 10000000000101);
      expect(host.chat.map((m) => m.text), [original]);
      expect(guest.chat, isEmpty);

      final disconnected = guest.client.status
          .firstWhere((s) => s == ConnectionStatus.reconnecting)
          .timeout(_deadline);
      await guest.client.debugDropConnection();
      await disconnected;
      await until(() => guest.ready, what: 'guest reconnected');
      await _barrier(guest.client, 10000000000102);
      await _barrier(host.client, 10000000000103);
      expect(connections, 2);
      expect(guest.me!.id, guestId);
      expect(host.chat.map((m) => m.text), [original]);
      expect(guest.chat, isEmpty);

      await _deliver(guest, host, 'after reconnect');
      await _deliver(host, guest, 'host reply');
      await _barrier(guest.client, 10000000000104);
      await _barrier(host.client, 10000000000105);
      expect(host.chat.map((m) => m.text), [
        original,
        'after reconnect',
        'host reply',
      ]);
      expect(guest.chat.map((m) => m.text), ['after reconnect', 'host reply']);
      for (final text in ['after reconnect', 'host reply']) {
        final delivered = host.chat.singleWhere((m) => m.text == text);
        final echoed = guest.chat.singleWhere((m) => m.text == text);
        expect(echoed.id, delivered.id);
        expect(echoed.from.id, delivered.from.id);
      }
      expect(connections, 2);
    },
    skip: base == null ? 'set WP_API to run against a server' : false,
  );
  test(
    'chat lost before acceptance requires an explicit resend after reconnect',
    () async {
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
              first = _DropSend(channel, text);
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
      await until(
        () => guest.ready && host.members.length == 2,
        what: 'guest welcomed',
      );
      final guestId = guest.me!.id;
      guest.sendChat(text);
      await first.sink.dropped.future.timeout(_deadline);
      await _barrier(guest.client, 10000000000201);
      await _barrier(host.client, 10000000000202);
      expect(guest.chat, isEmpty);
      expect(host.chat, isEmpty);

      final disconnected = guest.client.status
          .firstWhere((s) => s == ConnectionStatus.reconnecting)
          .timeout(_deadline);
      await guest.client.debugDropConnection();
      await disconnected;
      await reconnectEntered.future.timeout(_deadline);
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
    },
    skip: base == null ? 'set WP_API to run against a server' : false,
  );
}
