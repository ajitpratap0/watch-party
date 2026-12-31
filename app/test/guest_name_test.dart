import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/auth/auth_service.dart';
import 'package:watch_party/profile/profile_screen.dart';
import 'package:watch_party/shell/app_shell.dart';

import 'support/harness.dart';

class _Guest extends Fake implements User {
  _Guest(this.firebase);
  final _Firebase firebase;
  @override
  String get uid => 'guest';
  @override
  String? displayName;
  @override
  String? get email => null;
  @override
  bool get isAnonymous => true;
  @override
  Future<void> updateDisplayName(String? name) async {
    firebase.attempts++;
    if (firebase.failures-- > 0) {
      throw FirebaseAuthException(code: 'network-request-failed');
    }
    displayName = name;
    firebase.changes.add(this);
  }
}

class _Credential extends Fake implements UserCredential {
  _Credential(this.user);
  @override
  final User user;
}

class _Firebase extends Fake implements FirebaseAuth {
  _Firebase(this.failures);
  int failures;
  int attempts = 0;
  final changes = StreamController<User?>.broadcast(sync: true);
  @override
  User? currentUser;
  @override
  Stream<User?> userChanges() => changes.stream;
  @override
  Stream<User?> authStateChanges() => changes.stream;
  @override
  Future<UserCredential> signInAnonymously() async {
    final user = _Guest(this);
    currentUser = user;
    changes.add(user);
    return _Credential(user);
  }
}

void main() {
  const notice = 'Friends see you as Guest';

  Future<List<String>> signIn(
    WidgetTester tester,
    _Firebase firebase, {
    int serverFailures = 0,
  }) async {
    tester.view.physicalSize = const Size(1000, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final saved = <String>[];
    final api = ApiClient(
      base: Uri.parse('http://test'),
      token: () async => 'test',
      httpClient: MockClient((request) async {
        if (request.method != 'PUT') return http.Response('', 404);
        if (serverFailures-- > 0) return http.Response('', 503);
        saved.add(request.body);
        return http.Response('{}', 200);
      }),
    );
    await tester.pumpWidget(
      app(
        await testPrefs(),
        AppShell(
          auth: AuthService(auth: firebase),
          api: api,
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.enterText(find.byType(TextField), 'Asha');
    await tester.tap(find.text('Continue as guest'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(SignedInShell), findsOneWidget);
    return saved;
  }

  testWidgets('a guest keeps the typed name through failed saves', (
    tester,
  ) async {
    final firebase = _Firebase(2);
    final saved = await signIn(tester, firebase, serverFailures: 1);
    expect(find.text(notice), findsNothing, reason: 'Still being saved');
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 4));
    expect(firebase.currentUser!.displayName, 'Asha');
    expect(saved, isEmpty);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(saved, ['{"name":"Asha"}']);
    expect(find.text(notice), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a guest whose name was not saved is asked for it', (
    tester,
  ) async {
    final firebase = _Firebase(100);
    final saved = await signIn(tester, firebase);
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(firebase.attempts, 5);
    expect(saved, isEmpty);
    expect(find.text(notice), findsOneWidget);
    await tester.tap(find.text('Add your name'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(ProfileScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
