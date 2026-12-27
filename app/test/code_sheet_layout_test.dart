import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/friends/friends_screen.dart';
import 'package:watch_party/ui/glass.dart';

import 'support/harness.dart';
import 'support/screens.dart';

void main() {
  // The home screen has a repeating animation. Advance route transitions
  // without waiting for every scheduled frame to stop.
  Future<void> settleSheet(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  for (final (screen, open, action, feedback) in [
    ('home', 'Join with code', 'Preview room', 'Enter a room code first'),
    ('friends', 'Add friend', 'Send request', 'Enter a friend code first'),
  ]) {
    testWidgets(
      '$screen code entry stays reachable above a landscape keyboard',
      (tester) async {
        final view = tester.view;
        addTearDown(view.reset);
        view.devicePixelRatio = 2.75;
        view.physicalSize = const Size(2400, 1080);
        await tester.pumpWidget(await figmaScreens()[screen]!());
        await settleSheet(tester);
        final trigger = find.text(open).first;
        await tester.ensureVisible(trigger);
        await settleSheet(tester);
        await tester.tap(trigger);
        await settleSheet(tester);
        await tester.enterText(find.byType(TextField), '  ');
        view.viewInsets = const FakeViewPadding(bottom: 520);
        await settleSheet(tester);
        expect(tester.takeException(), isNull);
        await tester.testTextInput.receiveAction(TextInputAction.go);
        await settleSheet(tester);
        expect(tester.takeException(), isNull);
        expect(find.text(feedback), findsOneWidget);
        final submit = find.ancestor(
          of: find.text(action).last,
          matching: find.byType(PrimaryPill),
        );
        await tester.ensureVisible(submit);
        await settleSheet(tester);
        expect(submit.hitTestable(), findsOneWidget);
        expect(
          tester.getBottomRight(submit).dy,
          lessThanOrEqualTo((1080 - 520) / 2.75),
        );
      },
    );
  }

  testWidgets('friend keyboard submission sends once while pending', (
    tester,
  ) async {
    final response = Completer<http.Response>();
    var requests = 0;
    final api = ApiClient(
      base: Uri.parse('http://test'),
      token: () async => 'test',
      httpClient: MockClient((request) async {
        if (request.method == 'POST') {
          requests++;
          return response.future;
        }
        return http.Response(jsonEncode(sampleFriends()), 200);
      }),
    );
    await tester.pumpWidget(
      app(
        await testPrefs(),
        Scaffold(
          body: FriendsScreen(api: api, userName: 'Tester'),
        ),
      ),
    );
    await settleSheet(tester);
    await tester.tap(find.text('Add friend'));
    await settleSheet(tester);
    await tester.enterText(find.byType(TextField), 'ABCDEFGH');
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pump();
    await tester.showKeyboard(find.byType(TextField));
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pump();
    expect(requests, 1);
    response.complete(http.Response('{"error":"not_found"}', 404));
    await settleSheet(tester);
    await tester.pumpWidget(const SizedBox());
  });
}
