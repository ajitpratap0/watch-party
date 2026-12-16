// End-to-end check of the Dart client against a running server.
//   npx firebase-tools emulators:start --only auth --project demo-watch-party
//   cd server && npx wrangler d1 migrations apply watch-party --local
//   npx wrangler dev --var HOST_GRACE_MS:4000
//   cd app && WP_API=http://127.0.0.1:8787 WP_AUTH_EMULATOR=127.0.0.1:9099 flutter test integration_server_test
@Tags(['e2e'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';

Future<void> until(
  bool Function() cond, {
  Duration timeout = const Duration(seconds: 5),
  String what = 'condition',
}) async {
  final end = DateTime.now().add(timeout);
  while (!cond()) {
    if (DateTime.now().isAfter(end)) {
      throw TimeoutException('$what not met');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// Signs up an anonymous user on the Firebase Auth emulator and returns a token provider.
Future<TokenProvider> emulatorGuest(String emulator) async {
  final res = await http.post(
    Uri.parse(
      'http://$emulator/identitytoolkit.googleapis.com/v1/accounts:signUp?key=fake-api-key',
    ),
    headers: {'content-type': 'application/json'},
    body: jsonEncode({'returnSecureToken': true}),
  );
  expect(res.statusCode, 200, reason: res.body);
  final token =
      (jsonDecode(res.body) as Map<String, dynamic>)['idToken'] as String;
  return () async => token;
}

void main() {
  final base = Platform.environment['WP_API'];
  final emulator = Platform.environment['WP_AUTH_EMULATOR'] ?? '127.0.0.1:9099';

  test(
    'a quiet companion room keeps its settings across a host change',
    () async {
      final owner = ApiClient(
        base: Uri.parse(base!),
        token: await emulatorGuest(emulator),
      );
      final viewer = ApiClient(
        base: Uri.parse(base),
        token: await emulatorGuest(emulator),
      );
      final party = await owner.createParty(
        title: 'Movie night',
        appId: 'netflix',
        chatOn: false,
        voiceOn: false,
      );
      final preview = (await viewer.getParty(party.id))!;
      expect(preview.mediaId, isNull);
      expect(
        (preview.appId, preview.chatOn, preview.voiceOn),
        ('netflix', false, false),
      );

      PartySession connect(ApiClient api) {
        final session = PartySession(
          party.id,
          PartyClient(uri: () => api.partySocketUri(party.id)),
        );
        addTearDown(session.dispose);
        return session;
      }

      final guest = connect(viewer);
      await until(() => guest.me != null, what: 'early invitee joined');
      expect(guest.hostId, isNull);
      expect(guest.isHost, isFalse);
      final host = connect(owner);
      await until(
        () =>
            host.isHost &&
            guest.hostId == host.me?.id &&
            host.members.length == 2,
        what: 'creator has the remote',
      );
      for (final session in [host, guest]) {
        expect(
          (session.appId, session.chatOn, session.voiceOn),
          ('netflix', false, false),
        );
      }
      host.load('nf:80100171', title: 'Opening movie');
      await until(() => guest.state.mediaId == 'nf:80100171');
      host.handOver(guest.me!.id);
      await until(
        () => guest.isHost && !host.isHost,
        what: 'remote transferred',
      );

      // Bypass the app controls to verify that the server enforces both modes.
      final rejected = guest.client.messages.firstWhere(
        (m) => m is ServerError,
      );
      guest.client.send(Outgoing.chat('should be blocked'));
      expect(
        await rejected.timeout(const Duration(seconds: 3)),
        isA<ServerError>().having(
          (e) => e.code,
          'code',
          ErrorCodes.chatDisabled,
        ),
      );
      await expectLater(
        viewer.voice(party.id, 'session'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.status, 'status', 403)
              .having(
                (e) => jsonDecode(e.body)['error'],
                'error',
                'voice_disabled',
              ),
        ),
      );
      guest.load('nf:80100172', title: 'Movie night');
      await until(() => host.state.mediaId == 'nf:80100172');
      expect(host.chat, isEmpty);
      final rejoined = connect(owner);
      await until(() => rejoined.me != null);
      expect(
        (rejoined.appId, rejoined.chatOn, rejoined.voiceOn),
        ('netflix', false, false),
      );
    },
    skip: base == null ? 'set WP_API to run against a server' : false,
  );

  test('two guests share a party: clock, playback, chat', () async {
    final host = ApiClient(
      base: Uri.parse(base!),
      token: await emulatorGuest(emulator),
    );
    final guest = ApiClient(
      base: Uri.parse(base),
      token: await emulatorGuest(emulator),
    );
    await host.setName('Asha');
    await guest.setName('Ben');

    final party = await host.createParty(title: 'E2E');
    expect((await guest.getParty(party.id))!.title, 'E2E');

    final h = PartySession(
      party.id,
      PartyClient(uri: () => host.partySocketUri(party.id)),
    );
    // YouTube rooms give the first connection the remote. Await the host's
    // welcome so ticket lookup timing cannot swap the roles in this test.
    await until(() => h.isHost, what: 'YouTube host joined first');
    final g = PartySession(
      party.id,
      PartyClient(uri: () => guest.partySocketUri(party.id)),
    );
    await until(
      () => h.isHost && g.members.length == 2 && h.members.length == 2,
      what: 'both YouTube room members joined',
    );
    expect(g.isHost, isFalse);

    // Clock offset against the same machine should be near zero.
    await until(() => g.client.clock.hasEstimate);
    expect(g.client.clock.offsetMs.abs(), lessThan(50));

    // A guest opening a link should see what is playing before connecting.
    h.load('nf:80100172', title: 'Movie night');
    await until(() => g.state.mediaId == 'nf:80100172');
    expect((await guest.getParty(party.id))?.mediaId, 'nf:80100172');
    h.load('dQw4w9WgXcQ');
    await until(() => g.state.mediaId == 'dQw4w9WgXcQ');
    expect((await guest.getParty(party.id))?.mediaId, 'dQw4w9WgXcQ');
    h.play(0);
    await until(() => g.state.playing);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final drift =
        (g.state.expectedPosition(g.serverNow()) -
                h.state.expectedPosition(h.serverNow()))
            .abs();
    expect(drift, lessThan(0.05));

    g.pause(1); // guests can't control
    await until(() => g.lastError != null);
    expect(g.state.playing, isTrue);

    g.sendChat('hello');
    await until(() => h.chat.isNotEmpty);
    expect(h.chat.single.from.name, 'Ben');

    // A network drop: the host reconnects inside the grace period (4 s on
    // the test server) and keeps the role, even after the grace is over.
    // Watch the status stream: the reconnect can finish before the drop's
    // close handshake does, so polling the current status could miss it.
    final seen = <ConnectionStatus>[];
    final watch = h.client.status.listen(seen.add);
    await h.client.debugDropConnection();
    await until(
      () => seen.contains(ConnectionStatus.reconnecting),
      what: 'host noticed the drop',
    );
    await until(
      () => h.ready && h.isHost,
      what: 'host welcomed after reconnect',
    );
    await watch.cancel();
    h.sendChat('back online');
    await until(
      () => g.chat.any((message) => message.text == 'back online'),
      what: 'guest received chat after reconnect',
    );
    await Future<void>.delayed(const Duration(seconds: 5));
    expect(h.isHost, isTrue);
    expect(g.isHost, isFalse);

    // Leaving on purpose hands over at once, well inside the grace period.
    h.dispose();
    await until(
      () => g.isHost,
      timeout: const Duration(seconds: 3),
      what: 'guest promoted after the host left',
    );
    g.dispose();
    expect(ConnectionStatus.values, isNotEmpty);
    expect(PlaybackState.empty.version, 0);
  }, skip: base == null ? 'set WP_API to run against a server' : false);
}
