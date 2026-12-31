import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/links/invite_links.dart';
import 'package:watch_party/party/join_party_screen.dart';
import 'package:watch_party/party/room_flow.dart';
import 'package:watch_party/prefs/app_prefs.dart';

import 'support/harness.dart';

class _Observer extends NavigatorObserver {
  int previews = 0;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is MaterialPageRoute<void> && previousRoute != null) previews++;
  }
}

// Use normal route lifetimes without mounting the native video player.
class _RoomNavigator extends Navigator {
  const _RoomNavigator({required super.onGenerateRoute, super.observers});

  @override
  NavigatorState createState() => _RoomNavigatorState();
}

class _RoomNavigatorState extends NavigatorState {
  @override
  Future<T?> pushReplacement<T extends Object?, TO extends Object?>(
    Route<T> newRoute, {
    TO? result,
  }) => super.pushReplacement<T, TO>(
    MaterialPageRoute<T>(
      builder: (_) => const Scaffold(body: Text('Watching')),
    ),
    result: result,
  );
}

http.Response party(String code) => http.Response(
  jsonEncode({'id': code, 'title': code, 'hostUserId': 'host'}),
  200,
);

void main() {
  Future<(InviteLinks, _Observer)> mount(
    WidgetTester tester,
    Future<http.Response> Function(http.Request) respond, {
    String? beforeSignIn,
    bool withRoom = false,
  }) async {
    final links = InviteLinks(const Stream<Uri>.empty());
    addTearDown(links.dispose);
    if (beforeSignIn != null) links.open(beforeSignIn);
    final observer = _Observer();
    final api = ApiClient(
      base: Uri.parse('http://test'),
      token: () async => 'test',
      httpClient: MockClient(
        (request) => request.url.path == '/api/voice'
            ? Future.value(http.Response('{"enabled":false}', 200))
            : respond(request),
      ),
    );
    final home = InviteLinkJoiner(
      links: links,
      api: api,
      child: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => RoomFlow.askForCode(context, api),
            child: const Text('Enter code'),
          ),
        ),
      ),
    );
    final observers = [observer, links.navigatorObserver];
    await tester.pumpWidget(
      PrefsScope(
        prefs: await testPrefs(),
        child: MaterialApp(
          navigatorObservers: withRoom ? const [] : observers,
          home: withRoom
              ? _RoomNavigator(
                  observers: observers,
                  onGenerateRoute: (settings) => MaterialPageRoute<void>(
                    settings: settings,
                    builder: (_) => home,
                  ),
                )
              : home,
        ),
      ),
    );
    return (links, observer);
  }

  for (final outcome in ['missing', 'server error', 'transport error']) {
    testWidgets('failed invite feedback omits private details: $outcome', (
      tester,
    ) async {
      const code = 'K7Q2MXAB';
      const privateUrl = 'https://private.invalid/j/K7Q2MXAB';
      const privateBody = 'synthetic-private-response-body';
      var requests = 0;
      final paths = <String>[];
      final (links, observer) = await mount(tester, (request) async {
        requests++;
        paths.add(request.url.path);
        if (outcome == 'transport error') {
          throw StateError('$privateUrl $privateBody');
        }
        return http.Response(
          '$privateUrl $privateBody',
          outcome == 'missing' ? 404 : 503,
        );
      });
      links.open(code);
      await tester.pumpAndSettle();
      expect(requests, 1);
      expect(paths, ['/api/parties/$code']);
      expect(observer.previews, 0);
      expect(find.byType(JoinPartyScreen), findsNothing);
      expect(find.byType(SnackBar), findsOneWidget);
      expect(
        find.text(
          outcome == 'missing'
              ? 'No room with that code'
              : 'Couldn’t reach Yapcorn. Check your connection.',
        ),
        findsOneWidget,
      );
      for (final privateValue in [code, privateUrl, privateBody]) {
        expect(find.textContaining(privateValue), findsNothing);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a slow invite says it is opening until its preview shows', (
    tester,
  ) async {
    final response = Completer<http.Response>();
    final (links, _) = await mount(tester, (_) => response.future);
    final opening = find.text('Opening your invite…');
    expect(opening, findsNothing);
    links.open('ABCDEFGH');
    await tester.pump();
    expect(opening.hitTestable(), findsOneWidget);
    response.complete(party('ABCDEFGH'));
    await tester.pumpAndSettle();
    expect(find.byType(JoinPartyScreen), findsOneWidget);
    expect(
      find.text('Opening your invite…', skipOffstage: false),
      findsNothing,
    );
  });

  testWidgets('an invite that could not load can be tried again', (
    tester,
  ) async {
    var requests = 0;
    final (links, _) = await mount(tester, (_) async {
      if (++requests == 1) throw StateError('offline');
      return party('ABCDEFGH');
    });
    links.open('ABCDEFGH');
    await tester.pumpAndSettle();
    expect(find.text('Opening your invite…'), findsNothing);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(requests, 2);
    expect(
      tester.widget<JoinPartyScreen>(find.byType(JoinPartyScreen)).party.id,
      'ABCDEFGH',
    );
  });

  for (final status in [404, 410]) {
    testWidgets('a room that is gone ($status) offers no retry', (
      tester,
    ) async {
      final (links, _) = await mount(
        tester,
        (_) async => http.Response('gone', status),
      );
      links.open('ABCDEFGH');
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
    });
  }

  testWidgets('observing initial navigation preserves a signed-out invite', (
    tester,
  ) async {
    final (_, observer) = await mount(
      tester,
      (_) async => party('ABCDEFGH'),
      beforeSignIn: 'ABCDEFGH',
    );
    await tester.pumpAndSettle();
    expect(find.byType(JoinPartyScreen), findsOneWidget);
    expect(observer.previews, 1);
    expect(tester.takeException(), isNull);
  });

  for (final oldFails in [false, true]) {
    testWidgets(
      'a late older invite ${oldFails ? 'error' : 'response'} cannot cover the latest',
      (tester) async {
        final old = Completer<http.Response>();
        final (links, observer) = await mount(
          tester,
          (request) async => request.url.path.endsWith('ABCDEFGH')
              ? old.future
              : party('K7Q2MXAB'),
        );
        links.open('ABCDEFGH');
        await tester.pump();
        links.open('K7Q2MXAB');
        await tester.pumpAndSettle();
        expect(
          tester.widget<JoinPartyScreen>(find.byType(JoinPartyScreen)).party.id,
          'K7Q2MXAB',
        );
        old.complete(
          oldFails ? http.Response('missing', 404) : party('ABCDEFGH'),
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

  for (final outcome in ['success', 'missing', 'network failure']) {
    for (final stage in ['while opening', 'while covered', 'after returning']) {
      testWidgets(
        'manual navigation cancels a pending invite $outcome $stage',
        (tester) async {
          final response = Completer<http.Response>();
          var requests = 0;
          final (links, observer) = await mount(tester, (_) {
            requests++;
            return requests == 1
                ? response.future
                : Future.value(party('ABCDEFGH'));
          });
          links.open('ABCDEFGH');
          await tester.pump();
          final navigator = Navigator.of(
            tester.element(find.text('Enter code')),
          );
          await tester.tap(find.text('Enter code'));
          if (stage != 'while opening') await tester.pumpAndSettle();
          if (stage == 'after returning') {
            navigator.pop();
            await tester.pumpAndSettle();
          }
          if (outcome == 'network failure') {
            response.completeError(StateError('offline'));
          } else {
            response.complete(
              outcome == 'missing'
                  ? http.Response('missing', 404)
                  : party('ABCDEFGH'),
            );
          }
          await tester.pumpAndSettle();
          expect(observer.previews, 0);
          expect(find.byType(JoinPartyScreen), findsNothing);
          expect(find.textContaining('No room with that code'), findsNothing);
          expect(find.textContaining('Couldn’t reach Yapcorn'), findsNothing);
          if (stage != 'after returning') {
            expect(find.text('Join with code'), findsOneWidget);
            navigator.pop();
            await tester.pumpAndSettle();
          }
          // Cancellation must release deduplication so an explicit retry works.
          links.open('ABCDEFGH');
          await tester.pumpAndSettle();
          expect(requests, 2);
          expect(find.byType(JoinPartyScreen), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final immediate in [false, true]) {
    testWidgets(
      'a fresh invite can open ${immediate ? 'before the first covered frame' : 'while manual entry covers home'}',
      (tester) async {
        final old = Completer<http.Response>();
        final fresh = Completer<http.Response>();
        var requests = 0;
        final (links, observer) = await mount(tester, (_) {
          requests++;
          return requests == 1 ? old.future : fresh.future;
        });
        links.open('ABCDEFGH');
        await tester.pump();
        await tester.tap(find.text('Enter code'));
        if (!immediate) await tester.pumpAndSettle();
        links.open('ABCDEFGH');
        await tester.pump();
        expect(requests, 2);
        old.complete(party('ABCDEFGH'));
        await tester.pumpAndSettle();
        expect(find.text('Join with code'), findsOneWidget);
        expect(observer.previews, 0);
        fresh.complete(party('ABCDEFGH'));
        await tester.pumpAndSettle();
        expect(observer.previews, 1);
        expect(find.byType(JoinPartyScreen), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'a link to the active room can be opened again only after leaving',
    (tester) async {
      var requests = 0;
      final (links, _) = await mount(tester, (_) async {
        requests++;
        return party('ABCDEFGH');
      }, withRoom: true);
      links.open('ABCDEFGH');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Join watch room'));
      await tester.pumpAndSettle();
      expect(find.text('Watching'), findsOneWidget);
      links.open('ABCDEFGH');
      await tester.pumpAndSettle();
      expect(requests, 1);
      expect(find.text('Watching'), findsOneWidget);
      Navigator.of(tester.element(find.text('Watching'))).pop();
      await tester.pumpAndSettle();
      links.open('ABCDEFGH');
      await tester.pumpAndSettle();
      expect(requests, 2);
      expect(find.byType(JoinPartyScreen), findsOneWidget);
    },
  );

  testWidgets('joining the preview cancels a newer pending invite', (
    tester,
  ) async {
    final second = Completer<http.Response>();
    final (links, _) = await mount(
      tester,
      (request) => request.url.path.endsWith('ABCDEFGH')
          ? Future.value(party('ABCDEFGH'))
          : second.future,
      withRoom: true,
    );
    links.open('ABCDEFGH');
    await tester.pumpAndSettle();
    links.open('K7Q2MXAB');
    await tester.pump();
    await tester.tap(find.text('Join watch room'));
    await tester.pumpAndSettle();
    expect(find.text('Watching'), findsOneWidget);
    second.complete(party('K7Q2MXAB'));
    await tester.pumpAndSettle();
    expect(find.text('Watching'), findsOneWidget);
    expect(find.byType(JoinPartyScreen), findsNothing);
    links.open('K7Q2MXAB');
    await tester.pumpAndSettle();
    expect(
      tester.widget<JoinPartyScreen>(find.byType(JoinPartyScreen)).party.id,
      'K7Q2MXAB',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('retry from a new route supersedes the old lookup error', (
    tester,
  ) async {
    final late = Completer<http.Response>();
    var requests = 0;
    final (links, _) = await mount(tester, (request) async {
      if (request.url.path.endsWith('ABCDEFGH')) return party('ABCDEFGH');
      return ++requests == 1 ? late.future : party('K7Q2MXAB');
    });
    links.open('ABCDEFGH');
    await tester.pumpAndSettle();
    links.open('K7Q2MXAB');
    await tester.pump();
    final navigator = Navigator.of(
      tester.element(find.byType(JoinPartyScreen)),
    );
    navigator.pop();
    await tester.pumpAndSettle();
    links.open('K7Q2MXAB');
    await tester.pumpAndSettle();
    expect(requests, 2);
    late.complete(http.Response('missing', 404));
    await tester.pumpAndSettle();
    expect(find.textContaining('No room with that code'), findsNothing);
    expect(
      tester.widget<JoinPartyScreen>(find.byType(JoinPartyScreen)).party.id,
      'K7Q2MXAB',
    );
    expect(tester.takeException(), isNull);
  });

  for (final action in ['push', 'return', 'replace']) {
    testWidgets(
      'manual $action from an open preview cancels a newer pending invite',
      (tester) async {
        final second = Completer<http.Response>();
        final (links, observer) = await mount(
          tester,
          (request) => request.url.path.endsWith('ABCDEFGH')
              ? Future.value(party('ABCDEFGH'))
              : second.future,
        );
        links.open('ABCDEFGH');
        await tester.pumpAndSettle();
        expect(observer.previews, 1);
        links.open('K7Q2MXAB');
        await tester.pump();
        final navigator = Navigator.of(
          tester.element(find.byType(JoinPartyScreen)),
        );
        final manual = MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Manual screen')),
        );
        if (action == 'replace') {
          unawaited(navigator.pushReplacement(manual));
        } else {
          unawaited(navigator.push(manual));
        }
        await tester.pumpAndSettle();
        if (action == 'return') {
          navigator.pop();
          await tester.pumpAndSettle();
        }
        second.complete(party('K7Q2MXAB'));
        await tester.pumpAndSettle();
        if (action == 'return') {
          expect(
            tester
                .widget<JoinPartyScreen>(find.byType(JoinPartyScreen))
                .party
                .id,
            'ABCDEFGH',
          );
        } else {
          expect(find.text('Manual screen'), findsOneWidget);
        }
        // Cancellation must allow a deliberate retry of the same room.
        links.open('K7Q2MXAB');
        await tester.pumpAndSettle();
        expect(
          tester.widget<JoinPartyScreen>(find.byType(JoinPartyScreen)).party.id,
          'K7Q2MXAB',
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('duplicate invites share one lookup and one open preview', (
    tester,
  ) async {
    final reply = Completer<http.Response>();
    var requests = 0;
    final (links, observer) = await mount(tester, (_) {
      requests++;
      return reply.future;
    });
    links.open('ABCDEFGH');
    await tester.pump();
    links.open('ABCDEFGH');
    await tester.pump();
    expect(requests, 1);
    reply.complete(party('ABCDEFGH'));
    await tester.pumpAndSettle();
    links.open('ABCDEFGH');
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(observer.previews, 1);
    Navigator.of(tester.element(find.byType(JoinPartyScreen))).pop();
    await tester.pumpAndSettle();
    links.open('ABCDEFGH');
    await tester.pumpAndSettle();
    expect(requests, 2);
    expect(observer.previews, 2);
  });

  testWidgets(
    'a discarded lookup cannot clear the current preview deduplication',
    (tester) async {
      final first = Completer<http.Response>();
      final second = Completer<http.Response>();
      var aRequests = 0;
      final (links, observer) = await mount(tester, (request) {
        if (request.url.path.endsWith('ABCDEFGH')) {
          aRequests++;
          return aRequests == 1
              ? first.future
              : Future.value(party('ABCDEFGH'));
        }
        return second.future;
      });
      links.open('ABCDEFGH');
      await tester.pump();
      links.open('K7Q2MXAB');
      await tester.pump();
      links.open('ABCDEFGH');
      await tester.pumpAndSettle();
      expect(observer.previews, 1);
      first.complete(party('ABCDEFGH'));
      second.complete(party('K7Q2MXAB'));
      await tester.pumpAndSettle();
      links.open('ABCDEFGH');
      await tester.pumpAndSettle();
      expect(aRequests, 2);
      expect(observer.previews, 1);
    },
  );

  for (final value in [
    '  k7q2mxab  ',
    '  $inviteBase/j/k7q2mxab  ',
    '${inviteBase.toUpperCase()}/j/k7q2mxab',
    inviteMessage('K7Q2MXAB'),
    // Preserve parsing of invitations sent by older app versions, which
    // named the room or said SyncRoom.
    '  Join “Friday night 🍿” on Yapcorn: $inviteBase/j/K7Q2MXAB  ',
    'Join my watch party on SyncRoom: $inviteBase/j/K7Q2MXAB',
    'Join “Movie” on SyncRoom: https://example.com” on SyncRoom: $inviteBase/j/K7Q2MXAB',
    'Join “Watch ABCDEFGH with us” on Yapcorn: $inviteBase/j/K7Q2MXAB',
    'Join “Movie on Yapcorn: Friday” on Yapcorn: $inviteBase/j/K7Q2MXAB',
    'Join “Watch “Night” on Yapcorn: Friday” on Yapcorn: $inviteBase/j/K7Q2MXAB',
    'Join “Movie” on Yapcorn: https://example.com” on Yapcorn: $inviteBase/j/K7Q2MXAB',
  ]) {
    testWidgets('manual entry resolves only the room code from $value', (
      tester,
    ) async {
      final paths = <String>[];
      await mount(tester, (request) async {
        paths.add(request.url.path);
        return party('K7Q2MXAB');
      });
      await tester.tap(find.text('Enter code'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).textCapitalization,
        TextCapitalization.none,
        reason: 'The keyboard must preserve the case-sensitive invite path',
      );
      await tester.enterText(find.byType(TextField), value);
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pumpAndSettle();
      expect(paths, ['/api/parties/K7Q2MXAB']);
      expect(find.byType(JoinPartyScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final value in [
    'garbage',
    'ABCDEFG0',
    '../ABCDEFGH',
    'https://example.com/j/ABCDEFGH',
    '$inviteBase/j/%FF',
    '$inviteBase/j/%',
    '$inviteBase/j/ABCDEFGH/extra',
    '$inviteBase/J/ABCDEFGH',
    'https://example.com/J/ABCDEFGH',
    'Join my watch party on Yapcorn: https://example.com/j/ABCDEFGH',
    'Join “Movie” on Yapcorn: $inviteBase/j/ABCDEFGH/extra',
    'Join my watch party on Yapcorn: ABCDEFGH',
    'Unrelated text $inviteBase/j/ABCDEFGH',
    '${inviteMessage('ABCDEFGH')} ${inviteMessage('K7Q2MXAB')}',
    'Join “First” on Yapcorn: $inviteBase/j/ABCDEFGH Join “Second” on Yapcorn: $inviteBase/j/K7Q2MXAB',
    'Join “First” on Yapcorn: $inviteBase/j/ABCDEFGHJoin “Second” on Yapcorn: $inviteBase/j/K7Q2MXAB',
    'Join “First” on Yapcorn: https://example.com/j/ABCDEFGH Join “Second” on Yapcorn: $inviteBase/j/K7Q2MXAB',
    'Join “First” on Yapcorn: $inviteBase/j/ABCDEFGH extra text',
    '$inviteBase/j/ABCDEFGH extra text',
    'Join “Movie” on Yapcorn: $inviteBase/j/ABCDEFGH” on Yapcorn: $inviteBase/j/K7Q2MXAB',
  ]) {
    testWidgets('invalid manual entry stays local for $value', (tester) async {
      var requests = 0;
      await mount(tester, (_) async {
        requests++;
        return party('ABCDEFGH');
      });
      await tester.tap(find.text('Enter code'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), value);
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pumpAndSettle();
      expect(requests, 0);
      expect(
        find.text(
          value == 'garbage'
              ? 'Enter all eight characters or paste the full invitation.'
              : 'Enter a valid room code or invite link',
        ),
        findsOneWidget,
      );
      expect(find.byType(JoinPartyScreen), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a switch before the first preview frame hides the old room', (
    tester,
  ) async {
    final (links, observer) = await mount(
      tester,
      (_) async => party('ABCDEFGH'),
    );
    final prefs = PrefsScope.of(tester.element(find.text('Enter code')));
    await prefs.bindAccount('alice');
    links.open('ABCDEFGH');
    await tester.idle();
    expect(observer.previews, 1);
    await prefs.bindAccount('bob');
    await tester.pumpAndSettle();
    expect(find.text('Join watch room'), findsNothing);
    expect(find.textContaining('ABCDEFGH'), findsNothing);
    expect(
      find.text('Your account changed. Reopen the invite to join.'),
      findsOneWidget,
    );
  });

  for (final manual in [false, true]) {
    testWidgets(
      'account change cancels a pending ${manual ? 'manual' : 'link'} invite',
      (tester) async {
        final response = Completer<http.Response>();
        var requests = 0;
        final (links, observer) = await mount(tester, (_) {
          requests++;
          return requests == 1
              ? response.future
              : Future.value(party('K7Q2MXAB'));
        });
        final prefs = PrefsScope.of(tester.element(find.text('Enter code')));
        await prefs.bindAccount('alice');
        if (manual) {
          await tester.tap(find.text('Enter code'));
          await tester.pumpAndSettle();
          await tester.enterText(find.byType(TextField), 'ABCDEFGH');
          await tester.testTextInput.receiveAction(TextInputAction.go);
        } else {
          links.open('ABCDEFGH');
        }
        await tester.pump();
        expect(requests, 1);
        await prefs.bindAccount('bob');
        response.complete(party('ABCDEFGH'));
        await tester.pumpAndSettle();
        expect(observer.previews, 0);
        expect(find.byType(JoinPartyScreen), findsNothing);
        expect(find.text('ABCDEFGH'), findsNothing);
        if (manual) {
          await tester.tap(find.text('Close'));
          await tester.pumpAndSettle();
        }
        links.open('K7Q2MXAB');
        await tester.pumpAndSettle();
        expect(requests, 2);
        expect(
          tester.widget<JoinPartyScreen>(find.byType(JoinPartyScreen)).party.id,
          'K7Q2MXAB',
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('a covered code sheet can be submitted after returning', (
    tester,
  ) async {
    final reply = Completer<http.Response>();
    var requests = 0;
    await mount(tester, (_) {
      requests++;
      return reply.future;
    });
    await tester.tap(find.text('Enter code'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'ABCDEFGH');
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pump();
    final navigator = Navigator.of(tester.element(find.byType(TextField)));
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Covered')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    reply.complete(party('ABCDEFGH'));
    await tester.pumpAndSettle();
    expect(find.text('Covered'), findsOneWidget);
    navigator.pop();
    await tester.pumpAndSettle();
    await tester.showKeyboard(find.byType(TextField));
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pumpAndSettle();
    expect(requests, 2);
    expect(find.byType(JoinPartyScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'empty code stays local and repeated keyboard submit only looks up once',
    (tester) async {
      final reply = Completer<http.Response>();
      var requests = 0;
      final (_, observer) = await mount(tester, (_) {
        requests++;
        return reply.future;
      });
      await tester.tap(find.text('Enter code'));
      await tester.pumpAndSettle();
      await tester.showKeyboard(find.byType(TextField));
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pump();
      expect(requests, 0);
      expect(find.text('Enter a room code first'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'ABCDEFGH');
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pump();
      expect(requests, 1);
      reply.complete(party('ABCDEFGH'));
      await tester.pumpAndSettle();
      expect(observer.previews, 1);
      expect(find.byType(JoinPartyScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a dismissed sheet cannot navigate after its lookup completes', (
    tester,
  ) async {
    final reply = Completer<http.Response>();
    final (_, observer) = await mount(tester, (_) => reply.future);
    await tester.tap(find.text('Enter code'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'ABCDEFGH');
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pump();
    final sheetContext = tester.element(find.byType(TextField));
    Navigator.of(sheetContext).pop();
    // Complete while the closing animation still leaves the sheet mounted.
    reply.complete(party('ABCDEFGH'));
    await tester.pumpAndSettle();
    expect(observer.previews, 0);
    expect(find.text('Enter code'), findsOneWidget);
    expect(find.byType(JoinPartyScreen), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
