import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/auth/auth_service.dart';
import 'package:watch_party/links/invite_links.dart';
import 'package:watch_party/profile/profile_screen.dart';
import 'package:watch_party/push/push_service.dart';

import 'support/harness.dart';

class _Messaging implements PushMessaging {
  AuthorizationStatus status = AuthorizationStatus.denied;
  Future<AuthorizationStatus> Function()? read;
  int prompts = 0;
  int checks = 0;
  int tokens = 0;

  @override
  Future<AuthorizationStatus> getAuthorizationStatus() async {
    checks++;
    return read == null ? status : read!();
  }

  @override
  Future<bool> requestPermission() async {
    prompts++;
    return true;
  }

  @override
  Future<String?> getToken() async {
    tokens++;
    return null;
  }

  @override
  Future<void> deleteToken() async {}
  @override
  Future<void> finishTokenDeletion() async {}
  @override
  Future<PushPayload?> initialMessage() async => null;
  @override
  Stream<String> get onTokenRefresh => const Stream.empty();
  @override
  Stream<PushPayload> get onForeground => const Stream.empty();
  @override
  Stream<PushPayload> get onOpened => const Stream.empty();
}

class _User extends Fake implements User {
  _User(this.uid);
  @override
  final String uid;
  @override
  String get displayName => uid;
  @override
  bool get isAnonymous => false;
  @override
  String get email => '$uid@example.test';
}

class _Firebase extends Fake implements FirebaseAuth {
  final users = StreamController<User?>.broadcast();
  @override
  User? currentUser = _User('alice');
  @override
  Stream<User?> userChanges() => users.stream;
}

