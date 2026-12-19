import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/party/create_party_screen.dart';
import 'package:watch_party/prefs/app_prefs.dart';
import 'package:watch_party/ui/glass.dart';

import 'support/harness.dart';

void main() {
  testWidgets(
    'reopen restores unconfirmed service and modes without sending, and can start fresh',
    (tester) async {
      tester.view.physicalSize = phone * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final requests = <http.Request>[];
      final api = ApiClient(
        token: () async => 'token',
        base: Uri.parse('https://rooms.example'),
        httpClient: MockClient((request) async {
          requests.add(request);
          return http.Response('{}', 503);
        }),
      );
      final original = await testPrefs();
      await original.pendingCreation.bindAccount('alice');
      final key = await original.pendingCreation.begin(api.base, (
        'Film night',
        'netflix',
        false,
        false,
      ));
      final prefs = await AppPrefs.load();
      await prefs.pendingCreation.bindAccount('alice');
      await tester.pumpWidget(app(prefs, CreatePartyScreen(api: api)));
      await tester.pumpAndSettle();
      expect(requests, isEmpty);
      expect(find.byType(InviteSheet), findsNothing);
      expect(
        find.text('Unconfirmed room settings restored. Retry to confirm.'),
        findsOneWidget,
      );
      final name = find.byWidgetPredicate(
        (w) => w is GlassField && w.hint == 'Room name',
      );
      await tester.scrollUntilVisible(
        name,
        150,
        scrollable: find.byType(Scrollable).first,
      );
      expect(tester.widget<GlassField>(name).controller.text, 'Film night');
      await tester.tap(find.text('Invite'));
      await tester.pumpAndSettle();
      expect(requests.single.headers['idempotency-key'], key);
      expect(jsonDecode(requests.single.body), {
        'title': 'Film night',
        'appId': 'netflix',
        'chatOn': false,
        'voiceOn': false,
      });
      await tester.tap(find.text('Start fresh'));
      await tester.pumpAndSettle();
      expect(
        find.text('Unconfirmed room settings restored. Retry to confirm.'),
        findsNothing,
      );
      expect(requests, hasLength(1));
      expect(prefs.pendingCreation.restore(api.base), isNull);
      // An unrelated preferences rebuild must not restore over this form again.
      await prefs.pendingCreation.begin(api.base, (
        'Other room',
        'prime',
        true,
        true,
      ));
      await prefs.setJoinMuted(true);
      await tester.pump();
      expect(tester.widget<GlassField>(name).controller.text, 'Film night');
      expect(find.text('Start fresh'), findsNothing);
      await tester.tap(find.text('Invite'));
      await tester.pumpAndSettle();
      expect(requests, hasLength(2));
      expect(requests.last.headers['idempotency-key'], isNot(key));
      expect(requests.last.body, requests.first.body);
    },
  );

  for (final mismatch in ['account', 'origin']) {
    testWidgets('a different $mismatch does not restore another pending room', (
      tester,
    ) async {
      tester.view.physicalSize = phone * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final prefs = await testPrefs();
      await prefs.pendingCreation.bindAccount('alice');
      await prefs.pendingCreation.begin(Uri.parse('https://rooms.example'), (
        'Film night',
        'netflix',
        false,
        false,
      ));
      if (mismatch == 'account') await prefs.pendingCreation.bindAccount('bob');
      final api = ApiClient(
        token: () async => 'token',
        base: Uri.parse(
          mismatch == 'origin'
              ? 'https://other.example'
              : 'https://rooms.example',
        ),
      );
      await tester.pumpWidget(app(prefs, CreatePartyScreen(api: api)));
      expect(find.text('Start fresh'), findsNothing);
      final name = find.byWidgetPredicate(
        (w) => w is GlassField && w.hint == 'Room name',
      );
      await tester.scrollUntilVisible(
        name,
        150,
        scrollable: find.byType(Scrollable).first,
      );
      expect(tester.widget<GlassField>(name).controller.text, 'Watch party');
    });
  }
}
