import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/links/invite_links.dart';
import 'package:watch_party/push/push_service.dart';

class _Messaging implements PushMessaging {
  Future<String?> Function() lookup = () async => null;
  Future<AuthorizationStatus>? pendingAuthorization;
  AuthorizationStatus authorization = AuthorizationStatus.authorized;
  int asks = 0;
  int lookups = 0;
  int statusChecks = 0;
  int deletions = 0;
  int deletionRetries = 0;
  Future<void> Function()? deleting;
  final refresh = StreamController<String>.broadcast();

  @override
  Future<String?> getToken() {
    lookups++;
    return lookup();
  }

  @override
  Future<AuthorizationStatus> getAuthorizationStatus() async {
    statusChecks++;
    return pendingAuthorization ?? authorization;
  }

  @override
  Future<bool> requestPermission() async {
    asks++;
    return authorization == AuthorizationStatus.authorized;
  }

  @override
  Future<void> deleteToken() async {
    deletions++;
    await deleting?.call();
  }

  @override
  Future<void> finishTokenDeletion() async {
    deletionRetries++;
    throw StateError('offline');
  }

  @override
  Stream<String> get onTokenRefresh => refresh.stream;
  @override
  Future<PushPayload?> initialMessage() async => null;
  @override
  Stream<PushPayload> get onForeground => const Stream.empty();
  @override
  Stream<PushPayload> get onOpened => const Stream.empty();
}

class _Api extends ApiClient {
  _Api() : super(token: () async => 'synthetic-auth');
  final registered = <String>[];
  final removed = <String>[];
  final cleanupFailures = <String>{};
  final events = <String>[];
  Future<void> Function(String)? registering;
  Future<void> Function(String)? removing;

  @override
  Future<void> registerDevice(String token, String platform) async {
    events.add('PUT $token');
    registered.add(token);
    await registering?.call(token);
  }

  @override
  Future<void> unregisterDevice(String token) async {
    events.add('DELETE $token');
    removed.add(token);
    await removing?.call(token);
    if (cleanupFailures.contains(token)) throw StateError('offline');
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late _Messaging messaging;
  late _Api api;
  late InviteLinks links;
  late PushService push;

  void initialize() {
    messaging = _Messaging();
    api = _Api();
    links = InviteLinks(const Stream.empty());
    push = PushService(
      api: api,
      messaging: messaging,
      links: links,
      signOutTimeout: const Duration(milliseconds: 300),
      registrationLookupTimeout: const Duration(milliseconds: 500),
    );
  }

  tearDown(() async {
    push.dispose();
    links.dispose();
    await messaging.refresh.close();
  });

  Future<void> resume() async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pumpEventQueue();
  }

  for (final status in [
    AuthorizationStatus.denied,
    AuthorizationStatus.notDetermined,
    AuthorizationStatus.deniedPermanently,
  ]) {
    test('$status registers nothing until notifications are allowed', () async {
      initialize();
      messaging.authorization = status;
      messaging.lookup = () async => 'current-device';
      await push.start();
      await push.onAuthChanged('alice');
      messaging.refresh.add('rotated-device');
      await resume();
      expect(messaging.lookups, 0);
      expect(api.registered, isEmpty);

      messaging.authorization = AuthorizationStatus.authorized;
      await push.requestPermissionOnce();
      expect(api.registered, ['current-device']);
    });
  }

  test('a phone that allows notifications without asking registers', () async {
    initialize();
    messaging.lookup = () async => 'current-device';
    await push.onAuthChanged('alice');
    expect(api.registered, ['current-device']);
    expect(messaging.asks, 0);
  });

  test('sign-out deletes the token as well as its registration', () async {
    initialize();
    messaging.lookup = () async => 'current-device';
    await push.onAuthChanged('alice');
    await push.unregister();
    expect(api.removed, ['current-device']);
    expect(messaging.deletions, 1);
  });

  test(
    'sign-out with the server unreachable still deletes the token',
    () async {
      initialize();
      messaging.lookup = () async => 'current-device';
      await push.onAuthChanged('alice');
      // A refresh is stuck in the queue ahead of the clean-up.
      final stuck = Completer<void>();
      addTearDown(stuck.complete);
      api.registering = (_) => stuck.future;
      messaging.refresh.add('rotated-device');
      await pumpEventQueue();
      await push.unregister().timeout(const Duration(seconds: 1));
      expect(messaging.deletions, 1);
    },
  );

