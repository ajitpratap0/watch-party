import 'dart:async';
import 'dart:convert';

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/home/home_screen.dart';
import 'package:watch_party/party/join_party_screen.dart';
import 'package:watch_party/shell/app_shell.dart';

import 'support/harness.dart';

class _Observer extends NavigatorObserver {
  int previews = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is JoinPartyRoute) previews++;
  }
}

http.Response _party(String code) => http.Response(
  jsonEncode({'id': code, 'title': code, 'hostUserId': 'host'}),
  200,
);

ApiClient _api(Future<http.Response> Function(http.Request) respond) =>
    ApiClient(
      base: Uri.parse('http://test'),
      token: () async => 'test',
      httpClient: MockClient(
        (request) => request.url.path == '/api/voice'
            ? Future.value(http.Response('{"enabled":false}', 200))
            : respond(request),
      ),
    );

void main() {
  testWidgets('Home shows and rejoins only the current account history', (
    tester,
  ) async {
    final prefs = await testRecentRooms({'ABCDEFGH': 'Account A room'});
    final paths = <String>[];
    final api = _api((request) async {
      paths.add(request.url.path);
      return _party('K7Q2MXAB');
    });
    await tester.pumpWidget(
      app(
        prefs,
        Scaffold(
          body: HomeScreen(
            api: api,
            userName: 'Tester',
            isGuest: false,
            onManageApps: () {},
          ),
        ),
      ),
    );
    expect(find.text('Account A room'), findsOneWidget);
    await prefs.bindAccount('account-b');
    // The old row is still painted until the next frame.
    await tester.tap(find.text('Account A room'));
    expect(paths, isEmpty);
    await tester.pumpAndSettle();
    expect(find.text('Account A room'), findsNothing);
    expect(find.text('Recent rooms'), findsNothing);
    expect(paths, isEmpty);

    await prefs.rememberRoom('K7Q2MXAB', 'Account B room');
    await tester.pumpAndSettle();
    expect(find.text('Account A room'), findsNothing);
    await tester.tap(find.text('Account B room'));
    await tester.pumpAndSettle();
    expect(paths, ['/api/parties/K7Q2MXAB']);
    expect(
      tester.widget<JoinPartyScreen>(find.byType(JoinPartyScreen)).party.id,
      'K7Q2MXAB',
    );
    expect(tester.takeException(), isNull);
  });

  for (final beforeFrame in [false, true]) {
    testWidgets(
      beforeFrame
          ? 'leaving Home cancels its pending selection before the next frame'
          : 'leaving and returning to Home cancels its pending selection',
      (tester) async {
        final response = Completer<http.Response>();
        var requests = 0;
        final api = _api((request) async {
          if (request.url.path == '/api/friends') {
            return http.Response('{"code":"TESTER"}', 200);
          }
          requests++;
          return requests == 1 ? response.future : _party('ABCDEFGH');
        });
        await tester.pumpWidget(
          app(
            await testRecentRooms({'ABCDEFGH': 'Recent A'}),
            SignedInShell(
              userName: 'Tester',
              isGuest: false,
              api: api,
              onProfile: () {},
            ),
          ),
        );
        await tester.tap(find.text('Recent A'));
        await tester.pump();
        await tester.tap(find.text('Apps'));
        if (beforeFrame) response.complete(_party('ABCDEFGH'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(JoinPartyScreen), findsNothing);
        await tester.tap(find.text('Home'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(CircularProgressIndicator), findsNothing);
        if (!beforeFrame) response.complete(_party('ABCDEFGH'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(JoinPartyScreen), findsNothing);
        await tester.tap(find.text('Recent A'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(requests, 2);
        expect(find.byType(JoinPartyScreen), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  Future<_Observer> mount(WidgetTester tester, ApiClient api) async {
    final observer = _Observer();
    final prefs = await testRecentRooms({
      'ABCDEFGH': 'Recent A',
      'K7Q2MXAB': 'Recent B',
    });
    await tester.pumpWidget(
      app(
        prefs,
        Navigator(
          observers: [observer],
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              body: HomeScreen(
                api: api,
                userName: 'Tester',
                isGuest: false,
                onManageApps: () {},
              ),
            ),
          ),
        ),
      ),
    );
    return observer;
  }

  testWidgets(
    'the selected recent room announces lookup progress until failure',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final response = Completer<http.Response>();
      await mount(tester, _api((_) => response.future));
      await tester.tap(find.text('Recent A'));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.bySemanticsLabel('Joining Recent A'), findsOneWidget);
      expect(find.bySemanticsLabel('Joining Recent B'), findsNothing);
      final progress = tester
          .getSemantics(find.bySemanticsLabel('Joining Recent A'))
          .getSemanticsData();
      expect(progress.flagsCollection.isLiveRegion, isTrue);
      expect(progress.hasAction(SemanticsAction.tap), isFalse);
      expect(find.textContaining('ABCDEFGH'), findsNothing);

      response.complete(http.Response('missing', 404));
      await tester.pumpAndSettle();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.bySemanticsLabel('Joining Recent A'), findsNothing);
      expect(find.text('No room with that code'), findsOneWidget);
      expect(tester.takeException(), isNull);
      semantics.dispose();
    },
  );

  for (final oldFails in [false, true]) {
    testWidgets(
      'a late recent-room ${oldFails ? 'error' : 'response'} cannot cover the latest selection',
      (tester) async {
        final old = Completer<http.Response>();
        final observer = await mount(
          tester,
          _api(
            (request) async => request.url.path.endsWith('ABCDEFGH')
                ? old.future
                : _party('K7Q2MXAB'),
          ),
        );
        await tester.tap(find.text('Recent A'));
        await tester.pump();
        await tester.tap(find.text('Recent B'));
        await tester.pumpAndSettle();
        old.complete(
          oldFails ? http.Response('missing', 404) : _party('ABCDEFGH'),
        );
        await tester.pumpAndSettle();
        expect(observer.previews, 1);
        expect(
          tester.widget<JoinPartyScreen>(find.byType(JoinPartyScreen)).party.id,
          'K7Q2MXAB',
        );
        expect(find.textContaining('No room with that code'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('duplicate recent-room taps look up once and allow return', (
    tester,
  ) async {
    final response = Completer<http.Response>();
    var requests = 0;
    final observer = await mount(
      tester,
      _api((_) async {
        requests++;
        return requests == 1 ? response.future : _party('ABCDEFGH');
      }),
    );
    await tester.tap(find.text('Recent A'));
    await tester.tap(find.text('Recent A'));
    await tester.pump();
    expect(requests, 1);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    response.complete(_party('ABCDEFGH'));
    await tester.pumpAndSettle();
    expect(observer.previews, 1);
    expect(
      find.byType(CircularProgressIndicator, skipOffstage: false),
      findsNothing,
    );
    Navigator.of(tester.element(find.byType(JoinPartyScreen))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Recent A'));
    await tester.pumpAndSettle();
    expect(requests, 2);
    expect(observer.previews, 2);
    expect(tester.takeException(), isNull);
  });

  for (final fails in [false, true]) {
    testWidgets(
      'a pending recent-room ${fails ? 'error' : 'response'} cannot interrupt navigation',
      (tester) async {
        final response = Completer<http.Response>();
        var requests = 0;
        final observer = await mount(
          tester,
          _api((_) async {
            requests++;
            return requests == 1 ? response.future : _party('ABCDEFGH');
          }),
        );
        await tester.tap(find.text('Recent A'));
        await tester.pump();
        final navigator = Navigator.of(tester.element(find.byType(HomeScreen)));
        unawaited(
          navigator.push<void>(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('Another page')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        response.complete(
          fails ? http.Response('missing', 404) : _party('ABCDEFGH'),
        );
        await tester.pumpAndSettle();
        expect(observer.previews, 0);
        expect(find.text('Another page'), findsOneWidget);
        expect(find.textContaining('No room with that code'), findsNothing);
        navigator.pop();
        await tester.pumpAndSettle();
        await tester.tap(find.text('Recent A'));
        await tester.pumpAndSettle();
        expect(observer.previews, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('account replacement ignores the previous account lookup', (
    tester,
  ) async {
    final response = Completer<http.Response>();
    final api = _api((_) => response.future);
    final prefs = await testRecentRooms({'ABCDEFGH': 'Recent A'});
    Widget shell(String account) => app(
      prefs,
      Scaffold(
        body: HomeScreen(
          key: ValueKey(account),
          api: api,
          userName: account,
          isGuest: false,
          onManageApps: () {},
        ),
      ),
    );
    await tester.pumpWidget(shell('First account'));
    await tester.tap(find.text('Recent A'));
    await tester.pump();
    await tester.pumpWidget(shell('Next account'));
    response.complete(_party('ABCDEFGH'));
    await tester.pumpAndSettle();
    expect(find.byType(JoinPartyScreen), findsNothing);
    expect(find.text('Recent A'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'returning from another page does not revive a pending selection',
    (tester) async {
      final response = Completer<http.Response>();
      final observer = await mount(tester, _api((_) => response.future));
      await tester.tap(find.text('Recent A'));
      await tester.pump();
      final navigator = Navigator.of(tester.element(find.byType(HomeScreen)));
      unawaited(
        navigator.push<void>(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Another page')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      navigator.pop();
      await tester.pumpAndSettle();
      response.complete(_party('ABCDEFGH'));
      await tester.pumpAndSettle();
      expect(observer.previews, 0);
      expect(find.byType(JoinPartyScreen), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('replacing the API ignores an old lookup and allows a new one', (
    tester,
  ) async {
    final response = Completer<http.Response>();
    final oldApi = _api((_) => response.future);
    final newApi = _api((_) async => _party('K7Q2MXAB'));
    final prefs = await testRecentRooms({
      'ABCDEFGH': 'Recent A',
      'K7Q2MXAB': 'Recent B',
    });
    Widget shell(ApiClient api) => app(
      prefs,
      Scaffold(
        body: HomeScreen(
          api: api,
          userName: 'Tester',
          isGuest: false,
          onManageApps: () {},
        ),
      ),
    );
    await tester.pumpWidget(shell(oldApi));
    await tester.tap(find.text('Recent A'));
    await tester.pump();
    await tester.pumpWidget(shell(newApi));
    await tester.tap(find.text('Recent B'));
    await tester.pumpAndSettle();
    response.complete(_party('ABCDEFGH'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<JoinPartyScreen>(find.byType(JoinPartyScreen)).party.id,
      'K7Q2MXAB',
    );
    expect(find.byType(JoinPartyScreen, skipOffstage: false), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
