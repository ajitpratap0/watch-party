import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/auth/auth_service.dart';
import 'package:watch_party/profile/profile_screen.dart';

import 'support/harness.dart';

class _User implements User {
  _User(this.uid);
  @override
  final String uid;
  @override
  String get displayName => uid;
  @override
  bool get isAnonymous => false;
  @override
  String get email => '$uid@example.test';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Firebase extends Fake implements FirebaseAuth {
  _Firebase({required this.fails});
  final bool fails;
  @override
  User? currentUser = _User('alice');
  @override
  Stream<User?> userChanges() => const Stream.empty();
  @override
  Future<void> signOut() async {
    if (fails) throw StateError('private failure detail');
    currentUser = null;
  }
}

void main() {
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
          await tester.scrollUntilVisible(
            find.text('Something went wrong. Please try again.'),
            -300,
          );
          expect(
            find.text('Something went wrong. Please try again.'),
            findsOneWidget,
          );
          expect(find.textContaining('private failure detail'), findsNothing);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }
}
