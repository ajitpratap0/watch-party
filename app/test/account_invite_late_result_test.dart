import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/party/account_room_guard.dart';
import 'package:watch_party/party/create_party_screen.dart';

import 'support/harness.dart';

void main() {
  for (final transition in ['refresh', 'signout', 'A-B-A']) {
    for (final succeeds in [true, false]) {
      testWidgets(
        'held invite succeeds=$succeeds after $transition preserves cover',
        (tester) async {
          final prefs = await testPrefs();
          await prefs.bindAccount('account-a');
          final generation = prefs.accountGeneration;
          final response = Completer<http.Response>();
          var sends = 0;
          final api = ApiClient(
            base: Uri.parse('http://fixture'),
            token: () async => 'synthetic',
            httpClient: MockClient((request) async {
              if (request.method == 'POST') {
                sends++;
                return response.future;
              }
              return http.Response(
                jsonEncode({
                  'code': 'AAAAAAA',
                  'friends': [
                    {'id': 'friend-a', 'name': 'Private A friend'},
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
              prefs,
              Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () => showModalBottomSheet<void>(
                      context: context,
                      isScrollControlled: true,
                      builder: (_) => AccountRoomGuard(
                        prefs: prefs,
                        generation: generation,
                        builder: (_, current) => InviteSheet(
                          code: 'ABCDEFGH',
                          api: api,
                          isCurrent: current,
                        ),
                      ),
                    ),
                    child: const Text('Open invite'),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Open invite'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Private A friend'));
          await tester.pump();
          await tester.tap(find.text('Send invite to 1 friend'));
          await tester.pump();
          expect(sends, 1);
          final sheetContext = tester.element(find.byType(InviteSheet));
          unawaited(
            showDialog<void>(
              context: sheetContext,
              builder: (_) => const AlertDialog(title: Text('Unrelated cover')),
            ),
          );
          await tester.pumpAndSettle();
          if (transition == 'signout') {
            await prefs.bindAccount(null);
          } else if (transition == 'A-B-A') {
            await prefs.bindAccount('account-b');
            await prefs.bindAccount('account-a');
          } else {
            await prefs.bindAccount('account-a');
          }
          await tester.pumpAndSettle();
          response.complete(
            succeeds
                ? http.Response('{"invited":1}', 200)
                : http.Response('{"error":"push_unavailable"}', 503),
          );
          await tester.pumpAndSettle();
          expect(find.text('Unrelated cover'), findsOneWidget);
          expect(sends, 1);
          Navigator.of(tester.element(find.text('Unrelated cover'))).pop();
          await tester.pumpAndSettle();
          if (transition == 'refresh') {
            expect(find.text('Private A friend'), findsOneWidget);
            expect(
              find.text(
                succeeds ? 'Invite requested. Delivery isn’t confirmed.' : 'Notifications are unavailable. Share the room link or code.',
              ),
              findsOneWidget,
            );
            expect(
              tester
                  .widget<CheckboxListTile>(find.byType(CheckboxListTile))
                  .value,
              !succeeds,
            );
          } else {
            expect(find.text('Private A friend'), findsNothing);
            expect(find.text('ABCDEFGH'), findsNothing);
            expect(
              find.text('Your account changed. Reopen the room to continue.'),
              findsOneWidget,
            );
            expect(
              find.textContaining('Delivery isn’t confirmed'),
              findsNothing,
            );
            expect(
              find.textContaining('Notifications are unavailable'),
              findsNothing,
            );
          }
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
        },
      );
    }
  }
}
