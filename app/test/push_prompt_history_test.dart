import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:watch_party/push/push_service.dart';

class _Settings extends Fake implements NotificationSettings {
  _Settings(this.authorizationStatus);
  @override
  final AuthorizationStatus authorizationStatus;
}

class _Firebase extends Fake implements FirebaseMessaging {
  final tokenCalls = <String>[];
  Future<void> Function()? deleting;
  final refreshes = StreamController<String>();

  @override
  Stream<String> get onTokenRefresh => refreshes.stream;

  @override
  Future<String?> getToken({
    String? vapidKey,
    String? serviceWorkerScriptPath,
  }) async {
    tokenCalls.add('get');
    return 'device-token';
  }

  @override
  Future<void> deleteToken() async {
    tokenCalls.add('delete');
    await deleting?.call();
  }

  AuthorizationStatus status = AuthorizationStatus.denied;
  AuthorizationStatus response = AuthorizationStatus.authorized;
  Future<NotificationSettings> Function()? read;
  Future<NotificationSettings> Function()? prompt;
  int prompts = 0;

  @override
  Future<NotificationSettings> getNotificationSettings() async =>
      read == null ? _Settings(status) : read!();

  @override
  Future<NotificationSettings> requestPermission({
    bool alert = true,
    bool announcement = false,
    bool badge = true,
    bool carPlay = false,
    bool criticalAlert = false,
    bool provisional = false,
    bool sound = true,
    bool providesAppNotificationSettings = false,
  }) async {
    prompts++;
    return prompt == null ? _Settings(response) : prompt!();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('an offline token deletion is finished after a restart, once', () async {
    final offline = _Firebase()
      ..deleting = () async => throw StateError('offline');
    await expectLater(
      FirebasePushMessaging(offline).deleteToken(),
      throwsStateError,
    );
    final restarted = _Firebase();
    final messaging = FirebasePushMessaging(restarted);
    await messaging.finishTokenDeletion();
    await messaging.finishTokenDeletion();
    expect(restarted.tokenCalls, ['delete']);
  });

  test(
    'a new account never gets the token that sign-out must delete',
    () async {
      final firebase = _Firebase()
        ..deleting = () async => throw StateError('offline');
      final messaging = FirebasePushMessaging(firebase);
      await expectLater(messaging.deleteToken(), throwsStateError);
      await expectLater(messaging.getToken(), throwsStateError);
      expect(firebase.tokenCalls, isNot(contains('get')));

      final slow = Completer<void>();
      firebase
        ..tokenCalls.clear()
        ..deleting = () => slow.future;
      final deleting = messaging.deleteToken();
      final token = messaging.getToken();
      await pumpEventQueue();
      expect(firebase.tokenCalls, ['delete']);
      slow.complete();
      await deleting;
      expect(await token, 'device-token');
      expect(firebase.tokenCalls, ['delete', 'get']);
    },
  );

  test('a refresh during a deletion waits for the token after it', () async {
    final slow = Completer<void>();
    final firebase = _Firebase()..deleting = () => slow.future;
    final messaging = FirebasePushMessaging(firebase);
    final tokens = <String>[];
    final refreshed = messaging.onTokenRefresh.listen(tokens.add);
    firebase.refreshes.add('first');
    await pumpEventQueue();
    expect(tokens, ['first']);
    final deleting = messaging.deleteToken();
    firebase.refreshes.add('doomed');
    await pumpEventQueue();
    expect(tokens, ['first']);
    slow.complete();
    await deleting;
    await pumpEventQueue();
    expect(tokens, ['first', 'device-token']);

    // The same goes for one that failed and is still owed.
    firebase.deleting = () async => throw StateError('offline');
    await expectLater(messaging.deleteToken(), throwsStateError);
    firebase.refreshes.add('doomed');
    await pumpEventQueue();
    expect(tokens, ['first', 'device-token']);
    await refreshed.cancel();
  });

  testWidgets('a stalled deletion is given up and tried again', (tester) async {
    final firebase = _Firebase()..deleting = () => Completer<void>().future;
    final messaging = FirebasePushMessaging(firebase);
    Object? error;
    unawaited(messaging.deleteToken().catchError((Object e) => error = e));
    await tester.pump(const Duration(seconds: 31));
    expect(error, isA<TimeoutException>());
    firebase
      ..tokenCalls.clear()
      ..deleting = null;
    expect(await messaging.getToken(), 'device-token');
    expect(firebase.tokenCalls, ['delete', 'get']);
  });

  for (final status in [
    AuthorizationStatus.denied,
    AuthorizationStatus.notDetermined,
  ]) {
    test('a genuine first request remains possible from $status', () async {
      final firebase = _Firebase()..status = status;
      expect(await FirebasePushMessaging(firebase).requestPermission(), isTrue);
      expect(firebase.prompts, 1);
    });
  }

  for (final response in [
    AuthorizationStatus.authorized,
    AuthorizationStatus.denied,
  ]) {
    test('a previous room request ($response) survives a process restart', () async {
      final first = _Firebase()..response = response;
      await FirebasePushMessaging(first).requestPermission();
      expect(first.prompts, 1);
      // Android can still offer another prompt after permission is turned off.
      // Recreate the adapter, retaining only the device-local preference store.
      final restarted = _Firebase()..status = AuthorizationStatus.denied;
      expect(
        await FirebasePushMessaging(restarted).requestPermission(),
        isFalse,
      );
      expect(restarted.prompts, 0);
      final store = await SharedPreferences.getInstance();
      expect(store.getKeys(), hasLength(1));
      expect(store.get(store.getKeys().single), isTrue);
    });
  }

  for (final status in [
    AuthorizationStatus.authorized,
    AuthorizationStatus.provisional,
  ]) {
    test(
      'observing $status suppresses later prompts after Settings revocation',
      () async {
        final granted = _Firebase()..status = status;
        expect(
          await FirebasePushMessaging(granted).getAuthorizationStatus(),
          status,
        );
        expect(granted.prompts, 0);
        final restarted = _Firebase();
        expect(
          await FirebasePushMessaging(restarted).requestPermission(),
          isFalse,
        );
        expect(restarted.prompts, 0);
      },
    );

    test('a current $status needs no system permission request', () async {
      final firebase = _Firebase()..status = status;
      expect(await FirebasePushMessaging(firebase).requestPermission(), isTrue);
      expect(firebase.prompts, 0);
    });
  }

  test('permanent denial does not invoke the OS request API', () async {
    final firebase = _Firebase()
      ..status = AuthorizationStatus.deniedPermanently;
    expect(await FirebasePushMessaging(firebase).requestPermission(), isFalse);
    expect(firebase.prompts, 0);
  });

  test('concurrent cold-start room calls share one first prompt', () async {
    final status = Completer<NotificationSettings>();
    final response = Completer<NotificationSettings>();
    final firebase = _Firebase();
    firebase.read = () => status.future;
    firebase.prompt = () => response.future;
    final messaging = FirebasePushMessaging(firebase);
    final first = messaging.requestPermission();
    final second = messaging.requestPermission();
    status.complete(_Settings(AuthorizationStatus.denied));
    await pumpEventQueue();
    expect(firebase.prompts, 1);
    response.complete(_Settings(AuthorizationStatus.authorized));
    expect(await Future.wait([first, second]), [true, true]);
  });

  test(
    'history is written before an interrupted OS request can finish',
    () async {
      final pending = Completer<NotificationSettings>();
      final firebase = _Firebase()..prompt = () => pending.future;
      final asking = FirebasePushMessaging(firebase).requestPermission();
      await pumpEventQueue();
      expect(firebase.prompts, 1);
      final restarted = _Firebase();
      expect(
        await FirebasePushMessaging(restarted).requestPermission(),
        isFalse,
      );
      expect(restarted.prompts, 0);
      pending.complete(_Settings(AuthorizationStatus.denied));
      expect(await asking, isFalse);
    },
  );

  test(
    'a failed OS request cannot automatically repeat in a new process',
    () async {
      final firebase = _Firebase()
        ..prompt = () async => throw StateError('request interrupted');
      await expectLater(
        FirebasePushMessaging(firebase).requestPermission(),
        throwsStateError,
      );
      final restarted = _Firebase();
      expect(
        await FirebasePushMessaging(restarted).requestPermission(),
        isFalse,
      );
      expect(restarted.prompts, 0);
    },
  );

  test(
    'a later Settings grant is visible after a suppressed request',
    () async {
      final firebase = _Firebase()..response = AuthorizationStatus.denied;
      await FirebasePushMessaging(firebase).requestPermission();
      final restarted = _Firebase();
      final messaging = FirebasePushMessaging(restarted);
      expect(await messaging.requestPermission(), isFalse);
      restarted.status = AuthorizationStatus.authorized;
      expect(
        await messaging.getAuthorizationStatus(),
        AuthorizationStatus.authorized,
      );
      expect(await messaging.requestPermission(), isTrue);
      expect(restarted.prompts, 0);
    },
  );

  test('an unavailable status does not trigger a speculative prompt', () async {
    final firebase = _Firebase()
      ..read = () async => throw StateError('unavailable');
    await expectLater(
      FirebasePushMessaging(firebase).requestPermission(),
      throwsStateError,
    );
    expect(firebase.prompts, 0);
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
    firebase.read = null;
    expect(await FirebasePushMessaging(firebase).requestPermission(), isTrue);
    expect(firebase.prompts, 1);
  });
}
