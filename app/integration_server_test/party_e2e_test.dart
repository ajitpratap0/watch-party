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
import 'package:shared_preferences/shared_preferences.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/prefs/pending_creation.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';

import '../test/support/harness.dart' show testPrefs;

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

/// Let the Worker commit the first room, then lose the response in transit.
class _LoseFirstCreate extends http.BaseClient {
  final _transport = http.Client();
  String? originalId;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await _transport.send(request);
    if (originalId == null &&
        request.method == 'POST' &&
        request.url.path == '/api/parties' &&
        response.statusCode == 201) {
      final body = await response.stream.bytesToString();
      originalId = (jsonDecode(body) as Map<String, dynamic>)['id'] as String;
      throw http.ClientException('Simulated lost creation response');
    }
    return response;
  }

  @override
  void close() => _transport.close();
}

void main() {
  final base = Platform.environment['WP_API'];
  final emulator = Platform.environment['WP_AUTH_EMULATOR'] ?? '127.0.0.1:9099';

  test(
    'manual retry after a preferences reload recovers the committed room',
    () async {
      final transport = _LoseFirstCreate();
      addTearDown(transport.close);
      final api = ApiClient(
        base: Uri.parse(base!),
        token: await emulatorGuest(emulator),
        httpClient: transport,
      );
      Future<PartyInfo> create(PendingCreation pending) async {
        await pending.bindAccount('same-emulator-guest');
        const settings = ('Retry night', 'prime', true, false);
        return api.createParty(
          title: settings.$1,
          appId: settings.$2,
          chatOn: settings.$3,
          voiceOn: settings.$4,
          idempotencyKey: await pending.begin(api.base, settings),
        );
      }

      final first = await testPrefs();
      await expectLater(
        create(first.pendingCreation),
        throwsA(isA<http.ClientException>()),
      );
      // Rebuild the store using only the serialized value from the first run.
      final prefs = await SharedPreferences.getInstance();
      final reopened = await testPrefs({
        PendingCreation.storageKey: prefs.getString(
          PendingCreation.storageKey,
        )!,
      });
      final recovered = await create(reopened.pendingCreation);
      expect(recovered.id, transport.originalId);
      final preview = (await api.getParty(recovered.id))!;
      expect(
        (preview.title, preview.appId, preview.voiceOn, preview.chatOn),
        ('Retry night', 'prime', false, true),
      );
    },
    skip: base == null ? 'set WP_API to run against a server' : false,
  );

  test(
    'a ninth viewer sees a full room and can join after a seat opens',
    () async {
      final users = await Future.wait(
        List.generate(9, (_) async {
          return ApiClient(
            base: Uri.parse(base!),
            token: await emulatorGuest(emulator),
          );
        }),
      );
      final party = await users.first.createParty(title: 'Eight seats');
      final sessions = <PartySession>[];
      addTearDown(() {
        for (final session in sessions) {
          session.dispose();
        }
      });
      PartySession connect(ApiClient api) {
        final session = PartySession(
          party.id,
          PartyClient(uri: () => api.partySocketUri(party.id)),
        );
        sessions.add(session);
        return session;
      }

      final host = connect(users.first);
      await until(() => host.isHost, what: 'host has control');
      for (final user in users.skip(1).take(7)) {
        connect(user);
      }
      await until(
        () => sessions.every((s) => s.ready && s.members.length == 8),
        what: 'all eight viewers see the full room',
      );
      final ninth = connect(users.last);
      await until(
        () => ninth.roomFull && ninth.status == ConnectionStatus.closed,
        what: 'ninth viewer received room-full state',
      );
      expect(ninth.me, isNull);
      sessions.removeAt(1).dispose();
      await until(() => host.members.length == 7, what: 'a seat opened');
      final retried = connect(users.last);
      await until(
        () =>
            retried.ready &&
            retried.members.length == 8 &&
            host.members.length == 8,
        what: 'ninth viewer joined on retry',
      );
      expect(retried.hostId, host.me!.id);
      expect(ninth.status, ConnectionStatus.closed);
    },
    skip: base == null ? 'set WP_API to run against a server' : false,
  );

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
      expect(preview.hostUserId, isEmpty);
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
      host.countdown(30);
      await until(
        () => host.state.playing && guest.state.playing,
        what: 'both phones received the countdown',
      );
      expect(host.state.refTime, guest.state.refTime);
      expect(guest.state.expectedPosition(guest.state.refTime - 1), 30);
      guest.reportPosition(32);
      await until(
        () => host.positionReports[guest.me!.id]?.pos == 32,
        what: 'host received the guest position',
      );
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
      expect(host.positionReports, isEmpty);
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
    expect(party.hostUserId, isNotEmpty);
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

    // Preview exposes the current service and modes, while joined members
    // receive the actual playback state through the room connection.
    final previewToken = await emulatorGuest(emulator);
    Future<void> expectPreview(String appId) async {
      final response = await http.get(
        Uri.parse(base).resolve('/api/parties/${party.id}'),
        headers: {'authorization': 'Bearer ${await previewToken()}'},
      );
      expect(response.statusCode, 200);
      final body = jsonDecode(response.body) as Map<String, dynamic>;
      expect(body.keys.toSet(), {
        'id',
        'title',
        'hostUserId',
        'appId',
        'chatOn',
        'voiceOn',
      });
      expect(body['hostUserId'], '');
      final preview = PartyInfo.fromJson(body);
      expect(preview.mediaId, isNull);
      expect(
        (preview.appId, preview.chatOn, preview.voiceOn),
        (appId, true, true),
      );
    }

    h.load('nf:80100172', title: 'Movie night');
    await until(() => g.state.mediaId == 'nf:80100172');
    await expectPreview('netflix');
    h.load('dQw4w9WgXcQ');
    await until(() => g.state.mediaId == 'dQw4w9WgXcQ');
    await expectPreview('youtube');
    expect(g.hostId, h.me!.id);
    expect(g.members.map((member) => member.id), contains(h.me!.id));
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
