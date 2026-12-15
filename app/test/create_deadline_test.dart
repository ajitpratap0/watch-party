import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/party/create_party_screen.dart';

import 'support/harness.dart';

void main() {
  testWidgets('manual retry preserves intent after a lost response', (
    tester,
  ) async {
    tester.view.physicalSize = phone * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final requests = <http.Request>[];
    final lost = Completer<http.Response>();
    final api = ApiClient(
      token: () async => 'token',
      requestTimeout: const Duration(seconds: 2),
      httpClient: MockClient((request) async {
        if (request.url.path != '/api/parties') {
          return http.Response('{}', 404);
        }
        requests.add(request);
        if (requests.length == 1) return lost.future;
        return http.Response(
          '{"id":"ABCDEFGH","title":"Test","hostUserId":"me"}',
          201,
        );
      }),
    );
    await tester.pumpWidget(
      app(await testPrefs(), CreatePartyScreen(api: api)),
    );
    await tester.tap(find.text('Invite'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(requests, hasLength(1));
    final key = requests.first.headers['idempotency-key'];
    expect(key, matches(RegExp(r'^[A-Za-z0-9_-]{22,}$')));
    await tester.tap(find.text('Invite'));
    await tester.pumpAndSettle();
    expect(requests, hasLength(2));
    expect(requests.last.headers['idempotency-key'], key);
    expect(requests.last.body, requests.first.body);
    expect(find.byType(InviteSheet), findsOneWidget);
    lost.complete(
      http.Response('{"id":"ABCDEFGH","title":"Test","hostUserId":"me"}', 201),
    );
    await tester.pump();
    expect(requests, hasLength(2));
  });

  testWidgets('changed settings and a new screen create independent intents', (
    tester,
  ) async {
    tester.view.physicalSize = phone * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final keys = <String?>[];
    final api = ApiClient(
      token: () async => 'token',
      httpClient: MockClient((request) async {
        keys.add(request.headers['idempotency-key']);
        return http.Response('{"error":"unavailable"}', 503);
      }),
    );
    final prefs = await testPrefs();
    await tester.pumpWidget(app(prefs, CreatePartyScreen(api: api)));
    await tester.tap(find.text('Invite'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Netflix'));
    await tester.pump();
    await tester.tap(find.text('Invite'));
    await tester.pumpAndSettle();
    expect(keys[0], isNotNull);
    expect(keys[1], isNot(keys[0]));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(app(prefs, CreatePartyScreen(api: api)));
    await tester.tap(find.text('Invite'));
    await tester.pumpAndSettle();
    expect(keys[2], isNot(keys[0]));
    expect(keys[2], isNot(keys[1]));
  });

  testWidgets(
    'an expired creation request warns about a duplicate and leaves retry to the host',
    (tester) async {
      tester.view.physicalSize = phone * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final response = Completer<http.Response>();
      var requests = 0;
      final api = ApiClient(
        token: () async => 'test-token',
        base: Uri.parse('https://example.invalid'),
        requestTimeout: const Duration(seconds: 2),
        httpClient: MockClient((request) async {
          requests++;
          return response.future;
        }),
      );
      await tester.pumpWidget(
        app(await testPrefs(), CreatePartyScreen(api: api)),
      );
      await tester.tap(find.text('Invite'));
      await tester.pump();
      expect(requests, 1);
      await tester.pump(const Duration(seconds: 3));
      expect(find.textContaining('Retry here').hitTestable(), findsOneWidget);
      expect(find.textContaining('another room').hitTestable(), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      response.complete(
        http.Response(
          '{"id":"ABCDEFGH","title":"Test","hostUserId":"me"}',
          201,
        ),
      );
      await tester.pump(const Duration(seconds: 5));
      expect(requests, 1);
      expect(find.byType(InviteSheet), findsNothing);
      expect(find.textContaining('another room').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
