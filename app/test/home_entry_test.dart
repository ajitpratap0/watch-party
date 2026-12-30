import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/apps/apps_screen.dart';
import 'package:watch_party/auth/auth_service.dart';
import 'package:watch_party/home/home_screen.dart';
import 'package:watch_party/home/cinema_banner.dart';
import 'package:watch_party/home/welcome_screen.dart';
import 'package:watch_party/links/invite_links.dart';
import 'package:watch_party/party/join_party_screen.dart';
import 'package:watch_party/shell/app_shell.dart';
import 'package:watch_party/ui/glass.dart';

import 'support/harness.dart';

class _Auth extends Fake implements AuthService {
  final names = <String>[];
  final attempt = Completer<void>();
  int googleAttempts = 0;

  @override
  Future<void> signInAsGuest(String name) {
    names.add(name);
    return attempt.future;
  }

  @override
  Future<void> signInWithGoogle() async {
    googleAttempts++;
  }
}

void main() {
  testWidgets('compact Welcome shows the guest path at double text size', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final auth = _Auth();
    await tester.pumpWidget(
      app(await testPrefs(), WelcomeScreen(auth: auth, api: fakeApi())),
    );
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Guests can join').hitTestable(),
      findsOneWidget,
    );
    await tester.ensureVisible(find.text('Continue as guest'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue as guest'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a name first').hitTestable(), findsOneWidget);
    expect(auth.names, isEmpty);
    expect(auth.googleAttempts, 0);
    expect(tester.takeException(), isNull);
  });

  for (final reduced in [true, false]) {
    testWidgets('Home entrance keeps actions still, reduced motion $reduced', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = phone;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(disableAnimations: reduced);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.pumpWidget(
        app(
          await testPrefs(),
          Scaffold(
            body: HomeScreen(
              api: fakeApi(),
              userName: 'Sam',
              isGuest: false,
              onManageApps: () {},
            ),
          ),
        ),
      );
      final title = find.text('Your first movie night');
      final art = find.byType(CinemaArt);
      final button = find.text('Join with code');
      expect(button.hitTestable(), findsOneWidget);
      final initial = tester.getTopLeft(title);
      final crop = tester.getTopLeft(art);
      final action = tester.getRect(button);
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.getRect(button), action);
      expect(tester.getTopLeft(title) == initial, reduced);
      expect(tester.getTopLeft(art) == crop, reduced);
    });
  }

  testWidgets(
    'an invited guest can correct a short code by pasting an invite',
    (tester) async {
      final api = fakeApi({
        'GET /api/parties/ABCDEFGH': {
          'title': 'Showtime',
          'id': 'ABCDEFGH',
          'hostUserId': 'host',
        },
        'GET /api/voice': {'enabled': false},
      });
      await tester.pumpWidget(
        app(
          await testPrefs(),
          Scaffold(
            body: HomeScreen(
              api: api,
              userName: 'Guest',
              isGuest: true,
              onManageApps: () {},
              onLinkGoogle: () async {},
            ),
          ),
        ),
      );
      expect(find.text('Recent rooms'), findsNothing);
      expect(find.textContaining('on this phone'), findsOneWidget);
      await tester.tap(find.text('Join with code'));
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      await tester.enterText(field, 'AB');
      await tester.tap(find.text('Preview room'));
      await tester.pumpAndSettle();
      expect(
        find.text('Enter all eight characters or paste the full invitation.'),
        findsOneWidget,
      );
      expect(tester.widget<TextField>(field).controller!.text, 'AB');
      await tester.enterText(field, inviteMessage('ABCDEFGH'));
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pumpAndSettle();
      expect(
        tester.widget<JoinPartyScreen>(find.byType(JoinPartyScreen)).party.id,
        'ABCDEFGH',
      );
      expect(find.byType(BottomSheet), findsNothing);
    },
  );

  testWidgets(
    'failed guest entry stays with the guest controls and never starts Google',
    (tester) async {
      final auth = _Auth();
      await tester.pumpWidget(
        app(await testPrefs(), WelcomeScreen(auth: auth, api: fakeApi())),
      );
      final button = find.text('Continue as guest');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      final field = find.byType(EditableText);
      expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
      expect(
        tester.getTopLeft(find.text('Enter a name first')).dy,
        lessThan(tester.getTopLeft(button).dy),
      );
      await tester.enterText(field, '  Jules  ');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pump();
      expect(find.text('Enter a name first'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(PrimaryPill),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsNothing,
      );
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.tap(button);
      await tester.ensureVisible(find.text('Continue with Google'));
      await tester.tap(find.text('Continue with Google'));
      expect(auth.names, ['Jules']);
      expect(auth.googleAttempts, 0);
      auth.attempt.completeError(StateError('private detail'));
      await tester.pumpAndSettle();
      expect(find.textContaining('private detail'), findsNothing);
      expect(
        find.text('Something went wrong. Please try again.'),
        findsOneWidget,
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
    },
  );

  testWidgets(
    'Edit opens local history with the same two private room labels',
    (tester) async {
      final prefs = await testRecentRooms({
        'ABCDEFGH': 'Matinee',
        'HGFEDCBA': 'Matinee',
      });
      await tester.pumpWidget(
        app(
          prefs,
          Scaffold(
            body: HomeScreen(
              api: fakeApi(),
              userName: 'Test',
              isGuest: false,
              onManageApps: () {},
            ),
          ),
        ),
      );
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      final sheet = find.byType(BottomSheet);
      for (final room in prefs.recentRooms) {
        final label = prefs.recentRoomLabel(room);
        expect(
          find.descendant(of: sheet, matching: find.byTooltip('Forget $label')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.textContaining(room.code)),
          findsNothing,
        );
      }
      Navigator.of(tester.element(sheet)).pop();
      await tester.pumpAndSettle();
      expect(prefs.recentRooms, hasLength(2));
      expect(find.byType(JoinPartyScreen), findsNothing);
    },
  );

  testWidgets(
    'Home has one create action and keeps its scroll position across rapid tabs',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = phone;
      addTearDown(tester.view.reset);
      final prefs = await testRecentRooms({
        'ABCDEFGH': 'Matinee',
        'K7Q2MXAB': 'Later',
      });
      await tester.pumpWidget(
        app(
          prefs,
          SignedInShell(
            api: fakeApi({
              'GET /api/friends': {'code': 'FRIEND'},
            }),
            userName: 'Sam',
            isGuest: true,
            onProfile: () {},
            onLinkGoogle: () async {},
          ),
        ),
      );
      expect(find.text('New party'), findsNothing);
      expect(find.text('Start party'), findsOneWidget);
      final before = tester.getTopLeft(find.text('Matinee')).dy;
      await tester.drag(find.byType(ListView).first, const Offset(0, -200));
      await tester.pumpAndSettle();
      final offset = tester.getTopLeft(find.text('Matinee')).dy;
      expect(offset, lessThan(before));
      await tester.tap(find.text('Manage'));
      await tester.pump();
      expect(find.byType(AppsScreen), findsOneWidget);
      await tester.tap(find.text('Home'));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('Matinee')).dy, offset);
    },
  );
}
