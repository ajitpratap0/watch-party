// Run against the local Worker and Auth emulator; see party_e2e_test.dart.
@Tags(['e2e'])
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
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
}
