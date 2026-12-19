import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/party/invite_friends.dart';

import 'support/harness.dart';

void main() {
  testWidgets('rapid invite taps send once and allow retry after failure', (
    tester,
  ) async {
    final pending = Completer<http.Response>();
    var sends = 0;
    final api = ApiClient(
      base: Uri.parse('http://test'),
      token: () async => 'test',
      httpClient: MockClient((request) async {
        if (request.method == 'POST') {
          sends++;
          if (sends == 1) return pending.future;
          return http.Response('{"invited":1}', 200);
        }
        return http.Response(
          jsonEncode({
            'code': 'ABCDEFG',
            'friends': [
              {'id': 'friend', 'name': 'Friend'},
            ],
            'incoming': [],
            'outgoing': [],
          }),
          200,
        );
      }),
    );
    await tester.pumpWidget(
      app(
        await testPrefs(),
        Scaffold(
          body: InviteFriendsPanel(api: api, code: 'ABCDEFGH'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Friend'));
    await tester.pump();
    await tester.tap(find.text('Send invite to 1 friend'));
    await tester.tap(find.text('Send invite to 1 friend'));
    pending.complete(http.Response('{"error":"rate_limited"}', 429));
    await tester.pumpAndSettle();
    expect(sends, 1);
    expect(find.textContaining('a lot of invites'), findsOneWidget);
    await tester.tap(find.text('Send invite to 1 friend'));
    await tester.pumpAndSettle();
    expect(sends, 2);
    expect(
      find.text('Invite requested. Delivery isn’t confirmed.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
