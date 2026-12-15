import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/party/create_party_screen.dart';

import 'support/harness.dart';

void main() {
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
