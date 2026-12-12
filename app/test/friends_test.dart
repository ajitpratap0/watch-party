import 'dart:convert';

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
  http.Response Function(http.Request req) handle,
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
      expect(p.partyId, 'K7Q2MX');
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
    expect(find.text('2 LIVE'), findsOneWidget);
    expect(find.text('Meera'), findsOneWidget);
    expect(find.text('Join'), findsNWidgets(2));

    await tester.tap(find.text('Accept'));
    await tester.pumpAndSettle();
    expect(calls, contains('POST /api/friends/u5/accept'));
    // Unmount so the poll timer is cancelled.
    await tester.pumpWidget(const SizedBox());
  });
}