  test('sign-out does not wait for a stalled token deletion', () async {
    initialize();
    final stuck = Completer<void>();
    addTearDown(stuck.complete);
    messaging.deleting = () => stuck.future;
    messaging.lookup = () async => 'current-device';
    await push.onAuthChanged('alice');
    await push.unregister().timeout(const Duration(seconds: 1));
    expect(api.removed, ['current-device']);
  });

  test('an owed token deletion is retried at launch and on return', () async {
    initialize();
    await push.start();
    expect(messaging.deletionRetries, 1);
    await resume();
    expect(messaging.deletionRetries, 2);
  });

  test('resume retries a launch lookup that stalled while allowed', () async {
    initialize();
    final pending = Completer<String?>();
    messaging.lookup = () => pending.future;
    await push.start();
    final signingIn = push.onAuthChanged('alice');
    await pumpEventQueue();
    messaging.lookup = () async => 'recovered-device';
    await resume();
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(api.registered, ['recovered-device']);
    pending.complete('obsolete-device');
    await signingIn;
    await pumpEventQueue();
    expect(api.registered, ['recovered-device']);
  });

  for (final failed in [false, true]) {
    test(
      'resume recovers a ${failed ? 'failed' : 'null'} launch lookup only after permission grant',
      () async {
        initialize();
        await push.start();
        if (failed) {
          messaging.lookup = () async => throw StateError('unavailable');
        }
        await push.onAuthChanged('alice');
        expect(messaging.lookups, 1);
        messaging.authorization = AuthorizationStatus.denied;
        await push.requestPermissionOnce();
        messaging.lookup = () async => 'current-device';
        await resume();
        expect(api.registered, isEmpty);
        expect(messaging.lookups, 1);
        expect(messaging.statusChecks, greaterThan(0));

        messaging.authorization = AuthorizationStatus.authorized;
        await resume();
        expect(api.registered, ['current-device']);
        await push.requestPermissionOnce();
        await push.onAuthChanged('alice');
        await resume();
        expect(api.registered, ['current-device']);
        expect(messaging.asks, 1);
      },
    );
  }

  test(
    'a stalled lookup expires and a late token cannot undo recovery',
    () async {
      initialize();
      final stalled = Completer<String?>();
      messaging.lookup = () => stalled.future;
      await push.start();
      final signingIn = push.onAuthChanged('alice');
      await pumpEventQueue();
      await Future<void>.delayed(const Duration(milliseconds: 600));
      messaging.authorization = AuthorizationStatus.authorized;
      messaging.lookup = () async => 'recovered-device';
      await resume();
      expect(api.registered, ['recovered-device']);
      stalled.complete('obsolete-device');
      await signingIn;
      await pumpEventQueue();
      expect(api.registered, ['recovered-device']);
    },
  );

  test('a slow unsuperseded launch lookup can still register after its wait expires', () async {
    initialize();
    final pending = Completer<String?>();
    messaging.lookup = () => pending.future;
    await push.onAuthChanged('alice');
    expect(api.registered, isEmpty);
    pending.complete('slow-device');
    await pumpEventQueue();
    expect(api.registered, ['slow-device']);
  });

  test(
    'resume during a stalled launch lookup retries after its wait expires',
    () async {
      initialize();
      final pending = Completer<String?>();
      messaging.lookup = () => pending.future;
      await push.start();
      final signingIn = push.onAuthChanged('alice');
      await pumpEventQueue();
      messaging.authorization = AuthorizationStatus.authorized;
      messaging.lookup = () async => 'recovered-device';
      await resume();
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(api.registered, ['recovered-device']);
      pending.complete('obsolete-device');
      await signingIn;
      await pumpEventQueue();
      expect(api.registered, ['recovered-device']);
    },
  );

  test(
    'a first grant supersedes a pending denied authorization read',
    () async {
      initialize();
      await push.start();
      await push.onAuthChanged('alice');
      messaging.authorization = AuthorizationStatus.denied;
      final pending = Completer<AuthorizationStatus>();
      messaging.pendingAuthorization = pending.future;
      await resume();
      messaging.authorization = AuthorizationStatus.authorized;
      messaging.pendingAuthorization = null;
      messaging.lookup = () async => 'current-device';
      final prompting = push.requestPermissionOnce();
      await pumpEventQueue();
      pending.complete(AuthorizationStatus.denied);
      await prompting;
      expect(api.registered, ['current-device']);
      expect(messaging.asks, 1);
    },
  );

