// Run with WP_API and WP_AUTH_EMULATOR against local test services.
@Tags(['e2e'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/links/invite_links.dart';
import 'package:watch_party/push/push_service.dart';

import 'party_e2e_test.dart' show emulatorGuest;

const _deadline = Duration(seconds: 6);

/// Supply a synthetic device identity without contacting Firebase Messaging.
class _Messaging implements PushMessaging {
  _Messaging(this.token);
  final String token;
  @override
  Future<String?> getToken() async => token;
  @override
  Stream<String> get onTokenRefresh => const Stream.empty();
  @override
  Future<void> deleteToken() async {}
  @override
  Future<void> finishTokenDeletion() async {}
  @override
  Future<bool> requestPermission() async => true;
  @override
  Future<AuthorizationStatus> getAuthorizationStatus() async =>
      AuthorizationStatus.authorized;
  @override
  Future<PushPayload?> initialMessage() async => null;
  @override
  Stream<PushPayload> get onOpened => const Stream.empty();
  @override
  Stream<PushPayload> get onForeground => const Stream.empty();
}

/// Hold one fully received registration response after the Worker commits it.
class _ObserveDeviceRequests extends http.BaseClient {
  _ObserveDeviceRequests({
    this.holdRegistration = false,
    this.dropRegistration = false,
  });
  final bool holdRegistration;
  final bool dropRegistration;
  final _inner = http.Client();
  final accepted = Completer<void>();
  final release = Completer<void>();
  final deletes = <int>[];
  var puts = 0;
  var offlineDeletes = false;
  var deleteAttempts = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.method == 'DELETE' &&
        request.url.path.startsWith('/api/devices/')) {
      deleteAttempts++;
      if (offlineDeletes) {
        // Fail before forwarding so the Worker retains the registration.
        throw http.ClientException('Device is offline', request.url);
      }
    }
    final response = await _inner.send(request);
    final bytes = await response.stream.toBytes();
    if (request.method == 'PUT' && request.url.path == '/api/devices') {
      puts++;
      expect(response.statusCode, 200);
      if (holdRegistration && puts == 1) {
        accepted.complete();
        await release.future.timeout(_deadline);
      }
      if (dropRegistration && puts == 1) {
        throw http.ClientException(
          'Registration response lost after commit',
          request.url,
        );
      }
    }
    if (request.method == 'DELETE' &&
        request.url.path.startsWith('/api/devices/')) {
      deletes.add(response.statusCode);
    }
    return http.StreamedResponse(
      Stream.value(bytes),
      response.statusCode,
      headers: response.headers,
    );
  }

  @override
  void close() => _inner.close();
}

