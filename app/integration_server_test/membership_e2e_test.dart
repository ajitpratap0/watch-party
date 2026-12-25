@Tags(['e2e'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';

import 'party_e2e_test.dart' show emulatorGuest, until;

void main() {
  final base = Platform.environment['WP_API'];
  final emulator = Platform.environment['WP_AUTH_EMULATOR'] ?? '127.0.0.1:9099';
  test(
    'concurrent arrivals preserve eight seats and a shared host seat',
    () async {
      final users = await Future.wait(
        List.generate(
          10,
          (_) async => ApiClient(
            base: Uri.parse(base!),
            token: await emulatorGuest(emulator),
          ),
        ),
      );
      final party = await users.first.createParty(title: 'Concurrent seats');
      final sessions = <PartySession>[];
      addTearDown(() {
        for (final s in sessions) {
          s.dispose();
        }
      });
      PartySession connect(ApiClient api) {
        final s = PartySession(
          party.id,
          PartyClient(uri: () => api.partySocketUri(party.id)),
        );
        sessions.add(s);
        return s;
      }

      final host = connect(users.first);
      await until(() => host.ready && host.isHost);
      final duplicate = connect(users.first);
      await until(() => duplicate.ready);
      expect(duplicate.isHost, isTrue);
      expect(host.members.length, 1);
      final arrivals = users.skip(1).map(connect).toList();
      await until(() => arrivals.every((s) => s.ready || s.roomFull));
      final accepted = arrivals.where((s) => s.ready).toList();
      final rejected = arrivals.where((s) => s.roomFull).toList();
      expect(accepted.length, 7);
      expect(rejected.length, 2);
      await until(
        () => host.members.length == 8 && duplicate.members.length == 8,
      );
      expect(host.members.map((m) => m.id).toSet().length, 8);
      sessions.remove(host);
      host.dispose();
      await until(() => duplicate.ready && duplicate.isHost);
      duplicate.load('aqz-KE-bpKQ');
      await until(
        () => accepted.every((s) => s.state.mediaId == 'aqz-KE-bpKQ'),
      );
      expect(duplicate.members.length, 8);
      // A third device remains on the existing account's seat at capacity.
      final third = connect(users.first);
      await until(() => third.ready);
      expect(third.isHost, isTrue);
      expect(third.members.length, 8);
      sessions.remove(duplicate);
      duplicate.dispose();
      sessions.remove(third);
      third.dispose();
      await until(() => accepted.every((s) => s.members.length == 7));
      await until(() => accepted.where((s) => s.isHost).length == 1);
      final rejectedIndex = arrivals.indexOf(rejected.first) + 1;
      final retry = connect(users[rejectedIndex]);
      await until(() => retry.ready && retry.members.length == 8);
      expect(retry.state.mediaId, 'aqz-KE-bpKQ');
      expect(
        rejected.every((s) => s.status == ConnectionStatus.closed),
        isTrue,
      );
    },
    skip: base == null ? 'set WP_API to run against a server' : false,
  );

  test('handover rejects former host controls and retains reactions and title reset', () async {
    final users = await Future.wait(
      List.generate(
        3,
        (_) async => ApiClient(
          base: Uri.parse(base!),
          token: await emulatorGuest(emulator),
        ),
      ),
    );
    final party = await users.first.createParty(
      title: 'Transfer checks',
      appId: 'netflix',
    );
    final sessions = <PartySession>[];
    addTearDown(() {
      for (final s in sessions) {
        s.dispose();
      }
    });
    PartySession connect(ApiClient api) {
      final s = PartySession(
        party.id,
        PartyClient(uri: () => api.partySocketUri(party.id)),
      );
      sessions.add(s);
      return s;
    }

    final host = connect(users.first);
    await until(() => host.ready && host.isHost);
    final guest = connect(users[1]);
    final observer = connect(users[2]);
    await until(() => sessions.every((s) => s.ready && s.members.length == 3));
    host.load('nf:80100172', title: 'First title');
    await until(() => guest.state.mediaId == 'nf:80100172');
    observer.reportPosition(42);
    await until(() => host.positionReports.containsKey(observer.me!.id));
    host.handOver(guest.me!.id);
    await until(
      () => guest.isHost && !host.isHost && observer.hostId == guest.me!.id,
    );
    final denied = host.client.messages
        .firstWhere((m) => m is ServerError)
        .timeout(const Duration(seconds: 5));
    host.client.send(Outgoing.pause(999));
    expect(await denied, isA<ServerError>());
    expect(guest.state.position, isNot(999));
    final reactions = sessions
        .map((s) => s.reactions.first.timeout(const Duration(seconds: 5)))
        .toList();
    observer.react('🔥');
    final received = await Future.wait(reactions);
    expect(
      received.every((r) => r.emoji == '🔥' && r.from == observer.me!.id),
      isTrue,
    );
    guest.load('nf:80100173', title: 'Second title');
    await until(() => sessions.every((s) => s.state.mediaId == 'nf:80100173'));
    expect(sessions.every((s) => s.positionReports.isEmpty), isTrue);
    final preview = (await users.first.getParty(party.id))!;
    expect(preview.hostUserId, isEmpty);
    expect(preview.mediaId, isNull);
    expect(
      (preview.appId, preview.chatOn, preview.voiceOn),
      ('netflix', true, true),
    );
  }, skip: base == null ? 'set WP_API to run against a server' : false);
}