  test('sign-out during recovery ignores the late lookup', () async {
    initialize();
    await push.start();
    await push.onAuthChanged('alice');
    final pending = Completer<String?>();
    messaging.authorization = AuthorizationStatus.authorized;
    messaging.lookup = () => pending.future;
    await resume();
    final signingOut = push.unregister();
    pending.complete('late-device');
    await pumpEventQueue();
    await signingOut;
    expect(api.registered, isEmpty);
    expect(api.removed, ['late-device']);
  });

  test('account replacement ignores an earlier recovery lookup', () async {
    initialize();
    await push.start();
    await push.onAuthChanged('alice');
    final pending = Completer<String?>();
    messaging.authorization = AuthorizationStatus.authorized;
    messaging.lookup = () => pending.future;
    await resume();
    messaging.lookup = () async => 'bob-device';
    await push.onAuthChanged('bob');
    pending.complete('alice-device');
    await pumpEventQueue();
    expect(api.registered, ['bob-device']);
    expect(push.registeredToken, 'bob-device');
  });

  test('refresh wins over an older recovery lookup', () async {
    initialize();
    await push.start();
    await push.onAuthChanged('alice');
    final pending = Completer<String?>();
    messaging.authorization = AuthorizationStatus.authorized;
    messaging.lookup = () => pending.future;
    await resume();
    messaging.refresh.add('rotated-device');
    await pumpEventQueue();
    pending.complete('obsolete-device');
    await pumpEventQueue();
    expect(api.registered, ['rotated-device']);
  });

  test(
    'same-token recovery retries obsolete cleanup without another PUT',
    () async {
      initialize();
      messaging.lookup = () async => 'old-device';
      messaging.authorization = AuthorizationStatus.authorized;
      await push.start();
      await push.onAuthChanged('alice');
      api.cleanupFailures.add('old-device');
      messaging.refresh.add('current-device');
      await pumpEventQueue();
      expect(api.removed, ['old-device']);
      api.cleanupFailures.clear();
      messaging.lookup = () async => 'current-device';
      await resume();
      expect(api.registered, ['old-device', 'current-device']);
      expect(api.removed, ['old-device', 'old-device']);
      await push.unregister();
      expect(api.removed.last, 'current-device');
    },
  );

  test(
    'stalled authorization expires and an old account cannot recover',
    () async {
      initialize();
      await push.start();
      await push.onAuthChanged('alice');
      final pending = Completer<AuthorizationStatus>();
      messaging.pendingAuthorization = pending.future;
      await resume();
      await Future<void>.delayed(const Duration(milliseconds: 600));
      messaging.pendingAuthorization = null;
      messaging.authorization = AuthorizationStatus.authorized;
      messaging.lookup = () async => 'bob-device';
      await push.onAuthChanged('bob');
      await resume();
      pending.complete(AuthorizationStatus.authorized);
      await pumpEventQueue();
      expect(api.registered, ['bob-device']);
    },
  );

  test('a later room visit recovers without a second prompt', () async {
    initialize();
    messaging.authorization = AuthorizationStatus.denied;
    await push.onAuthChanged('alice');
    await push.requestPermissionOnce();
    messaging.authorization = AuthorizationStatus.authorized;
    messaging.lookup = () async => 'current-device';
    await push.requestPermissionOnce();
    expect(api.registered, ['current-device']);
    expect(messaging.asks, 1);
  });

  test(
    'a permission grant retries a failed initial lookup immediately',
    () async {
      initialize();
      await push.onAuthChanged('alice');
      messaging.authorization = AuthorizationStatus.authorized;
      messaging.lookup = () async => 'current-device';
      await push.requestPermissionOnce();
      expect(api.registered, ['current-device']);
      expect(messaging.asks, 1);
    },
  );

  test('undetermined and unavailable authorization do not prompt and can recover later', () async {
    initialize();
    await push.start();
    await push.onAuthChanged('alice');
    messaging.authorization = AuthorizationStatus.notDetermined;
    messaging.lookup = () async => 'current-device';
    await resume();
    expect(messaging.lookups, 1);
    messaging.pendingAuthorization = Future.error(StateError('unavailable'));
    await resume();
    expect(messaging.lookups, 1);
    expect(messaging.asks, 0);
    messaging.pendingAuthorization = null;
    messaging.authorization = AuthorizationStatus.authorized;
    await resume();
    expect(api.registered, ['current-device']);
    expect(messaging.asks, 0);
  });

