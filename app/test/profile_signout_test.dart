import 'dart:ui' show SemanticsAction, Tristate;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/auth/auth_service.dart';
import 'package:watch_party/profile/profile_screen.dart';

import 'support/harness.dart';

class _User implements User {
  _User(this.uid, {this.isAnonymous = false});
  @override
  final String uid;
  @override
  String get displayName => uid;
  @override
  final bool isAnonymous;
  @override
  String get email => '$uid@example.test';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Firebase extends Fake implements FirebaseAuth {
  _Firebase({required this.fails, bool guest = false})
    : currentUser = _User('alice', isAnonymous: guest);
  final bool fails;
  @override
  User? currentUser;
  @override
  Stream<User?> userChanges() => const Stream.empty();
  @override
  Future<void> signOut() async {
    if (fails) throw StateError('private failure detail');
    currentUser = null;
  }
}

class _NameAuth extends AuthService {
  _NameAuth() : super(auth: _Firebase(fails: false));
  final updates = <String>[];

  @override
  Future<void> updateName(String name) async => updates.add(name);
}

void main() {
  for (final (first, stale) in [
    ('Cancel', 'Done'),
    ('Save', 'Cancel'),
    ('Done', 'Save'),
  ]) {
    testWidgets('name editor ignores late $stale after $first', (tester) async {
      final auth = _NameAuth();
      final api = fakeApi({'PUT /api/me': {}});
      await tester.pumpWidget(
        app(await testPrefs(), const Scaffold(body: Text('Home'))),
      );
      Navigator.of(tester.element(find.text('Home'))).push(
        MaterialPageRoute<void>(
          builder: (_) => ProfileScreen(auth: auth, api: api),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      await tester.enterText(field, '  New name  ');
      final submit = tester.widget<TextField>(field).onSubmitted!;
      final actions = <String, VoidCallback>{
        'Save': tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'))
            .onPressed!,
        'Cancel': tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Cancel'))
            .onPressed!,
        'Done': () => submit('  New name  '),
      };
      actions[first]!();
      // The dialog is still mounted while the route animates out.
      actions[stale]!();
      await tester.pumpAndSettle();
      expect(find.byType(ProfileScreen), findsOneWidget);
      expect(field, findsNothing);
      // The same callback can also arrive after its controller was disposed.
      actions[stale]!();
      await tester.pumpAndSettle();
      expect(find.byType(ProfileScreen), findsOneWidget);
      expect(auth.updates, first == 'Cancel' ? isEmpty : ['New name']);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('landscape keyboard leaves the name input visible', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(650, 320);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final auth = AuthService(auth: _Firebase(fails: false));
    await tester.pumpWidget(
      app(await testPrefs(), ProfileScreen(auth: auth, api: fakeApi())),
    );
    await tester.scrollUntilVisible(find.text('Edit'), 150);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 170);
    await tester.pumpAndSettle();
    expect(find.byType(EditableText).hitTestable(), findsOneWidget);
    await tester.ensureVisible(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Save').hitTestable(), findsOneWidget);
  });

  testWidgets('name editing remains usable above a large keyboard', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(supportsAnnounce: false);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final auth = AuthService(auth: _Firebase(fails: false));
    await tester.pumpWidget(
      app(await testPrefs(), ProfileScreen(auth: auth, api: fakeApi())),
    );
    await tester.ensureVisible(find.text('Edit'));
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    await tester.enterText(field, '   ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    final warning = find.text('Enter a name');
    expect(warning, findsOneWidget);
    await tester.ensureVisible(warning);
    await tester.pumpAndSettle();
    expect(
      tester
          .getSemantics(warning)
          .getSemanticsData()
          .flagsCollection
          .isLiveRegion,
      isTrue,
    );
    await tester.ensureVisible(field);
    await tester.pumpAndSettle();
    expect(field.hitTestable(), findsOneWidget);
    await tester.enterText(field, 'Updated name');
    await tester.pump();
    expect(warning, findsNothing);
    await tester.ensureVisible(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    await tester.scrollUntilVisible(find.text('alice'), -200);
    expect(find.text('alice'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mute preference has a named switch and a full row target', (
    tester,
  ) async {
    final prefs = await testPrefs();
    await tester.pumpWidget(
      app(
        prefs,
        ProfileScreen(
          auth: AuthService(auth: _Firebase(fails: false)),
          api: fakeApi(),
        ),
      ),
    );
    final title = find.text('Join rooms muted');
    await tester.ensureVisible(title);
    await tester.pumpAndSettle();
    final toggle = tester.getSemantics(title).getSemanticsData();
    expect(toggle.label, contains('Join rooms muted'));
    expect(toggle.hasAction(SemanticsAction.tap), isTrue);
    expect(toggle.flagsCollection.isToggled, Tristate.isFalse);
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(prefs.joinMuted, isTrue);
    expect(
      tester.getSemantics(title).getSemanticsData().flagsCollection.isToggled,
      Tristate.isTrue,
    );
  });

  testWidgets('a guest is asked before signing out', (tester) async {
    final auth = AuthService(auth: _Firebase(fails: false, guest: true));
    await tester.pumpWidget(
      app(await testPrefs(), ProfileScreen(auth: auth, api: fakeApi())),
    );
    Future<void> ask() async {
      await tester.scrollUntilVisible(find.text('Sign out'), 300);
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();
      expect(find.text('Sign out of this guest account?'), findsOneWidget);
    }

    await ask();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(auth.user, isNotNull);
    await ask();
    await tester.tap(find.widgetWithText(FilledButton, 'Sign out'));
    await tester.pumpAndSettle();
    expect(auth.user, isNull);
  });

  for (final fails in [false, true]) {
    testWidgets(
      'profile sign-out ${fails ? 'failure recovers history' : 'success stays signed out'}',
      (tester) async {
        final prefs = await testPrefs();
        await prefs.bindAccount('alice');
        await prefs.rememberRoom('OLDROOM', 'Old room');
        final generation = prefs.accountGeneration;
        final firebase = _Firebase(fails: fails);
        final auth = AuthService(auth: firebase);
        auth.beforeSignOut = () => prefs.bindAccount(null);
        await tester.pumpWidget(
          app(
            prefs,
            Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ProfileScreen(auth: auth, api: fakeApi()),
                    ),
                  ),
                  child: const Text('Profile'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Profile'));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.text('Sign out'), 300);
        await tester.tap(find.text('Sign out'));
        await tester.pumpAndSettle();
        expect(prefs.recentRooms, isEmpty);
        expect(prefs.accountGeneration, greaterThan(generation));
        expect(prefs.pendingCreation.account, fails ? 'alice' : null);
        await prefs.rememberRoom('NEWROOM', 'New room');
        expect(
          prefs.recentRooms.map((room) => room.code),
          fails ? ['NEWROOM'] : isEmpty,
        );
        expect(
          find.byType(ProfileScreen),
          fails ? findsOneWidget : findsNothing,
        );
        if (fails) {
          final error = find.text('Something went wrong. Please try again.');
          expect(error.hitTestable(), findsOneWidget);
          expect(
            tester.getSemantics(error).flagsCollection.isLiveRegion,
            isTrue,
          );
          expect(find.textContaining('private failure detail'), findsNothing);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }
}
