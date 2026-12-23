import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/auth/auth_service.dart';
import 'package:watch_party/shell/app_shell.dart';
import 'package:watch_party/links/invite_links.dart';
import 'package:watch_party/party/join_party_screen.dart';

import 'support/harness.dart';

class _Firebase implements FirebaseAuth {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _User implements User {
  _User(this.uid);
  @override
  final String uid;
  @override
  String get displayName => uid;
  @override
  bool get isAnonymous => false;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Auth extends AuthService {
  _Auth() : super(auth: _Firebase());
  User? current = _User('alice');
  final incoming = StreamController<User?>.broadcast();
  @override
  User? get user => current;
  @override
  Stream<User?> get userChanges => incoming.stream;
  void change(String? id) {
    current = id == null ? null : _User(id);
    incoming.add(current);
  }
}

void main() {
  for (final withLinks in [false, true]) {
    testWidgets(
      'same uid update preserves loaded friends withLinks=$withLinks',
      (tester) async {
        final auth = _Auth();
        var loads = 0;
        final links = InviteLinks(const Stream.empty());
        final api = ApiClient(
          base: Uri.parse('http://test'),
          token: () async => 'alice',
          httpClient: MockClient((r) async {
            if (r.url.path == '/api/friends') {
              loads++;
              return http.Response(
                jsonEncode({
                  'code': 'AAAAAAA',
                  'friends': [
                    {'id': 'friend', 'name': 'KeptFriend'},
                  ],
                  'incoming': [],
                  'outgoing': [],
                }),
                200,
              );
            }
            return http.Response('{}', 404);
          }),
        );
        await tester.pumpWidget(
          app(
            await testPrefs(),
            AppShell(
              auth: auth,
              api: api,
              inviteLinks: withLinks ? links : null,
            ),
          ),
        );
        await tester.pump();
        await tester.tap(find.text('Friends').last);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('KeptFriend'), findsOneWidget);
        expect(loads, 1);
        auth.change('alice');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('KeptFriend'), findsOneWidget);
        expect(loads, 1);
        await tester.pumpWidget(const SizedBox.shrink());
        links.dispose();
        await auth.incoming.close();
      },
    );
  }
  for (final signedOut in [false, true]) {
    testWidgets(
      'pending party preview after account switch signedOut=$signedOut',
      (tester) async {
        final auth = _Auth();
        final delayed = Completer<http.Response>();
        final requested = Completer<void>();
        final links = InviteLinks(const Stream.empty());
        final api = ApiClient(
          base: Uri.parse('http://test'),
          token: () async => auth.user?.uid,
          httpClient: MockClient((r) async {
            if (r.url.path == '/api/parties/ABCDEFGH') {
              requested.complete();
              return delayed.future;
            }
            return http.Response('{}', 404);
          }),
        );
        await tester.pumpWidget(
          app(
            await testPrefs(),
            AppShell(auth: auth, api: api, inviteLinks: links),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        links.open('ABCDEFGH');
        await tester.pump();
        await tester.pump();
        expect(requested.isCompleted, isTrue);
        if (signedOut) {
          auth.change(null);
          await tester.pump(const Duration(milliseconds: 300));
        }
        auth.change('bob');
        await tester.pump(const Duration(milliseconds: 300));
        delayed.complete(
          http.Response(
            jsonEncode({
              'id': 'ABCDEFGH',
              'title': 'AlicePreview',
              'hostUserId': 'alice',
            }),
            200,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(
          find.byType(JoinPartyScreen),
          findsNothing,
          reason: 'An Alice request must not open a preview for Bob',
        );
        await tester.pumpWidget(const SizedBox.shrink());
        links.dispose();
        await auth.incoming.close();
      },
    );
  }
  for (final signedOut in [false, true]) {
    testWidgets(
      'pending friends response after account switch signedOut=$signedOut',
      (tester) async {
        final auth = _Auth();
        final delayed = Completer<http.Response>();
        var calls = 0;
        final api = ApiClient(
          base: Uri.parse('http://test'),
          token: () async => auth.user?.uid,
          httpClient: MockClient((r) async {
            if (r.url.path == '/api/friends') {
              calls++;
              if (calls == 1) return delayed.future;
              return http.Response(
                jsonEncode({
                  'code': 'BBBBBBB',
                  'friends': [],
                  'incoming': [],
                  'outgoing': [],
                }),
                200,
              );
            }
            return http.Response('{}', 404);
          }),
        );
        final prefs = await testPrefs();
        await tester.pumpWidget(app(prefs, AppShell(auth: auth, api: api)));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text('Friends').last);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(calls, 1);
        if (signedOut) {
          auth.change(null);
          await tester.pump(const Duration(milliseconds: 300));
        }
        auth.change('bob');
        await tester.pump(const Duration(milliseconds: 300));
        delayed.complete(
          http.Response(
            jsonEncode({
              'code': 'AAAAAAA',
              'friends': [
                {'id': 'alice-friend', 'name': 'AliceOnlyFriend'},
              ],
              'incoming': [],
              'outgoing': [],
            }),
            200,
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text('Friends').last);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(calls, 2);
        expect(
          find.text('AliceOnlyFriend'),
          findsNothing,
          reason: 'Old account data must not appear for Bob',
        );
        expect(find.text('BBBBBBB'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        await auth.incoming.close();
      },
    );
  }
}