void main() {
  final base = Platform.environment['WP_API'];
  final emulator = Platform.environment['WP_AUTH_EMULATOR'] ?? '127.0.0.1:9099';

  test(
    'a friend invite reports an unavailable sender only after acceptance',
    () async {
      final url = Uri.parse(base!);
      expect(url.host, isIn(['127.0.0.1', 'localhost', '::1']));
      final host = ApiClient(base: url, token: await emulatorGuest(emulator));
      final guest = ApiClient(base: url, token: await emulatorGuest(emulator));
      await host.setName('Test host');
      await guest.setName('Test guest');
      final room = await host.createParty(voiceOn: false);
      await host.addFriend((await guest.friends()).code);
      final recipient = (await host.friends()).outgoing.single.id;

      Future<void> expectFailure(int status, String error) async {
        await expectLater(
          host.inviteFriends(room.id, [recipient]),
          throwsA(
            isA<ApiException>()
                .having((e) => e.status, 'status', status)
                .having((e) => jsonDecode(e.body)['error'], 'error', error),
          ),
        );
      }

      await expectFailure(403, 'not_friends');
      await guest.acceptFriend((await guest.friends()).incoming.single.id);
      await expectFailure(503, 'push_unavailable');
      expect((await guest.getParty(room.id))?.id, room.id);
    },
    skip:
        base == null ||
            Platform.environment['WP_EXPECT_PUSH_DISABLED'] != 'true'
        ? 'requires a local Worker without FCM_SERVICE_ACCOUNT'
        : false,
  );

  test(
    'offline account cleanup retries after the device changes owner',
    () async {
      final aliceToken = await emulatorGuest(emulator);
      final bobToken = await emulatorGuest(emulator);
      final device = 'test-device-${DateTime.now().microsecondsSinceEpoch}';
      final aliceHttp = _ObserveDeviceRequests();
      final bobHttp = _ObserveDeviceRequests();
      final aliceLinks = InviteLinks(const Stream.empty());
      final bobLinks = InviteLinks(const Stream.empty());
      final alice = PushService(
        api: ApiClient(
          base: Uri.parse(base!),
          token: aliceToken,
          httpClient: aliceHttp,
        ),
        messaging: _Messaging(device),
        links: aliceLinks,
        platform: 'android',
      );
      final bob = PushService(
        api: ApiClient(
          base: Uri.parse(base),
          token: bobToken,
          httpClient: bobHttp,
        ),
        messaging: _Messaging(device),
        links: bobLinks,
        platform: 'android',
      );
      addTearDown(() {
        alice.dispose();
        bob.dispose();
        aliceLinks.dispose();
        bobLinks.dispose();
        aliceHttp.close();
        bobHttp.close();
      });

      await alice.onAuthChanged('alice').timeout(_deadline);
      expect(alice.registeredToken, device);
      aliceHttp.offlineDeletes = true;
      await alice.unregister().timeout(_deadline);
      expect(alice.registeredToken, isNull);
      expect(aliceHttp.deleteAttempts, 1);
      expect(aliceHttp.deletes, isEmpty);

      await bob.onAuthChanged('bob').timeout(_deadline);
      expect(bob.registeredToken, device);

      // Retry on the same signed-out service: only retained cleanup state can
      // issue this DELETE, since no new token lookup or sign-in occurs.
      aliceHttp.offlineDeletes = false;
      await alice.unregister().timeout(_deadline);
      expect(aliceHttp.deleteAttempts, 2);
      expect(aliceHttp.deletes, [404]);
      expect(aliceHttp.puts, 1);
      expect(bobHttp.puts, 1);

      // A missing device finishes Alice's retained cleanup.
      await alice.unregister().timeout(_deadline);
      expect(aliceHttp.deleteAttempts, 2);
      await bob.unregister().timeout(_deadline);
      expect(bobHttp.deletes, [204]);
      expect(bob.registeredToken, isNull);
    },
    skip: base == null ? 'set WP_API to run against a server' : false,
  );

  for (final dropRegistration in [false, true]) {
    test(
      dropRegistration
          ? 'lost registration response cleanup preserves the new device owner'
          : 'old account cleanup preserves a device reassigned while its response waits',
      () async {
        final aliceToken = await emulatorGuest(emulator);
        final bobToken = await emulatorGuest(emulator);
        final device = 'test-device-${DateTime.now().microsecondsSinceEpoch}';
        final aliceHttp = _ObserveDeviceRequests(
          holdRegistration: true,
          dropRegistration: dropRegistration,
        );
        final bobHttp = _ObserveDeviceRequests();
        final aliceLinks = InviteLinks(const Stream.empty());
        final bobLinks = InviteLinks(const Stream.empty());
        final alice = PushService(
          api: ApiClient(
            base: Uri.parse(base!),
            token: aliceToken,
            httpClient: aliceHttp,
          ),
          messaging: _Messaging(device),
          links: aliceLinks,
          platform: 'android',
        );
        final bob = PushService(
          api: ApiClient(
            base: Uri.parse(base),
            token: bobToken,
            httpClient: bobHttp,
          ),
          messaging: _Messaging(device),
          links: bobLinks,
          platform: 'android',
        );
        addTearDown(() {
          if (!aliceHttp.release.isCompleted) aliceHttp.release.complete();
          alice.dispose();
          bob.dispose();
          aliceLinks.dispose();
          bobLinks.dispose();
          aliceHttp.close();
          bobHttp.close();
        });

        final registering = alice.onAuthChanged('alice');
        await aliceHttp.accepted.future.timeout(_deadline);
        var cleaned = false;
        Future<void>? cleanup;
        if (!dropRegistration) {
          cleanup = alice.unregister().then((_) => cleaned = true);
        }
        await bob.onAuthChanged('bob').timeout(_deadline);
        expect(bob.registeredToken, device);
        expect(cleaned, isFalse);
        expect(aliceHttp.deletes, isEmpty);

        aliceHttp.release.complete();
        await registering.timeout(_deadline);
        if (dropRegistration) {
          // The Worker committed the PUT, but Alice never confirmed registration.
          expect(alice.registeredToken, isNull);
          cleanup = alice.unregister();
        }
        await cleanup!.timeout(_deadline);
        expect(alice.registeredToken, isNull);
        expect(aliceHttp.deletes, [404]);
        expect(aliceHttp.puts, 1);
        expect(bobHttp.puts, 1);

        // The real DELETE succeeds only if Bob still owns the D1 row.
        await bob.unregister().timeout(_deadline);
        expect(bobHttp.deletes, [204]);
        expect(bob.registeredToken, isNull);
      },
      skip: base == null ? 'set WP_API to run against a server' : false,
    );
  }
}
