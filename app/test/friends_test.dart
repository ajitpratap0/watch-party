import 'dart:async';
import 'dart:convert';
import 'dart:ui' show SemanticsAction;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/friends/friend_models.dart';
import 'package:watch_party/friends/friends_repository.dart';
import 'package:watch_party/friends/friends_screen.dart';

import 'support/harness.dart';
import 'support/screens.dart';

/// An ApiClient over a handler, recording each request as "METHOD path".
(ApiClient, List<String>) recordingApi(
  FutureOr<http.Response> Function(http.Request req) handle,
) {
  final calls = <String>[];
  final api = ApiClient(
    token: () async => 'token',
    base: Uri.parse('http://test'),
    httpClient: MockClient((req) async {
      calls.add('${req.method} ${req.url.path}');
      return handle(req);
    }),
  );
  return (api, calls);
}

void main() {
  group('parse', () {
    test('friends, presence and requests', () {
      final d = FriendsData.fromJson(sampleFriends());
      expect(d.code, 'K7Q2MXA');
      expect(d.friends.map((f) => f.name), ['Aarav', 'Priya M.', 'Rohan']);
      final p = d.friends.first.presence as Watching;
      expect(p.partyId, 'K7Q2MXAB');
      expect(p.partyTitle, 'Friday Movie Night');
      expect(d.friends.last.presence, isA<Offline>());
      expect((d.friends.last.presence as Offline).lastSeenAt, isNotNull);
      expect(d.watching.length, 2);
      expect(d.incoming.single.name, 'Meera');
      expect(d.outgoing.single.id, 'u6');
    });

    test('tolerates missing lists, null names and never-seen friends', () {
      final d = FriendsData.fromJson({
        'code': 'ABCDEFG',
        'friends': [
          {
            'id': 'x',
            'name': null,
            'presence': {'state': 'offline', 'lastSeenAt': null},
          },
        ],
      });
      expect(d.friends.single.name, 'Guest');
      expect((d.friends.single.presence as Offline).lastSeenAt, isNull);
      expect(d.incoming, isEmpty);
      expect(d.outgoing, isEmpty);
      expect(FriendPresence.fromJson(null), isA<Offline>());
    });

    test('add result', () {
      final r = AddFriendResult.fromJson({
        'status': 'accepted',
        'user': {'id': 'b', 'name': 'Bob', 'image': null},
      });
      expect(r.accepted, isTrue);
      expect(r.name, 'Bob');
      expect(
        AddFriendResult.fromJson({'status': 'pending', 'user': {}}).accepted,
        isFalse,
      );
    });

    test('presence labels', () {
      final now = DateTime(2026, 1, 1, 12);
      expect(
        presenceLabel(
          Watching(partyId: 'A', partyTitle: 'Movie', since: now),
          now: now,
        ),
        'Watching Movie',
      );
      expect(presenceLabel(const Offline(), now: now), 'Not watching');
      expect(
        presenceLabel(
          Offline(lastSeenAt: now.subtract(const Duration(minutes: 5))),
          now: now,
        ),
        'Last seen 5m ago',
      );
      expect(
        presenceLabel(
          Offline(lastSeenAt: now.subtract(const Duration(hours: 3))),
          now: now,
        ),
        'Last seen 3h ago',
      );
    });
  });

  group('repository', () {
    for (final mutation in ['accept', 'remove', 'add']) {
      test('$mutation waits for data requested after the change', () async {
        final stale = Completer<http.Response>();
        final fresh = Completer<http.Response>();
        var loads = 0;
        final (api, calls) = recordingApi((req) {
          if (req.method == 'GET') {
            return ++loads == 1 ? stale.future : fresh.future;
          }
          if (req.method == 'DELETE') return http.Response('', 204);
          return http.Response(
            jsonEncode({
              'status': 'accepted',
              'user': {'id': 'b', 'name': 'Bob'},
            }),
            200,
          );
        });
        final repo = FriendsRepository(api);
        addTearDown(repo.dispose);
        final shown = <String?>[];
        repo.addListener(() => shown.add(repo.data?.code));
        final poll = repo.refresh();
        await Future<void>.delayed(Duration.zero);
        var finished = false;
        final changed = switch (mutation) {
          'accept' => repo.accept('b'),
          'remove' => repo.remove('b'),
          _ => repo.add('ABCDEFG'),
        };
        unawaited(changed.then((_) => finished = true));
        await Future<void>.delayed(Duration.zero);
        stale.complete(http.Response(jsonEncode({'code': 'OLD'}), 200));
        await Future<void>.delayed(Duration.zero);
        expect(finished, isFalse);
        expect(loads, 2);
        expect(shown, isEmpty);
        expect(repo.loading, isTrue);
        fresh.complete(http.Response(jsonEncode({'code': 'NEW'}), 200));
        await changed;
        await poll;
        expect(repo.data?.code, 'NEW');
        expect(shown, ['NEW']);
        expect(calls.where((c) => c == 'GET /api/friends'), hasLength(2));
      });
    }

    test(
      'ordinary refreshes coalesce and forced refreshes share one retry',
      () async {
        final first = Completer<http.Response>();
        final second = Completer<http.Response>();
        var loads = 0;
        final (api, _) = recordingApi(
          (_) => ++loads == 1 ? first.future : second.future,
        );
        final repo = FriendsRepository(api);
        addTearDown(repo.dispose);
        final poll = repo.refresh();
        final ordinary = repo.refresh();
        await Future<void>.delayed(Duration.zero);
        expect(loads, 1);
        final forced = repo.refresh(force: true);
        final another = repo.refresh(force: true);
        first.complete(http.Response('private stale failure', 500));
        await Future<void>.delayed(Duration.zero);
        expect(loads, 2);
        expect(repo.error, isNull);
        second.complete(http.Response(jsonEncode(sampleFriends()), 200));
        await Future.wait([poll, ordinary, forced, another]);
        expect(repo.data?.code, 'K7Q2MXA');
        expect(repo.error, isNull);
        expect(loads, 2);
      },
    );

    test('a completion listener can request another forced refresh', () async {
      var loads = 0;
      final (api, _) = recordingApi(
        (_) => http.Response(
          jsonEncode({'code': ++loads == 1 ? 'OLD' : 'NEW'}),
          200,
        ),
      );
      final repo = FriendsRepository(api);
      addTearDown(repo.dispose);
      Future<void>? next;
      repo.addListener(() {
        if (repo.data?.code == 'OLD') next = repo.refresh(force: true);
      });
      await repo.refresh();
      await next;
      expect(loads, 2);
      expect(repo.data?.code, 'NEW');
    });

    test('dispose discards an in-flight result and queued refresh', () async {
      final response = Completer<http.Response>();
      final (api, calls) = recordingApi((_) => response.future);
      final repo = FriendsRepository(api);
      var notifications = 0;
      repo.addListener(() => notifications++);
      final pending = repo.refresh();
      final forced = repo.refresh(force: true);
      await Future<void>.delayed(Duration.zero);
      repo.dispose();
      response.complete(http.Response(jsonEncode(sampleFriends()), 200));
      await Future.wait([pending, forced]);
      await repo.refresh(force: true);
      expect(calls, ['GET /api/friends']);
      expect(repo.data, isNull);
      expect(repo.error, isNull);
      expect(notifications, 0);
    });

    test('refreshes at most once per interval unless forced', () async {
      var now = DateTime(2026, 1, 1);
      final (api, calls) = recordingApi(
        (_) => http.Response(jsonEncode(sampleFriends()), 200),
      );
      final repo = FriendsRepository(api, clock: () => now);
      await repo.refresh();
      await repo.refresh();
      expect(calls.length, 1);
      now = now.add(const Duration(seconds: 31));
      await repo.refresh();
      expect(calls.length, 2);
      await repo.refresh(force: true);
      expect(calls.length, 3);
      expect(repo.data?.friends.length, 3);
      expect(repo.error, isNull);
    });

    test('add: normalizes the code and explains server errors', () async {
      String? sent;
      final (api, _) = recordingApi((req) {
        if (req.method == 'POST') {
          sent = (jsonDecode(req.body) as Map)['code'] as String;
          return http.Response(jsonEncode({'error': 'self'}), 400);
        }
        return http.Response(jsonEncode(sampleFriends()), 200);
      });
      final repo = FriendsRepository(api);
      final r = await repo.add(' k7q-2mx a ');
      expect(sent, 'K7Q2MXA');
      expect(r.ok, isFalse);
      expect(r.message, 'That’s your own code');
      expect((await repo.add('  ')).ok, isFalse);
    });

    test('add: success says whether you are friends already', () async {
      final (api, calls) = recordingApi((req) {
        if (req.method == 'POST') {
          return http.Response(
            jsonEncode({
              'status': 'accepted',
              'user': {'id': 'b', 'name': 'Bob'},
            }),
            200,
          );
        }
        return http.Response(jsonEncode(sampleFriends()), 200);
      });
      final r = await FriendsRepository(api).add('ABCDEFG');
      expect(r.ok, isTrue);
      expect(r.message, 'You and Bob are now friends');
      expect(calls, ['POST /api/friends', 'GET /api/friends']);
    });

    test('accept and remove hit the right routes, then reload', () async {
      final (api, calls) = recordingApi((req) {
        if (req.method == 'DELETE') return http.Response('', 204);
        if (req.method == 'POST') {
          return http.Response(jsonEncode({'status': 'accepted'}), 200);
        }
        return http.Response(jsonEncode(sampleFriends()), 200);
      });
      final repo = FriendsRepository(api);
      expect(await repo.accept('u5'), isNull);
      expect(await repo.remove('u6'), isNull);
      expect(calls, [
        'POST /api/friends/u5/accept',
        'GET /api/friends',
        'DELETE /api/friends/u6',
        'GET /api/friends',
      ]);
    });

    test('load failure sets an error and keeps old data', () async {
      var fail = false;
      final (api, _) = recordingApi(
        (_) => fail
            ? http.Response('boom', 500)
            : http.Response(jsonEncode(sampleFriends()), 200),
      );
      final repo = FriendsRepository(api);
      await repo.refresh();
      fail = true;
      await repo.refresh(force: true);
      expect(repo.error, isNotNull);
      expect(repo.data?.code, 'K7Q2MXA');
    });
  });

  testWidgets(
    'a watching friend can be removed without a long press at large text',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 568);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      const name = 'Aarav with a very long last name Singh';
      final fixture = sampleFriends();
      final friends = fixture['friends'] as List<Map<String, Object?>>;
      fixture['friends'] = [
        for (var i = 0; i < 20; i++)
          {...friends.last, 'name': 'Friend $i', 'id': 'friend-$i'},
        {...friends.first, 'name': name, 'id': 'last'},
      ];
      final (api, calls) = recordingApi(
        (req) => http.Response(jsonEncode(fixture), 200),
      );
      await tester.pumpWidget(
        app(
          await testPrefs(),
          Scaffold(
            body: FriendsScreen(api: api, userName: 'Alex'),
          ),
        ),
      );
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text(name), 250);
      final action = find.bySemanticsLabel('Remove $name from friends');
      await tester.scrollUntilVisible(action, 160);
      await tester.pumpAndSettle();
      expect(
        tester
            .getSemantics(action)
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isTrue,
      );
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(find.text('Remove $name?'), findsOneWidget);
      await tester.tap(find.text('Keep'));
      await tester.pumpAndSettle();
      expect(calls.where((call) => call.startsWith('DELETE')), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('request actions state whose request will change', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      app(
        await testPrefs(),
        Scaffold(
          body: FriendsScreen(
            api: fakeApi({'GET /api/friends': sampleFriends()}),
            userName: 'Alex',
          ),
        ),
      ),
    );
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpAndSettle();
    for (final label in [
      'Accept friend request from Meera',
      'Decline friend request from Meera',
      'Cancel friend request to Dev',
    ]) {
      final action = find.bySemanticsLabel(label);
      expect(action, findsOneWidget, reason: label);
      expect(
        tester
            .getSemantics(action)
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isTrue,
      );
    }
  });

  testWidgets('a late add success cannot pop a screen over the request sheet', (
    tester,
  ) async {
    final pending = Completer<http.Response>();
    final (api, _) = recordingApi((request) async {
      if (request.method == 'GET') {
        return http.Response(jsonEncode(sampleFriends()), 200);
      }
      return pending.future;
    });
    await tester.pumpWidget(
      app(
        await testPrefs(),
        Scaffold(
          body: FriendsScreen(api: api, userName: 'Alex'),
        ),
      ),
    );
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add friend'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'ABC2345');
    await tester.tap(find.text('Send request'));
    await tester.pump();
    final nav = Navigator.of(tester.element(find.byType(TextField)));
    nav.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Other screen')),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    pending.complete(
      http.Response('{"status":"pending","user":{"name":"Pia"}}', 201),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(find.text('Other screen'), findsOneWidget);
    expect(find.text('Request sent to Pia'), findsNothing);
    nav.pop();
    await tester.pumpAndSettle();
    expect(find.text('Add friend'), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
  });

  testWidgets('a late rejection does not mark an edited friend code invalid', (
    tester,
  ) async {
    final pending = Completer<http.Response>();
    final codes = <String>[];
    final (api, _) = recordingApi((request) {
      if (request.method == 'GET') {
        return http.Response(jsonEncode(sampleFriends()), 200);
      }
      codes.add(
        (jsonDecode(request.body) as Map<String, dynamic>)['code'] as String,
      );
      if (codes.length == 1) return pending.future;
      return http.Response('{"status":"pending","user":{"name":"Pia"}}', 201);
    });
    await tester.pumpWidget(
      app(
        await testPrefs(),
        Scaffold(
          body: FriendsScreen(api: api, userName: 'Alex'),
        ),
      ),
    );
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add friend'));
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    final send = find.text('Send request');
    await tester.enterText(field, 'ABC2345');
    await tester.tap(send);
    await tester.pump();
    await tester.enterText(field, 'DEF3456');
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pump();
    expect(codes, ['ABC2345']);
    pending.complete(http.Response('{"error":"not_found"}', 404));
    await tester.pumpAndSettle();
    expect(find.text('No one has that code'), findsNothing);
    expect(find.text('DEF3456'), findsOneWidget);
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(codes, ['ABC2345', 'DEF3456']);
    expect(find.text('Request sent to Pia'), findsOneWidget);
    expect(field, findsNothing);
  });

  testWidgets('friend code errors are announced and clear during correction', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(
        await testPrefs(),
        Scaffold(
          body: FriendsScreen(
            api: fakeApi({'GET /api/friends': sampleFriends()}),
            userName: 'Alex',
          ),
        ),
      ),
    );
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add friend'));
    await tester.pumpAndSettle();
    expect(find.textContaining('7-character friend code'), findsOneWidget);
    await tester.tap(find.text('Send request'));
    await tester.pumpAndSettle();
    final error = find.text('Enter a friend code first');
    expect(tester.getSemantics(error).flagsCollection.isLiveRegion, isTrue);
    await tester.enterText(find.byType(TextField), 'ABCDEFG');
    await tester.pump();
    expect(error, findsNothing);
    expect(
      tester.getSemantics(find.byType(EditableText)).getSemanticsData().label,
      contains('Friend code'),
    );
  });

  testWidgets('screen shows live friends, requests and accepts', (
    tester,
  ) async {
    tester.view.physicalSize = phone * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final (api, calls) = recordingApi((req) {
      if (req.method == 'POST') {
        return http.Response(jsonEncode({'status': 'accepted'}), 200);
      }
      return http.Response(jsonEncode(sampleFriends()), 200);
    });
    await tester.pumpWidget(
      app(
        await testPrefs(),
        Scaffold(
          body: FriendsScreen(api: api, userName: 'Kabir'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('K7Q2MXA'), findsOneWidget);
    expect(find.text('Watching Friday Movie Night'), findsOneWidget);
    expect(find.text('2 watching'), findsOneWidget);
    expect(find.text('Meera'), findsOneWidget);
    expect(find.text('Join'), findsNWidgets(2));

    await tester.tap(find.text('Accept'));
    await tester.pumpAndSettle();
    expect(calls, contains('POST /api/friends/u5/accept'));
    // Unmount so the poll timer is cancelled.
    await tester.pumpWidget(const SizedBox());
  });
}
