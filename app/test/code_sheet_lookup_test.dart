import 'dart:async';
import 'dart:convert';

import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/party/join_party_screen.dart';
import 'package:watch_party/party/room_flow.dart';
import 'package:watch_party/ui/glass.dart';

import 'support/harness.dart';

http.Response _party(String code) => http.Response(
  jsonEncode({'id': code, 'title': code, 'hostUserId': 'host'}),
  200,
);

void main() {
  // A pending lookup animates its progress indicator. Advance transitions
  // without waiting for that animation to stop or the request to time out.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
  }

  Future<NavigatorState> mount(
    WidgetTester tester,
    Future<http.Response> Function(http.Request) respond, {
    bool enterCode = true,
  }) async {
    final api = ApiClient(
      base: Uri.parse('http://test'),
      token: () async => 'test',
      httpClient: MockClient(
        (request) => request.url.path == '/api/voice'
            ? Future.value(http.Response('{"enabled":false}', 200))
            : respond(request),
      ),
    );
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      app(
        await testPrefs(),
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => RoomFlow.askForCode(context, api),
              child: const Text('Enter code'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Enter code'));
    await settle(tester);
    if (enterCode) await tester.enterText(find.byType(TextField), 'ABCDEFGH');
    return Navigator.of(tester.element(find.byType(TextField)));
  }

  Future<void> submit(WidgetTester tester) async {
    await tester.tap(find.text('Preview room'));
    await tester.pump();
  }

  Future<void> cover(WidgetTester tester, NavigatorState navigator) async {
    unawaited(
      navigator.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Another page')),
        ),
      ),
    );
    await settle(tester);
  }

  void expectIdle(WidgetTester tester, {String code = 'ABCDEFGH'}) {
    expect(find.byType(JoinPartyScreen), findsNothing);
    expect(find.textContaining('No room with that code'), findsNothing);
    expect(find.textContaining('Couldn’t reach Yapcorn'), findsNothing);
    expect(tester.widget<PrimaryPill>(find.byType(PrimaryPill)).busy, isFalse);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      code,
    );
    expect(tester.takeException(), isNull);
  }

  testWidgets('a queued Close does not pop a route covering the code sheet', (
    tester,
  ) async {
    final navigator = await mount(tester, (_) async => _party('ABCDEFGH'));
    final close = tester
        .widget<IconButton>(
          find.widgetWithIcon(IconButton, Icons.close_rounded),
        )
        .onPressed!;
    final covered = cover(tester, navigator);
    close();
    await covered;
    expect(find.text('Another page'), findsOneWidget);
    expect(tester.takeException(), isNull);
    navigator.pop();
    await settle(tester);
    expectIdle(tester);
  });

  testWidgets('a close action cancels lookup with the keyboard open', (
    tester,
  ) async {
    tester.view.physicalSize = phone;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final response = Completer<http.Response>();
    await mount(tester, (_) => response.future);
    tester.view.viewInsets = const FakeViewPadding(bottom: 330);
    await tester.pumpAndSettle();
    expect(find.text('Preview room').hitTestable(), findsOneWidget);
    await submit(tester);
    final close = find.byTooltip('Close');
    expect(close.hitTestable(), findsOneWidget);
    await tester.tap(close);
    await settle(tester);
    response.complete(_party('ABCDEFGH'));
    await settle(tester);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byType(JoinPartyScreen), findsNothing);
    expect(find.text('Enter code'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'the empty code field shows its whole label at double text size',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await mount(tester, (_) async => _party('ABCDEFGH'), enterCode: false);
      final label = find.text('Code or invite');
      await tester.ensureVisible(label);
      await tester.pumpAndSettle();
      expect(
        tester.renderObject<RenderParagraph>(label).didExceedMaxLines,
        isFalse,
      );
      final fieldBounds = tester.getRect(find.byType(TextField));
      expect(
        tester.getTopLeft(label).dy,
        greaterThanOrEqualTo(0),
        reason: 'The label sits in full above its field',
      );
      expect(
        tester.getBottomRight(label).dy,
        lessThanOrEqualTo(fieldBounds.top),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a successful code lookup opens once despite duplicate submits', (
    tester,
  ) async {
    final response = Completer<http.Response>();
    var requests = 0;
    await mount(tester, (_) {
      requests++;
      return response.future;
    });
    await submit(tester);
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pump();
    expect(requests, 1);
    response.complete(_party('ABCDEFGH'));
    await settle(tester);
    expect(find.byType(JoinPartyScreen, skipOffstage: false), findsOneWidget);
    expect(find.text('Join with code'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final outcome in ['success', 'missing', 'network failure']) {
    void complete(Completer<http.Response> response) {
      if (outcome == 'network failure') {
        response.completeError(StateError('offline'));
      } else {
        response.complete(
          outcome == 'missing'
              ? http.Response('missing', 404)
              : _party('ABCDEFGH'),
        );
      }
    }

    for (final revert in [false, true]) {
      final selection = revert ? 'ABCDEFGH' : 'K7Q2MXAB';
      final change = revert ? 'editing and reverting' : 'editing';

      Future<void> edit(WidgetTester tester) async {
        await tester.enterText(find.byType(TextField), 'K7Q2MXAB');
        if (revert) {
          await tester.enterText(find.byType(TextField), 'ABCDEFGH');
        }
        await tester.pump();
      }

      testWidgets('$change discards the previous code $outcome', (
        tester,
      ) async {
        final old = Completer<http.Response>();
        var requests = 0;
        await mount(tester, (_) async {
          requests++;
          return requests == 1 ? old.future : _party(selection);
        });
        await submit(tester);
        await edit(tester);
        complete(old);
        await settle(tester);
        expectIdle(tester, code: selection);
        await submit(tester);
        await settle(tester);
        expect(requests, 2);
        expect(
          tester.widget<JoinPartyScreen>(find.byType(JoinPartyScreen)).party.id,
          selection,
        );
        expect(tester.takeException(), isNull);
      });

      testWidgets('$change allows retry before the old code $outcome', (
        tester,
      ) async {
        final old = Completer<http.Response>();
        final fresh = Completer<http.Response>();
        var requests = 0;
        await mount(tester, (_) {
          requests++;
          return requests == 1 ? old.future : fresh.future;
        });
        await submit(tester);
        await edit(tester);
        expect(
          tester.widget<PrimaryPill>(find.byType(PrimaryPill)).busy,
          isFalse,
        );
        await submit(tester);
        expect(requests, 2);
        complete(old);
        await settle(tester);
        expect(find.byType(JoinPartyScreen), findsNothing);
        expect(find.textContaining('No room with that code'), findsNothing);
        expect(find.textContaining('Couldn’t reach Yapcorn'), findsNothing);
        expect(
          tester.widget<PrimaryPill>(find.byType(PrimaryPill)).busy,
          isTrue,
        );
        fresh.complete(_party(selection));
        await settle(tester);
        expect(
          tester.widget<JoinPartyScreen>(find.byType(JoinPartyScreen)).party.id,
          selection,
        );
        expect(
          find.byType(JoinPartyScreen, skipOffstage: false),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      });
    }

    if (outcome != 'success') {
      testWidgets('editing clears a displayed code $outcome', (tester) async {
        final response = Completer<http.Response>();
        await mount(tester, (_) => response.future);
        await submit(tester);
        complete(response);
        await settle(tester);
        expect(
          find.textContaining(
            outcome == 'missing'
                ? 'No room with that code'
                : 'Couldn’t reach Yapcorn',
          ),
          findsOneWidget,
        );
        await tester.enterText(find.byType(TextField), 'K7Q2MXAB');
        await tester.pump();
        expectIdle(tester, code: 'K7Q2MXAB');
      });
    }

    testWidgets(
      'cover-return discards a pending code $outcome and allows retry',
      (tester) async {
        final response = Completer<http.Response>();
        var requests = 0;
        final navigator = await mount(tester, (_) async {
          requests++;
          return requests == 1 ? response.future : _party('ABCDEFGH');
        });
        await submit(tester);
        await cover(tester, navigator);
        navigator.pop();
        await settle(tester);
        complete(response);
        await settle(tester);
        expectIdle(tester);
        await submit(tester);
        await settle(tester);
        expect(requests, 2);
        expect(find.byType(JoinPartyScreen), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('a code $outcome completing while covered stays cancelled', (
      tester,
    ) async {
      final response = Completer<http.Response>();
      final navigator = await mount(tester, (_) => response.future);
      await submit(tester);
      await cover(tester, navigator);
      complete(response);
      await settle(tester);
      expect(find.text('Another page'), findsOneWidget);
      expect(find.byType(JoinPartyScreen, skipOffstage: false), findsNothing);
      navigator.pop();
      await settle(tester);
      expectIdle(tester);
    });

    testWidgets('a fresh retry survives the cancelled code $outcome', (
      tester,
    ) async {
      final old = Completer<http.Response>();
      final fresh = Completer<http.Response>();
      var requests = 0;
      final navigator = await mount(tester, (_) {
        requests++;
        return requests == 1 ? old.future : fresh.future;
      });
      await submit(tester);
      await cover(tester, navigator);
      navigator.pop();
      await settle(tester);
      await tester.enterText(find.byType(TextField), 'K7Q2MXAB');
      await submit(tester);
      expect(requests, 2);
      complete(old);
      await settle(tester);
      expect(find.byType(JoinPartyScreen), findsNothing);
      expect(find.textContaining('No room with that code'), findsNothing);
      expect(find.textContaining('Couldn’t reach Yapcorn'), findsNothing);
      expect(tester.widget<PrimaryPill>(find.byType(PrimaryPill)).busy, isTrue);
      fresh.complete(_party('K7Q2MXAB'));
      await settle(tester);
      expect(
        tester.widget<JoinPartyScreen>(find.byType(JoinPartyScreen)).party.id,
        'K7Q2MXAB',
      );
      expect(find.byType(JoinPartyScreen, skipOffstage: false), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('dismissing the sheet discards a pending code $outcome', (
      tester,
    ) async {
      final response = Completer<http.Response>();
      final navigator = await mount(tester, (_) => response.future);
      await submit(tester);
      navigator.pop();
      await settle(tester);
      complete(response);
      await settle(tester);
      expect(find.byType(JoinPartyScreen), findsNothing);
      expect(find.text('Enter code'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
