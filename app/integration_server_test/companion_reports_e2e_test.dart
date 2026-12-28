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
  expect(
    received.version,
    sender.watchTogether ? sender.state.version : isNull,
  );
  expect(confirmed.version, received.version);
  expect(confirmed.at, greaterThan(0));
  expect(sender.positionReports[sender.me!.id], same(confirmed));
  expect(receiver.positionReports[sender.me!.id], same(received));
}

PartySession connect(ApiClient api, String code) {
  final session = PartySession(
    code,
    PartyClient(uri: () => api.partySocketUri(code)),
  );
  addTearDown(session.dispose);
  return session;
}

void main() {
  final base = Platform.environment['WP_API'];
  final emulator = Platform.environment['WP_AUTH_EMULATOR'] ?? '127.0.0.1:9099';

  Future<({PartySession host, PartySession guest, ApiClient viewer})>
  pair() async {
    final url = Uri.parse(base!);
    final owner = ApiClient(base: url, token: await emulatorGuest(emulator));
    final viewer = ApiClient(base: url, token: await emulatorGuest(emulator));
    final party = await owner.createParty(
      title: 'Watch together',
      appId: 'netflix',
      voiceOn: false,
      chatOn: false,
    );
    final host = connect(owner, party.id);
    await until(() => host.ready && host.isHost);
    final guest = connect(viewer, party.id);
    await until(() => guest.ready && host.members.length == 2);
    host.load('nf:80100172', title: 'Night Shift · S1 E3', position: 720);
    await until(
      () => [host, guest].every((s) => s.state.position == 720 && s.clockReady),
      what: 'both clients received the same target and measured the clock',
    );
    for (final phone in [host, guest]) {
      expect(phone.watchTogether, isTrue);
      expect(phone.chatOn || phone.voiceOn, isFalse);
    }
    return (host: host, guest: guest, viewer: viewer);
  }

  test(
    'one check-in per account, scheduled start, cancel and old reports',
    () async {
      final (:host, :guest, :viewer) = await pair();
      final guestId = guest.me!.id;
      final version = guest.state.version;
      guest.setReadiness('wait');
      await until(() => host.watchReadiness[guestId] == 'wait');
      final second = connect(viewer, host.code);
      await until(
        () => second.clockReady && second.watchReadiness[guestId] == 'wait',
        what: 'a second device on the same account saw the active check-in',
      );
      expect(host.members, hasLength(2));
      second.setReadiness('ready');
      await until(
        () =>
            guest.watchReadiness[guestId] == 'ready' &&
            host.watchReadiness[guestId] == 'ready',
      );
      expect(host.watchReadiness, hasLength(1));
      second.dispose();
      await _barrier(guest, 10000000000201);
      expect(host.watchReadiness[guestId], 'ready');
      expect(host.state.version, version);
      // The host can start without sending a personal readiness signal.
      final before = host.serverNow();
      host.startWatchCountdown(720, 15000);
      await until(() => host.state.playing && guest.state.playing);
      expect(host.state.refTime, guest.state.refTime);
      expect(host.state.refTime - before, closeTo(15000, 1500));
      expect(guest.state.expectedPosition(guest.state.refTime - 1), 720);
      expect(guest.watchReadiness, isEmpty);
      host.pauseWatch(720);
      await until(() => !host.state.playing && !guest.state.playing);
      expect(guest.state.position, 720);
      final earlier = guest.state.version;
      host.load('nf:80100172', title: 'Night Shift · S1 E4');
      await until(
        () => guest.state.version > earlier && host.state.version > earlier,
      );
      guest.sendRaw(Outgoing.at(720, version: earlier));
      await _barrier(guest, 10000000000202);
      await _barrier(host, 10000000000203);
      expect(guest.positionReports, isEmpty);
      expect(host.positionReports, isEmpty);
      // Older clients still report and count down using the original frames.
      guest.sendRaw(Outgoing.at(11));
      await until(() => host.positionReports[guestId]?.pos == 11);
      host.sendRaw(Outgoing.countdown(11));
      await until(() => guest.state.playing);
      expect(guest.state.expectedPosition(guest.state.refTime - 1), 11);
      expect(
        guest.state.countdownRemaining(guest.serverNow()),
        inInclusiveRange(1, 4000),
      );
    },
    skip: base == null ? 'set WP_API to run against a server' : false,
  );

  test(
    'a pause request is private, retractable and only the host can accept',
    () async {
      final (:host, :guest, viewer: _) = await pair();
      final other = connect(
        ApiClient(base: Uri.parse(base!), token: await emulatorGuest(emulator)),
        host.code,
      );
      await until(() => other.ready && host.members.length == 3);
      host.play(300);
      await until(
        () =>
            [host, guest, other].every((s) => s.state.playing && s.clockReady),
      );
      final version = host.state.version;
      guest.askToPause();
      await until(
        () => guest.pauseRequests.isNotEmpty && host.pauseRequests.isNotEmpty,
      );
      final first = host.pauseRequests.single;
      expect(first.from, guest.me!.id);
      expect(guest.pauseRequests.single.id, first.id);
      expect(host.state.version, version);
      await _barrier(other, 10000000000204);
      expect(other.pauseRequests, isEmpty);
      guest.withdrawPause();
      await until(
        () => host.pauseRequests.isEmpty && guest.pauseRequests.isEmpty,
      );
      guest.askToPause();
      await until(() => host.pauseRequests.isNotEmpty);
      final current = host.pauseRequests.single;
      expect(current.id, isNot(first.id));
      host.resolvePause(current.id, accept: true);
      await until(
        () => [
          host,
          guest,
          other,
        ].every((s) => !s.state.playing && s.pauseRequests.isEmpty),
      );
      expect(host.state.version, version + 1);
      expect(host.state.position, guest.state.position);
      expect(guest.lastChangeBy, host.me!.id);
      expect(host.state.position, greaterThanOrEqualTo(300));
    },
    skip: base == null ? 'set WP_API to run against a server' : false,
  );

  test(
    'a request cannot outlive handover or be accepted by a previous host',
    () async {
      final (:host, :guest, viewer: _) = await pair();
      host.play(12);
      await until(() => guest.state.playing && host.state.playing);
      guest.askToPause();
      await until(
        () => guest.pauseRequests.isNotEmpty && host.pauseRequests.isNotEmpty,
      );
      final request = host.pauseRequests.single;
      final version = host.state.version;
      host.handOver(guest.me!.id);
      await until(() => guest.isHost && !host.isHost);
      expect(host.pauseRequests, isEmpty);
      expect(guest.pauseRequests, isEmpty);
      host.sendRaw(Outgoing.watch('accept', version, id: request.id));
      await _barrier(host, 10000000000205);
      expect(host.state.playing, isTrue);
      expect(host.state.version, version);
      expect(guest.state.version, version);
    },
    skip: base == null ? 'set WP_API to run against a server' : false,
  );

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
    host.load('nf:80100172', title: 'Episode 1', position: 754);
    await until(
      () =>
          host.state.mediaTitle == 'Episode 1' &&
          guest.state.mediaTitle == 'Episode 1',
    );
    for (final viewer in [host, guest]) {
      if (Platform.environment['WP_EXPECT_WATCH_DISABLED'] == 'true') {
        expect(viewer.watchTogether, isFalse);
      }
      expect(viewer.state.position, 754);
      expect(viewer.state.playing, isFalse);
    }
    host.countdown(754);
    await until(() => host.state.playing && guest.state.playing);
    expect(guest.state.refTime, host.state.refTime);
    expect(guest.state.expectedPosition(guest.state.refTime - 1), 754);
    // Cancel the scheduled start using the same pause the phone sends.
    host.pause(754);
    await until(() => !host.state.playing && !guest.state.playing);
    expect(guest.state.position, 754);
    expect(guest.state.countdownRemaining(guest.serverNow()), 0);
    host.seek(60);
    await until(() => guest.state.position == 60);
    await _report(host, guest, 60);
    // Keep the three reports after reconnect within the Worker burst limit.
    await _report(guest, host, parseCompanionTime('4218')!.toDouble());
    expect(host.positionReports[guestId]?.pos, 2538);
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
    expect(guest.state.position, 0);
    expect(guest.state.playing, isFalse);
    await _report(guest, host, 5);
    expect(host.positionReports.keys, [guestId]);
    expect(guest.positionReports.keys, [guestId]);
    expect(host.positionReports[guestId]?.pos, 5);
    await _report(guest, host, parseCompanionTime('48:00:00')!.toDouble());
    expect(host.positionReports.keys, [guestId]);
    expect(guest.positionReports.keys, [guestId]);
    expect(host.positionReports[guestId]?.pos, 172800);
  }, skip: base == null ? 'set WP_API to run against a server' : false);
}
