import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/links/invite_links.dart';
import 'package:watch_party/push/push_service.dart';

class _Messaging implements PushMessaging {
  Future<String?>? pending;
  @override
  Future<String?> getToken() async => pending ?? 'device-token';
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

class _UncertainRegistration extends ApiClient {
  _UncertainRegistration() : super(token: () async => 'token');
  final response = Completer<void>();
  final serverTokens = <String>{};
  final removed = <String>[];

  @override
  Future<void> registerDevice(String token, String platform) async {
    serverTokens.add(token);
    await response.future;
  }

  @override
  Future<void> unregisterDevice(String token) async {
    removed.add(token);
    serverTokens.remove(token);
  }
}

void main() {
  test(
    'sign-out removes a previous process registration after delayed lookup',
    () async {
      final api = _UncertainRegistration();
      api.serverTokens.add('device-token');
      final lookup = Completer<String?>();
      final messaging = _Messaging()..pending = lookup.future;
      final links = InviteLinks(const Stream.empty());
      final push = PushService(api: api, messaging: messaging, links: links);
      addTearDown(() {
        push.dispose();
        links.dispose();
      });
      final signingIn = push.onAuthChanged('alice');
      await pumpEventQueue();
      final signingOut = push.unregister();
      lookup.complete('device-token');
      await signingIn;
      await signingOut;
      expect(api.serverTokens, isEmpty);
      expect(api.removed, ['device-token']);
    },
  );

  test(
    'a stalled launch lookup cannot block sign-out or delete later',
    () async {
      final api = _UncertainRegistration();
      api.serverTokens.add('device-token');
      final lookup = Completer<String?>();
      final messaging = _Messaging()..pending = lookup.future;
      final links = InviteLinks(const Stream.empty());
      final push = PushService(
        api: api,
        messaging: messaging,
        links: links,
        signOutLookupTimeout: const Duration(milliseconds: 10),
      );
      addTearDown(() {
        push.dispose();
        links.dispose();
      });
      final signingIn = push.onAuthChanged('alice');
      await pumpEventQueue();
      await push.unregister().timeout(const Duration(seconds: 1));
      expect(api.removed, isEmpty);
      lookup.complete('device-token');
      await signingIn;
      expect(api.removed, isEmpty);
      expect(push.registeredToken, isNull);
    },
  );

  test(
    'a new account supersedes pending cleanup before its registration',
    () async {
      final api = _UncertainRegistration();
      api.response.complete();
      final lookup = Completer<String?>();
      final messaging = _Messaging()..pending = lookup.future;
      final links = InviteLinks(const Stream.empty());
      final push = PushService(api: api, messaging: messaging, links: links);
      addTearDown(() {
        push.dispose();
        links.dispose();
      });
      final alice = push.onAuthChanged('alice');
      await pumpEventQueue();
      final signingOut = push.unregister();
      messaging.pending = null;
      final bob = push.onAuthChanged('bob');
      await pumpEventQueue();
      lookup.complete('device-token');
      await Future.wait([alice, signingOut, bob]);
      expect(api.removed, isEmpty);
      expect(api.serverTokens, {'device-token'});
      expect(push.registeredToken, 'device-token');
    },
  );

  test('failed token lookup still permits sign-out', () async {
    final api = _UncertainRegistration();
    final lookup = Completer<String?>();
    final messaging = _Messaging()..pending = lookup.future;
    final links = InviteLinks(const Stream.empty());
    final push = PushService(api: api, messaging: messaging, links: links);
    addTearDown(() {
      push.dispose();
      links.dispose();
    });
    final signingIn = push.onAuthChanged('alice');
    await pumpEventQueue();
    final signingOut = push.unregister();
    lookup.completeError(StateError('unavailable'));
    await Future.wait([signingIn, signingOut]);
    expect(api.removed, isEmpty);
  });

  for (final failure in [
    ApiTimeoutException(),
    http.ClientException('response lost'),
    ApiException(503, 'unavailable'),
  ]) {
    for (final logoutDuringRequest in [false, true]) {
      test(
        'sign-out removes an uncertain device registration '
        '(${failure.runtimeType}, logout during request $logoutDuringRequest)',
        () async {
          final api = _UncertainRegistration();
          final links = InviteLinks(const Stream.empty());
          final push = PushService(
            api: api,
            messaging: _Messaging(),
            links: links,
          );
          addTearDown(() {
            push.dispose();
            links.dispose();
          });
          final signingIn = push.onAuthChanged('alice');
          await pumpEventQueue();
          expect(api.serverTokens, {'device-token'});
          final signingOut = logoutDuringRequest ? push.unregister() : null;
          api.response.completeError(failure);
          await signingIn;
          await (signingOut ?? push.unregister());
          expect(api.removed, ['device-token']);
          expect(api.serverTokens, isEmpty);
          expect(push.registeredToken, isNull);
        },
      );
    }
  }
}
