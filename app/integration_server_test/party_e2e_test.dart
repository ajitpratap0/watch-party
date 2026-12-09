// End-to-end check of the Dart client against a running server.
//   npx firebase-tools emulators:start --only auth --project demo-watch-party
//   cd server && npx wrangler d1 migrations apply watch-party --local
//   npx wrangler dev --var HOST_GRACE_MS:2000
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
}) async {
  final end = DateTime.now().add(timeout);
  while (!cond()) {
    if (DateTime.now().isAfter(end)) {
      throw TimeoutException('condition not met');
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
    final g = PartySession(
      party.id,
      PartyClient(uri: () => guest.partySocketUri(party.id)),
    );
    await until(
      () => h.isHost && g.members.length == 2 && h.members.length == 2,
    );
    expect(g.isHost, isFalse);

    // Clock offset against the same machine should be near zero.
    await until(() => g.client.clock.hasEstimate);
    expect(g.client.clock.offsetMs.abs(), lessThan(50));

    h.load('dQw4w9WgXcQ');
    await until(() => g.state.mediaId == 'dQw4w9WgXcQ');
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

    // Host left: it keeps the role for the grace period (2 s on the test
    // server), then the guest is promoted.
    h.dispose();
    final left = DateTime.now();
    await until(() => g.isHost, timeout: const Duration(seconds: 15));
    expect(
      DateTime.now().difference(left),
      greaterThan(const Duration(milliseconds: 1500)),
    );
    g.dispose();
    expect(ConnectionStatus.values, isNotEmpty);
    expect(PlaybackState.empty.version, 0);
  }, skip: base == null ? 'set WP_API to run against a server' : false);
}
