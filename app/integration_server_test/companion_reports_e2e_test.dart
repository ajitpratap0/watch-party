// Run against the local Worker and Auth emulator; see party_e2e_test.dart.
@Tags(['e2e'])
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/party/companion_time.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';

import 'party_e2e_test.dart' show emulatorGuest, until;

const _deadline = Duration(seconds: 5);

Future<void> _barrier(PartySession session, int marker) async {
  final pong = session.client.messages
      .firstWhere((m) => m is Pong && m.clientSent == marker)
      .timeout(_deadline);
  session.client.send(Outgoing.ping(marker));
  await pong;
}

/// A refresh is confirmed only by the Worker's echo and recipient broadcast.
Future<void> _report(
  PartySession sender,
  PartySession receiver,
  double position,
) async {
  Future<ServerMessage> next(PartySession session) => session.client.messages
      .firstWhere(
        (m) =>
            m is PositionReport && m.from == sender.me!.id && m.pos == position,
      )
      .timeout(_deadline);
  final echo = next(sender);
  final delivery = next(receiver);
  sender.reportPosition(position);
  final reports = await Future.wait([echo, delivery]);
  final confirmed = reports.first as PositionReport;
  final received = reports.last as PositionReport;
  expect(received.at, confirmed.at);
  expect(confirmed.at, greaterThan(0));
  expect(sender.positionReports[sender.me!.id], same(confirmed));
  expect(receiver.positionReports[sender.me!.id], same(received));
}

void main() {
  final base = Platform.environment['WP_API'];
  final emulator = Platform.environment['WP_AUTH_EMULATOR'] ?? '127.0.0.1:9099';

  test('paired manual reports require refresh after reconnect and reset per episode', () async {
    final owner = ApiClient(
      base: Uri.parse(base!),
      token: await emulatorGuest(emulator),
    );
    final viewer = ApiClient(
      base: Uri.parse(base),
      token: await emulatorGuest(emulator),
    );
    final party = await owner.createParty(
      title: 'Paired reports',
      appId: 'netflix',
      voiceOn: false,
    );
    final host = PartySession(
      party.id,
      PartyClient(uri: () => owner.partySocketUri(party.id)),
    );
    addTearDown(host.dispose);
    await until(() => host.ready && host.isHost);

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
    await until(() => guest.ready && host.members.length == 2);
    expect(guest.me!.id, isNot(host.me!.id));
    final guestId = guest.me!.id;
    host.load('nf:80100172', title: 'Episode 1');
    await until(() => guest.state.mediaTitle == 'Episode 1');
    host.seek(60);
    await until(() => guest.state.position == 60);
    await _report(host, guest, 60);
    await _report(guest, host, 64);
    final oldGuestReport = guest.positionReports[guestId]!;
    final oldHostReport = guest.positionReports[host.me!.id]!;
    final reportClock = guest.clockForReport(oldGuestReport);
    expect(
      oldGuestReport.pos - reportClock.expectedPosition(oldGuestReport.at),
      4,
    );

    final disconnected = guest.client.status
        .firstWhere((s) => s == ConnectionStatus.reconnecting)
        .timeout(_deadline);
    await guest.client.debugDropConnection();
    await disconnected;
    await reconnectEntered.future.timeout(_deadline);
    await until(() => host.members.length == 1);
    expect(host.positionReports.containsKey(guestId), isFalse);
    expect(guest.ready, isFalse);
    // Offline reports cannot become new confirmations or be queued for later.
    guest.reportPosition(999);
    expect(guest.positionReports[guestId], same(oldGuestReport));

    host.reportPosition(62);
    await until(() => host.positionReports[host.me!.id]?.pos == 62);
    releaseReconnect.complete();
    await until(() => guest.ready && host.members.length == 2);
    await _barrier(guest, 10000000000301);
    await _barrier(host, 10000000000302);
    expect(attempts, 2);
    expect(guest.me!.id, guestId);
    // Welcome restores the clock, but does not replay manual snapshots.
    expect(guest.positionReports[guestId], same(oldGuestReport));
    expect(guest.positionReports[host.me!.id], same(oldHostReport));
    expect(host.positionReports.containsKey(guestId), isFalse);
    expect(guest.clockForReport(oldGuestReport), same(reportClock));

    await _report(guest, host, 70);
    expect(guest.positionReports[guestId], isNot(same(oldGuestReport)));
    expect(host.positionReports[guestId]?.pos, 70);
    await _report(host, guest, 65);
    expect(guest.positionReports[host.me!.id], isNot(same(oldHostReport)));
    expect(guest.state.position, 60);
    expect(guest.state.playing, isFalse);

    // Search-backed episode changes can retain the same service media ID.
    host.load('nf:80100172', title: 'Episode 2');
    await until(
      () =>
          host.state.mediaTitle == 'Episode 2' &&
          guest.state.mediaTitle == 'Episode 2',
    );
    expect(host.positionReports, isEmpty);
    expect(guest.positionReports, isEmpty);
    await _report(guest, host, parseCompanionTime('4218')!.toDouble());
    expect(host.positionReports[guestId]?.pos, 2538);
    await _report(guest, host, parseCompanionTime('48:00:00')!.toDouble());

    expect(host.positionReports.keys, [guestId]);
    expect(guest.positionReports.keys, [guestId]);
    expect(host.positionReports[guestId]?.pos, 172800);
  }, skip: base == null ? 'set WP_API to run against a server' : false);
}