  test('a recovered provisional grant does not request permission', () async {
    initialize();
    await push.start();
    await push.onAuthChanged('alice');
    messaging.authorization = AuthorizationStatus.provisional;
    messaging.lookup = () async => 'current-device';
    await resume();
    expect(api.registered, ['current-device']);
    expect(messaging.asks, 0);
  });

  test(
    'concurrent resumes share a lookup and disposal ignores its result',
    () async {
      initialize();
      await push.start();
      await push.onAuthChanged('alice');
      final pending = Completer<String?>();
      messaging.authorization = AuthorizationStatus.authorized;
      messaging.lookup = () => pending.future;
      await resume();
      await resume();
      expect(messaging.lookups, 2);
      push.dispose();
      pending.complete('late-device');
      await pumpEventQueue();
      await resume();
      expect(api.registered, isEmpty);
      expect(messaging.lookups, 2);
    },
  );

  test(
    'a refresh in flight cannot be undone by a pending recovery continuation',
    () async {
      initialize();
      await push.start();
      final lookup = Completer<String?>();
      final registered = Completer<void>();
      messaging.authorization = AuthorizationStatus.authorized;
      messaging.lookup = () => lookup.future;
      final signingIn = push.onAuthChanged('alice');
      await pumpEventQueue();
      await resume();
      api.registering = (token) async {
        if (token == 'new-device') await registered.future;
      };
      messaging.refresh.add('new-device');
      await pumpEventQueue();
      lookup.complete('old-device');
      await pumpEventQueue();
      registered.complete();
      await signingIn;
      await pumpEventQueue();
      expect(api.registered, ['new-device']);
      expect(push.registeredToken, 'new-device');
    },
  );

  for (final boundary in ['token', 'authorization']) {
    for (final transition in ['sign-out', 'account replacement', 'disposal']) {
      for (final fails in [false, true]) {
        test(
          'late $boundary ${fails ? 'error' : 'result'} after $transition is ignored',
          () async {
            initialize();
            final token = Completer<String?>();
            final authorization = Completer<AuthorizationStatus>();
            await push.start();
            if (boundary == 'token') messaging.lookup = () => token.future;
            await push.onAuthChanged('alice');
            if (boundary == 'authorization') {
              messaging.pendingAuthorization = authorization.future;
              await resume();
              await Future<void>.delayed(const Duration(milliseconds: 600));
            }
            messaging.pendingAuthorization = null;
            messaging.lookup = () async => null;
            switch (transition) {
              case 'sign-out':
                await push.unregister();
              case 'account replacement':
                messaging.lookup = () async => 'bob-device';
                await push.onAuthChanged('bob');
              case 'disposal':
                push.dispose();
            }
            if (boundary == 'token') {
              if (fails) {
                token.completeError(StateError('late unavailable'));
              } else {
                token.complete('alice-device');
              }
            } else if (fails) {
              authorization.completeError(StateError('late unavailable'));
            } else {
              authorization.complete(AuthorizationStatus.authorized);
            }
            await pumpEventQueue();
            expect(
              api.registered,
              transition == 'account replacement' ? ['bob-device'] : isEmpty,
            );
            expect(api.removed, isEmpty);
          },
        );
      }
    }
  }

  test(
    'account replacement stops further old cleanup before its PUT',
    () async {
      initialize();
      await push.start();
      messaging.lookup = () async => 'old-device-1';
      await push.onAuthChanged('alice');
      api.cleanupFailures.addAll(['old-device-1', 'old-device-2']);
      messaging.refresh.add('old-device-2');
      await pumpEventQueue();
      messaging.refresh.add('current-device');
      await pumpEventQueue();
      api.cleanupFailures.clear();
      final pending = Completer<void>();
      api.removing = (token) async {
        if (token == 'old-device-1') await pending.future;
      };
      api.events.clear();
      messaging.authorization = AuthorizationStatus.authorized;
      messaging.lookup = () async => 'current-device';
      await resume();
      expect(api.events, ['DELETE old-device-1']);
      messaging.lookup = () async => 'bob-device';
      final replacing = push.onAuthChanged('bob');
      await pumpEventQueue();
      pending.complete();
      await replacing;
      expect(api.events, [
        'DELETE old-device-1',
        'PUT bob-device',
        'DELETE old-device-2',
        'DELETE current-device',
      ]);
      expect(push.registeredToken, 'bob-device');
    },
  );
}
