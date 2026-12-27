import 'dart:async';
import 'dart:convert';

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/friends/friends_screen.dart';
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

ApiClient _api(
  Future<http.Response> Function(http.Request) respond, {
  bool watching = false,
}) => ApiClient(
  base: Uri.parse('http://test'),
  token: () async => 'test',
  httpClient: MockClient((request) {
    if (request.url.path == '/api/voice') {
      return Future.value(http.Response('{"enabled":false}', 200));
    }
    if (request.url.path == '/api/friends') {
      return Future.value(
        http.Response(
          jsonEncode({
            'code': 'TESTER',
            'friends': [
              if (watching)
                {
                  'id': 'friend',
                  'name': 'Friend',
                  'presence': {
                    'state': 'watching',
                    'partyId': 'ABCDEFGH',
                    'partyTitle': 'Live room',
                    'since': 0,
                  },
                },
            ],
          }),
          200,
        ),
      );
    }
    return respond(request);
  }),
);

const _recent = {'ABCDEFGH': 'Recent A', 'K7Q2MXAB': 'Recent B'};

Finder _join(int index) => find.widgetWithText(FilledButton, 'Join').at(index);

void main() {
  Future<void> prepare(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  }

  Future<_Observer> mount(WidgetTester tester, ApiClient api) async {
    await prepare(tester);
    final observer = _Observer();
    await tester.pumpWidget(
      app(
        await testRecentRooms(_recent),
        Navigator(
          observers: [observer],
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              body: FriendsScreen(api: api, userName: 'Tester'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return observer;
  }

  testWidgets('Join announces its destination before and after a lookup', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final response = Completer<http.Response>();
    await mount(tester, _api((_) => response.future, watching: true));
    void expectButtons() {
      expect(find.bySemanticsLabel('Join'), findsNothing);
      for (final label in [
        'Join Friend in Live room',
        'Join Recent A',
        'Join Recent B',
      ]) {
        final action = find.bySemanticsLabel(label);
        expect(action, findsOneWidget);
        final data = tester.getSemantics(action).getSemanticsData();
        expect(data.flagsCollection.isButton, isTrue);
        expect(data.hasAction(SemanticsAction.tap), isTrue);
      }
    }

    expectButtons();
    await tester.tap(_join(1));
    await tester.pump();
    expect(find.bySemanticsLabel('Join Friend in Live room'), findsNothing);
    expect(find.bySemanticsLabel('Join Recent A'), findsNothing);
    expect(find.bySemanticsLabel('Join Recent B'), findsOneWidget);
    response.complete(http.Response('missing', 404));
    await tester.pumpAndSettle();
    expectButtons();
    semantics.dispose();
  });

  testWidgets(
    'the selected recent room announces lookup progress until failure',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final response = Completer<http.Response>();
      await mount(tester, _api((_) => response.future));
      await tester.tap(_join(0));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.bySemanticsLabel('Joining Recent A'), findsOneWidget);
      expect(find.bySemanticsLabel('Joining Recent B'), findsNothing);
      final progress = tester
          .getSemantics(find.bySemanticsLabel('Joining Recent A'))
          .getSemanticsData();
      expect(progress.flagsCollection.isLiveRegion, isTrue);
      expect(progress.hasAction(SemanticsAction.tap), isFalse);

      response.complete(http.Response('missing', 404));
      await tester.pumpAndSettle();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.bySemanticsLabel('Joining Recent A'), findsNothing);
      expect(find.text('No room with that code'), findsOneWidget);
      expect(tester.takeException(), isNull);
      semantics.dispose();
    },
  );

  testWidgets('a narrow phone keeps Join stable with large text', (
    tester,
  ) async {
    final response = Completer<http.Response>();
    await mount(tester, _api((_) => response.future));
    tester.view.physicalSize = const Size(320, 568);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Recent A'),
      160,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(_join(0));
    await tester.pumpAndSettle();
    final before = tester.getRect(_join(0));
    expect(before.left, greaterThanOrEqualTo(0));
    expect(before.right, lessThanOrEqualTo(320));
    await tester.tap(_join(0));
    await tester.pump();
    expect(tester.getRect(_join(0)), before);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    response.complete(http.Response('missing', 404));
    await tester.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Friends shows and rejoins only the current account history', (
    tester,
  ) async {
    await prepare(tester);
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
          body: FriendsScreen(api: api, userName: 'Tester'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Account A room'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Join'), findsOneWidget);
    await prefs.bindAccount('account-b');
    // A tap on the old frame must not issue a request as account B.
    await tester.tap(_join(0));
    expect(paths, isEmpty);
    await tester.pumpAndSettle();
    expect(find.text('Account A room'), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Join'), findsNothing);
    expect(paths, isEmpty);

    await prefs.rememberRoom('K7Q2MXAB', 'Account B room');
    await tester.pumpAndSettle();
    expect(find.text('Account A room'), findsNothing);
    await tester.tap(_join(0));
    await tester.pumpAndSettle();
    expect(paths, ['/api/parties/K7Q2MXAB']);
    expect(
      tester.widget<JoinPartyScreen>(find.byType(JoinPartyScreen)).party.id,
      'K7Q2MXAB',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('duplicate room taps look up once and allow return', (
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
    await tester.tap(_join(0));
    await tester.tap(_join(0));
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
    await tester.tap(_join(0));
    await tester.pumpAndSettle();
    expect(requests, 2);
    expect(observer.previews, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('friend presence and recent history share one pending lookup', (
    tester,
  ) async {
    final response = Completer<http.Response>();
    var requests = 0;
    final observer = await mount(
      tester,
      _api((_) {
        requests++;
        return response.future;
      }, watching: true),
    );
    // The live friend's room is also the first recent room.
    await tester.tap(_join(0));
    await tester.tap(_join(1));
    await tester.pump();
    expect(requests, 1);
    response.complete(_party('ABCDEFGH'));
    await tester.pumpAndSettle();
    expect(observer.previews, 1);
    expect(tester.takeException(), isNull);
  });

  for (final scale in [1.0, 2.0]) {
    for (final selected in [0, 1]) {
      testWidgets(
        'shared room progress keeps both buttons stable with one announcement '
        'from ${selected == 0 ? 'the friend' : 'history'} at text $scale',
        (tester) async {
          final semantics = tester.ensureSemantics();
          try {
            tester.platformDispatcher.textScaleFactorTestValue = scale;
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
            );
            final response = Completer<http.Response>();
            var requests = 0;
            await mount(
              tester,
              _api((_) {
                requests++;
                return response.future;
              }, watching: true),
            );
            final sizes = [
              for (var i = 0; i < 3; i++) tester.getSize(_join(i)),
            ];
            Rect labelRect(int i) => tester.getRect(
              find.descendant(of: _join(i), matching: find.text('Join')),
            );
            final labels = [for (var i = 0; i < 3; i++) labelRect(i)];
            await tester.tap(_join(selected));
            await tester.pump();
            for (var i = 0; i < 3; i++) {
              expect(tester.getSize(_join(i)), sizes[i]);
              expect(labelRect(i), labels[i]);
              expect(
                find.descendant(
                  of: _join(i),
                  matching: find.byType(CircularProgressIndicator),
                ),
                i < 2 ? findsOneWidget : findsNothing,
              );
              expect(
                tester.widget<FilledButton>(_join(i)).onPressed,
                i < 2 ? isNull : isNotNull,
              );
            }
            final announcements = ['Joining Live room', 'Joining Recent A'];
            for (var i = 0; i < 2; i++) {
              final data = tester
                  .getSemantics(find.bySemanticsLabel(announcements[i]))
                  .getSemanticsData();
              expect(data.flagsCollection.isLiveRegion, i == selected);
              expect(data.hasAction(SemanticsAction.tap), isFalse);
              expect(data.label, isNot(contains('ABCDEFGH')));
            }
            await tester.tap(_join(0));
            await tester.tap(_join(1));
            expect(requests, 1);

            response.complete(http.Response('missing', 404));
            await tester.pumpAndSettle();
            expect(find.byType(CircularProgressIndicator), findsNothing);
            for (var i = 0; i < 3; i++) {
              expect(tester.getSize(_join(i)), sizes[i]);
              expect(
                tester.widget<FilledButton>(_join(i)).onPressed,
                isNotNull,
              );
            }
            expect(tester.takeException(), isNull);
          } finally {
            semantics.dispose();
          }
        },
      );
    }
  }

  for (final fails in [false, true]) {
    testWidgets(
      'an older room ${fails ? 'error' : 'response'} cannot cover the latest selection',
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
        await tester.tap(_join(0));
        await tester.pump();
        await tester.tap(_join(1));
        await tester.pumpAndSettle();
        old.complete(
          fails ? http.Response('missing', 404) : _party('ABCDEFGH'),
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

    testWidgets(
      'a covered room ${fails ? 'error' : 'response'} stays cancelled after return',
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
        await tester.tap(_join(0));
        await tester.pump();
        final navigator = Navigator.of(
          tester.element(find.byType(FriendsScreen)),
        );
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
        expect(find.byType(CircularProgressIndicator), findsNothing);
        response.complete(
          fails ? http.Response('missing', 404) : _party('ABCDEFGH'),
        );
        await tester.pumpAndSettle();
        expect(observer.previews, 0);
        expect(find.textContaining('No room with that code'), findsNothing);
        await tester.tap(_join(0));
        await tester.pumpAndSettle();
        expect(observer.previews, 1);
        expect(requests, 2);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final (leave, returnToFriends, fails) in [
    ('Apps', false, false),
    ('Apps', true, false),
    ('Back', false, false),
    ('Back', false, true),
  ]) {
    testWidgets(
      'leaving Friends via $leave cancels its ${fails ? 'error' : 'lookup'}'
      '${returnToFriends ? ' even after returning' : ''}',
      (tester) async {
        await prepare(tester);
        final response = Completer<http.Response>();
        var requests = 0;
        await tester.pumpWidget(
          app(
            await testRecentRooms(_recent),
            SignedInShell(
              initialTab: 1,
              userName: 'Tester',
              isGuest: false,
              api: _api((_) async {
                requests++;
                return requests == 1 ? response.future : _party('ABCDEFGH');
              }),
              onProfile: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(_join(0));
        await tester.pump();
        if (leave == 'Back') {
          expect(await tester.binding.handlePopRoute(), isTrue);
          // The request can finish before the shell rebuilds the inactive tab.
        } else {
          await tester.tap(find.text('Apps'));
          await tester.pumpAndSettle();
        }
        if (returnToFriends) {
          await tester.tap(find.text('Friends'));
          await tester.pumpAndSettle();
        }
        response.complete(
          fails ? http.Response('missing', 404) : _party('ABCDEFGH'),
        );
        await tester.pumpAndSettle();
        expect(find.byType(JoinPartyScreen), findsNothing);
        expect(find.textContaining('No room with that code'), findsNothing);
        if (leave == 'Back') expect(find.text('Start party'), findsOneWidget);
        if (!returnToFriends) {
          await tester.tap(find.text('Friends'));
          await tester.pumpAndSettle();
        }
        await tester.tap(_join(0));
        await tester.pumpAndSettle();
        expect(requests, 2);
        expect(find.byType(JoinPartyScreen), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('a failed lookup can be explicitly retried', (tester) async {
    var requests = 0;
    final observer = await mount(
      tester,
      _api((_) async {
        requests++;
        return requests == 1
            ? http.Response('missing', 404)
            : _party('ABCDEFGH');
      }),
    );
    await tester.tap(_join(0));
    await tester.pumpAndSettle();
    expect(find.text('No room with that code'), findsOneWidget);
    await tester.tap(_join(0));
    await tester.pumpAndSettle();
    expect(requests, 2);
    expect(observer.previews, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an account remount discards the previous lookup', (
    tester,
  ) async {
    await prepare(tester);
    final response = Completer<http.Response>();
    final api = _api((_) => response.future);
    final prefs = await testRecentRooms(_recent);
    Widget shell(String account) => app(
      prefs,
      Scaffold(
        body: FriendsScreen(
          key: ValueKey(account),
          api: api,
          userName: account,
        ),
      ),
    );
    await tester.pumpWidget(shell('First account'));
    await tester.pumpAndSettle();
    await tester.tap(_join(0));
    await tester.pump();
    await tester.pumpWidget(shell('Next account'));
    response.complete(_party('ABCDEFGH'));
    await tester.pumpAndSettle();
    expect(find.byType(JoinPartyScreen), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('replacing the API cancels a lookup and allows a new selection', (
    tester,
  ) async {
    await prepare(tester);
    final response = Completer<http.Response>();
    final oldApi = _api((_) => response.future);
    final newApi = _api((_) async => _party('K7Q2MXAB'));
    final prefs = await testRecentRooms(_recent);
    Widget shell(ApiClient api) => app(
      prefs,
      Scaffold(
        body: FriendsScreen(api: api, userName: 'Tester'),
      ),
    );
    await tester.pumpWidget(shell(oldApi));
    await tester.pumpAndSettle();
    await tester.tap(_join(0));
    await tester.pump();
    await tester.pumpWidget(shell(newApi));
    await tester.tap(_join(1));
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
