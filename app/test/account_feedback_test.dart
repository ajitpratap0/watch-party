import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/auth/auth_service.dart';
import 'package:watch_party/home/welcome_screen.dart';
import 'package:watch_party/home/home_screen.dart';
import 'package:watch_party/ui/glass.dart';
import 'package:watch_party/auth/account_feedback.dart';

import 'support/harness.dart';

class _Firebase implements FirebaseAuth {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Auth extends AuthService {
  _Auth(this.failure) : super(auth: _Firebase());
  final Object failure;
  int guestCalls = 0;
  @override
  Future<void> signInWithGoogle() async => throw failure;
  @override
  Future<void> signInAsGuest(String name) async {
    guestCalls++;
    throw failure;
  }
}

void main() {
  testWidgets('welcome background fills tall screens below sign-in options', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(393, 950);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      app(
        await testPrefs(),
        WelcomeScreen(auth: _Auth(StateError('unused')), api: fakeApi()),
      ),
    );
    expect(tester.getSize(find.byType(AmbientBackdrop)), const Size(393, 950));
  });
  testWidgets('sign-in error is visible on a short screen at large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final auth = _Auth(StateError('private internal detail'));
    await tester.pumpWidget(
      app(await testPrefs(), WelcomeScreen(auth: auth, api: fakeApi())),
    );
    final button = find.text('Continue with Google');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    final error = find.text('Something went wrong. Please try again.');
    expect(tester.getTopLeft(error).dy, greaterThanOrEqualTo(0));
    expect(tester.getBottomLeft(error).dy, lessThanOrEqualTo(568));
    expect(tester.takeException(), isNull);
  });
  testWidgets('home linking cancellation shows no snackbar', (tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      app(
        await testPrefs(),
        Scaffold(
          body: HomeScreen(
            api: fakeApi(),
            userName: 'Test guest',
            isGuest: true,
            onManageApps: () {},
            onLinkGoogle: () async => throw const GoogleSignInException(
              code: GoogleSignInExceptionCode.canceled,
            ),
          ),
        ),
      ),
    );
    await tester.ensureVisible(find.text('Link Google'));
    await tester.tap(find.text('Link Google'));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    expect(tester.takeException(), isNull);
  });
  test(
    'account-link cancellation is silent and other failures hide details',
    () {
      expect(
        accountFeedback(
          const GoogleSignInException(
            code: GoogleSignInExceptionCode.canceled,
            description: 'private',
          ),
        ),
        isNull,
      );
      expect(
        accountFeedback(
          FirebaseAuthException(code: 'unknown', message: 'private'),
        ),
        'Something went wrong. Please try again.',
      );
    },
  );
  for (final item in [
    (
      FirebaseAuthException(
        code: 'network-request-failed',
        message: 'private internal detail',
      ),
      'Check your connection and try again.',
    ),
    (
      StateError('private internal detail'),
      'Something went wrong. Please try again.',
    ),
    (
      const GoogleSignInException(
        code: GoogleSignInExceptionCode.canceled,
        description: 'private internal detail',
      ),
      null,
    ),
  ]) {
    testWidgets('Google feedback handles ${item.$1.runtimeType} safely', (
      tester,
    ) async {
      final auth = _Auth(item.$1);
      await tester.pumpWidget(
        app(await testPrefs(), WelcomeScreen(auth: auth, api: fakeApi())),
      );
      await tester.ensureVisible(find.text('Continue with Google'));
      await tester.tap(find.text('Continue with Google'));
      await tester.pumpAndSettle();
      expect(find.textContaining('private internal detail'), findsNothing);
      if (item.$2 != null) expect(find.text(item.$2!), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets(
    'guest name validation prevents authentication for empty or long names',
    (tester) async {
      final auth = _Auth(StateError('authentication should not run'));
      await tester.pumpWidget(
        app(await testPrefs(), WelcomeScreen(auth: auth, api: fakeApi())),
      );
      final guest = find.text('Continue as guest');
      await tester.ensureVisible(guest);
      await tester.tap(guest);
      await tester.pumpAndSettle();
      expect(find.text('Enter a name first'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'a' * 41);
      await tester.ensureVisible(guest);
      await tester.tap(guest);
      await tester.pumpAndSettle();
      expect(auth.guestCalls, 0);
      expect(
        find.text('Use a name with 40 characters or fewer'),
        findsOneWidget,
      );
    },
  );
}