void main() {
  late _Messaging messaging;
  late PushService push;
  late InviteLinks links;

  setUp(() {
    messaging = _Messaging();
    links = InviteLinks(const Stream.empty());
    push = PushService(
      api: fakeApi(),
      messaging: messaging,
      links: links,
      registrationLookupTimeout: const Duration(milliseconds: 500),
    );
  });

  tearDown(() {
    push.dispose();
    links.dispose();
    debugDefaultTargetPlatformOverride = null;
  });

  Future<void> mount(WidgetTester tester, {bool available = true}) async {
    final prefs = await testPrefs();
    final profile = Builder(
      builder: (context) => ProfileView(
        name: 'Synthetic viewer',
        how: 'Guest',
        isGuest: false,
        prefs: prefs,
        onEdit: null,
        onLinkGoogle: () {},
        onSignOut: null,
        theme: Theme.of(context),
        errorColor: Theme.of(context).colorScheme.error,
      ),
    );
    await tester.pumpWidget(
      available
          ? PushScope(push: push, child: app(prefs, profile))
          : app(prefs, profile),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Room invites'), 250);
    await tester.pumpAndSettle();
  }

  for (final entry in {
    AuthorizationStatus.authorized: 'Allowed on this phone',
    AuthorizationStatus.provisional: 'Allowed quietly on this phone',
    AuthorizationStatus.denied: 'Not allowed on this phone',
    AuthorizationStatus.deniedPermanently: 'Not allowed on this phone',
    AuthorizationStatus.notDetermined: 'Permission not decided',
  }.entries) {
    testWidgets('Profile reports ${entry.key} without requesting permission', (
      tester,
    ) async {
      messaging.status = entry.key;
      await mount(tester);
      expect(find.text(entry.value), findsOneWidget);
      expect(
        find.textContaining('Invite codes and links still work.'),
        findsOneWidget,
      );
      expect(find.textContaining('does not confirm delivery'), findsOneWidget);
      expect(messaging.checks, 1);
      expect(messaging.prompts, 0);
      expect(messaging.tokens, 0);
    });
  }

  testWidgets('missing push support keeps fallback usable', (tester) async {
    await mount(tester, available: false);
    expect(find.text('Notification status unavailable'), findsOneWidget);
    expect(
      find.textContaining('Invite codes and links still work.'),
      findsOneWidget,
    );
    expect(messaging.checks, 0);
    expect(find.widgetWithText(TextButton, 'Refresh status'), findsNothing);
  });

  testWidgets('an unavailable check hides internal errors and can retry', (
    tester,
  ) async {
    messaging.read = () async => throw StateError('private platform detail');
    await mount(tester);
    expect(find.text('Notification status unavailable'), findsOneWidget);
    expect(find.textContaining('private platform detail'), findsNothing);
    messaging.read = null;
    messaging.status = AuthorizationStatus.authorized;
    await tester.tap(find.widgetWithText(TextButton, 'Refresh status'));
    await tester.pumpAndSettle();
    expect(find.text('Allowed on this phone'), findsOneWidget);
    expect(messaging.prompts, 0);
  });

  testWidgets('returning from Settings refreshes without repeating a prompt', (
    tester,
  ) async {
    await mount(tester);
    expect(find.text('Not allowed on this phone'), findsOneWidget);
    final pending = Completer<AuthorizationStatus>();
    messaging.read = () => pending.future;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.text('Checking notification permission…'), findsOneWidget);
    expect(find.text('Not allowed on this phone'), findsNothing);
    pending.complete(AuthorizationStatus.authorized);
    await tester.pumpAndSettle();
    expect(find.text('Allowed on this phone'), findsOneWidget);
    expect(messaging.prompts, 0);
  });

  testWidgets('a stale check cannot replace newer permission after resume', (
    tester,
  ) async {
    final oldRead = Completer<AuthorizationStatus>();
    messaging.read = () => oldRead.future;
    await mount(tester);
    messaging.read = null;
    messaging.status = AuthorizationStatus.denied;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    oldRead.complete(AuthorizationStatus.authorized);
    await tester.pumpAndSettle();
    expect(find.text('Not allowed on this phone'), findsOneWidget);
    expect(find.text('Allowed on this phone'), findsNothing);
    expect(messaging.prompts, 0);
  });

  testWidgets('a stalled permission check becomes unavailable', (tester) async {
    final pending = Completer<AuthorizationStatus>();
    messaging.read = () => pending.future;
    await mount(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Notification status unavailable'), findsOneWidget);
    pending.complete(AuthorizationStatus.authorized);
    await tester.pumpAndSettle();
    expect(find.text('Notification status unavailable'), findsOneWidget);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      'Settings guidance stays reachable on $platform at large text',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          tester.platformDispatcher.clearTextScaleFactorTestValue();
        });
        await mount(tester);
        await tester.ensureVisible(
          find.widgetWithText(TextButton, 'Notification settings'),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.widgetWithText(TextButton, 'Notification settings'),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining(
            platform == TargetPlatform.android
                ? 'Apps'
                : 'Settings → Notifications',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('Yapcorn'), findsOneWidget);
        await tester.ensureVisible(find.widgetWithText(TextButton, 'Done'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(TextButton, 'Done'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(messaging.prompts, 0);
      },
    );
  }

  testWidgets('account replacement ignores the old Profile permission read', (
    tester,
  ) async {
    final pending = Completer<AuthorizationStatus>();
    messaging.read = () => pending.future;
    final firebase = _Firebase();
    addTearDown(firebase.users.close);
    final prefs = await testPrefs();
    await tester.pumpWidget(
      PushScope(
        push: push,
        child: app(
          prefs,
          ProfileScreen(
            auth: AuthService(auth: firebase),
            api: fakeApi(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    messaging.read = null;
    messaging.status = AuthorizationStatus.denied;
    firebase.currentUser = _User('bob');
    firebase.users.add(firebase.currentUser);
    await tester.pumpAndSettle();
    pending.complete(AuthorizationStatus.authorized);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Room invites'), 250);
    expect(find.text('Not allowed on this phone'), findsOneWidget);
    expect(find.text('Allowed on this phone'), findsNothing);
    expect(messaging.prompts, 0);
  });

  testWidgets('a late permission result after leaving Profile is ignored', (
    tester,
  ) async {
    final pending = Completer<AuthorizationStatus>();
    messaging.read = () => pending.future;
    await mount(tester);
    await tester.pumpWidget(const SizedBox());
    pending.completeError(StateError('late private detail'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
