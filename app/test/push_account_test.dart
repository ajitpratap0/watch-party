import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/links/invite_links.dart';
import 'package:watch_party/push/push_service.dart';

class _Messaging implements PushMessaging {
  @override
  Future<String?> getToken() async => 'device-token';
  @override
  Stream<String> get onTokenRefresh => const Stream.empty();
  @override
  Future<void> deleteToken() async {}
  @override
  Future<bool> requestPermission() async => true;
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
