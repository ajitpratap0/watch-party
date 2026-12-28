@Tags(['e2e'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';

import 'party_e2e_test.dart' show emulatorGuest, until;
import 'silent_path.dart';

void main() {
  final base = Platform.environment['WP_API'];
  final emulator = Platform.environment['WP_AUTH_EMULATOR'] ?? '127.0.0.1:9099';

  test('eight seats retain playback across shared-account handover and reconnect', () async {
    final users = await Future.wait(
      List.generate(
        8,
        (_) async => ApiClient(
          base: Uri.parse(base!),
          token: await emulatorGuest(emulator),
        ),
      ),
    );
    final party = await users.first.createParty(title: 'Full-room handover');
    final sessions = <PartySession>[];
    addTearDown(() {
      for (final session in sessions) {
        session.dispose();
      }
    });
    final hostPath = SilentPath();
    PartySession connect(ApiClient api) {
      final session = PartySession(
        party.id,
        PartyClient(
          uri: () => api.partySocketUri(party.id),
          connect: sessions.isEmpty ? hostPath.connect : null,
        ),
      );
      sessions.add(session);
      return session;
    }

    final formerHost = connect(users.first);
    await until(() => formerHost.ready && formerHost.isHost);
    for (final user in users.skip(1)) {
      connect(user);
    }
    await until(
      () => sessions.every((s) => s.ready && s.members.length == 8),
      what: 'all eight participants joined',
    );
    final nextHost = sessions[1];
    final guest = sessions.last;
    final memberIds = formerHost.members.map((m) => m.id).toSet();
    expect(memberIds.length, 8);

    // Before adding a second host device, lose replies on the only host
    // socket. The probe must allow a normal reconnect inside Worker grace.
    final hostId = formerHost.me!.id;
    final roles = <String?>[];
    void observeHost() => roles.add(guest.hostId);
    guest.addListener(observeHost);
    try {
      final retry = formerHost.client.status
          .firstWhere((status) => status == ConnectionStatus.reconnecting)
          .timeout(const Duration(seconds: 5));
      hostPath.silence();
      formerHost.client.probeConnection();
      await hostPath.droppedPong.future.timeout(const Duration(seconds: 2));
      await retry;
      await until(
        () =>
            formerHost.ready &&
            formerHost.clockReady &&
            formerHost.isHost &&
            sessions.every((s) => s.members.length == 8),
        what: 'silent host reclaimed its seat with a calibrated clock',
      );
      expect(formerHost.me!.id, hostId);
      expect(guest.hostId, hostId);
      expect(roles, everyElement(hostId));
    } finally {
      guest.removeListener(observeHost);
    }

    // Both accounts have two devices, but each still occupies just one seat.
    // Joining at capacity must not prevent either device from following the
    // account's role when the remote changes hands.
    final formerHostOther = connect(users.first);
    final nextHostOther = connect(users[1]);
    await until(
      () => sessions.every((s) => s.ready && s.members.length == 8),
      what: 'both additional devices joined the existing seats at capacity',
    );
    expect(formerHostOther.me!.id, formerHost.me!.id);
    expect(nextHostOther.me!.id, nextHost.me!.id);
    expect(sessions.where((s) => s.isHost), [formerHost, formerHostOther]);

    // Compare the authoritative timeline at one common instant. This checks
    // protocol continuity, not rendered-player drift or phone network latency.
    final mediaId = 'aqz-KE-bpKQ';
    formerHost.load(mediaId);
    await until(() => sessions.every((s) => s.state.mediaId == mediaId));
    formerHost.play(37);
    await until(() => sessions.every((s) => s.state.playing));
    final timeline = formerHost.state;
    void expectTimeline(PlaybackState expected) {
      for (final session in sessions) {
        final actual = session.state;
        expect(actual.mediaId, expected.mediaId);
        expect(actual.playing, expected.playing);
        expect(actual.version, expected.version);
        expect(actual.refTime, expected.refTime);
        expect(actual.position, expected.position);
        expect(actual.rate, expected.rate);
        expect(
          actual.expectedPosition(expected.refTime + 10000),
          expected.expectedPosition(expected.refTime + 10000),
        );
      }
    }

    formerHost.handOver(nextHost.me!.id);
    await until(
      () => sessions.every((s) => s.hostId == nextHost.me!.id),
      what: 'all devices received the new host',
    );
    expect(sessions.where((s) => s.isHost), [nextHost, nextHostOther]);
    expectTimeline(timeline);

    // Reconnect the actual session so its cached role and timeline must be
    // reconciled with a new Worker welcome, rather than constructing a client.
    final reconnecting = formerHost.client.status
        .firstWhere((s) => s == ConnectionStatus.reconnecting)
        .timeout(const Duration(seconds: 5));
    await formerHost.client.debugDropConnection();
    await reconnecting;
    await until(
      () => sessions.every(
        (s) => s.ready && s.members.length == 8 && s.hostId == nextHost.me!.id,
      ),
      what: 'former host rejoined the full room as a guest',
    );
    expect(formerHost.isHost, isFalse);
    expect(formerHostOther.isHost, isFalse);
    expectTimeline(timeline);
    for (final session in sessions) {
      expect(session.members.map((m) => m.id).toSet(), memberIds);
    }

    Future<void> rejected(
      PartySession sender,
      Map<String, Object?> command,
    ) async {
      final response = sender.client.messages
          .firstWhere((m) => m is ServerError)
          .timeout(const Duration(seconds: 5));
      // Use raw commands to exercise Worker authorization independently of UI.
      sender.client.send(command);
      expect(
        await response,
        isA<ServerError>().having((e) => e.code, 'code', ErrorCodes.notHost),
      );
    }

    await rejected(formerHost, Outgoing.pause(999));
    await rejected(formerHost, Outgoing.handOver(formerHost.me!.id));
    await rejected(formerHostOther, Outgoing.seek(777));
    await rejected(formerHostOther, Outgoing.handOver(formerHost.me!.id));
    await rejected(guest, Outgoing.seek(888));
    expectTimeline(timeline);
    expect(sessions.every((s) => s.hostId == nextHost.me!.id), isTrue);

    nextHost.pause(73);
    await until(
      () => sessions.every(
        (s) =>
            !s.state.playing &&
            s.state.position == 73 &&
            s.state.version > timeline.version,
      ),
      what: 'new host paused all devices',
    );
    expectTimeline(nextHost.state);
    expect(sessions.every((s) => s.lastChangeBy == nextHost.me!.id), isTrue);
    final pausedVersion = nextHost.state.version;

    // A deliberate leave on one promoted device must not vacate its account's
    // seat or give control away while the other device is still watching.
    // Await the server's membership broadcast as the close-processing barrier.
    final deviceLeft = sessions
        .where((s) => s != nextHost)
        .map(
          (s) => s.client.messages
              .firstWhere((m) => m is MembersUpdate)
              .timeout(const Duration(seconds: 5)),
        )
        .toList();
    sessions.remove(nextHost);
    nextHost.dispose();
    await Future.wait(deviceLeft);
    expect(nextHostOther.isHost, isTrue);
    expectTimeline(nextHostOther.state);
    for (final session in sessions) {
      expect(session.hostId, nextHostOther.me!.id);
      expect(session.members.map((m) => m.id).toSet(), memberIds);
    }

    nextHostOther.play(73);
    await until(
      () => sessions.every(
        (s) => s.state.playing && s.state.version > pausedVersion,
      ),
      what: 'remaining host device resumed all devices',
    );
    expectTimeline(nextHostOther.state);
    expect(
      sessions.every((s) => s.lastChangeBy == nextHostOther.me!.id),
      isTrue,
    );
    expect(sessions.where((s) => s.isHost), [nextHostOther]);
  }, skip: base == null ? 'set WP_API to run against a server' : false);
}
