import 'dart:async';
import 'dart:convert';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/links/invite_links.dart';
import 'package:watch_party/party/create_party_screen.dart' show InviteSheet;
import 'package:watch_party/party/invite_friends.dart';
import 'package:watch_party/party/join_party_screen.dart';
import 'package:watch_party/push/push_service.dart';

import 'support/harness.dart';

const host = 'https://watch-party.watchparty-f3678.workers.dev';

class FakeMessaging implements PushMessaging {
  String? token = 'fcm-token-1';
  Future<String?>? pendingToken;
  PushPayload? initial;
  Future<PushPayload?>? launch;
  int permissionAsks = 0;
  final refresh = StreamController<String>.broadcast();
  Stream<String>? refreshStream;
  final opened = StreamController<PushPayload>.broadcast();
  final foreground = StreamController<PushPayload>.broadcast();

  @override
  Future<String?> getToken() async => pendingToken ?? token;
  @override
  Stream<String> get onTokenRefresh => refreshStream ?? refresh.stream;
  @override
  Future<void> deleteToken() async {}
  @override
  Future<void> finishTokenDeletion() async {}
  @override
  Future<bool> requestPermission() async {
    permissionAsks++;
    return true;
  }

  @override
  Future<AuthorizationStatus> getAuthorizationStatus() async =>
      AuthorizationStatus.authorized;

  @override
  Future<PushPayload?> initialMessage() async => launch ?? initial;
  @override
  Stream<PushPayload> get onOpened => opened.stream;
  @override
  Stream<PushPayload> get onForeground => foreground.stream;
}

class Call {
  Call(this.method, this.path, this.body);
  final String method;
  final String path;
  final Object? body;
  @override
  String toString() => '$method $path';
}

/// An API over [handle] that records every call with its decoded body.
(ApiClient, List<Call>) recordingApi(
  FutureOr<http.Response> Function(http.Request req) handle,
) {
  final calls = <Call>[];
  final api = ApiClient(
    token: () async => 'token',
    base: Uri.parse('http://test'),
    httpClient: MockClient((req) async {
      calls.add(
        Call(
          req.method,
          req.url.path,
          req.body.isEmpty ? null : jsonDecode(req.body),
        ),
      );
      return handle(req);
    }),
  );
  return (api, calls);
}

http.Response json(Object? body, [int status = 200]) =>
    http.Response(jsonEncode(body), status);

const invite = PushPayload(
  type: 'invite',
  partyId: 'ABCDEFGH',
  url: '$host/j/ABCDEFGH',
  title: 'Bob invited you to watch Dune',
  body: 'Tap to join the watch party.',
);

const partyRoutes = {
  'GET /api/parties/ABCDEFGH': {
    'id': 'ABCDEFGH',
    'title': 'Dune',
    'hostUserId': 'bob',
  },
  'GET /api/voice': {'enabled': false},
};

void main() {
  group('PushPayload', () {
    test('reads FCM data', () {
      final p = PushPayload.fromData(
        {'type': 'invite', 'partyId': 'ABCDEFGH', 'url': '$host/j/ABCDEFGH'},
        title: 'T',
        body: 'B',
      );
      expect(p.type, 'invite');
      expect(p.title, 'T');
      expect(p.joinCode, 'ABCDEFGH');
    });

    test('joins the invite link code, else a valid partyId', () {
      expect(const PushPayload(url: '$host/j/abcdefgh').joinCode, 'ABCDEFGH');
      expect(const PushPayload(partyId: 'abcdefgh').joinCode, 'ABCDEFGH');
      // A foreign link is ignored; the partyId still names the room.
      expect(
        const PushPayload(
          url: 'https://evil.example/j/ZZZZZZZZ',
          partyId: 'ABCDEFGH',
        ).joinCode,
        'ABCDEFGH',
      );
      expect(const PushPayload(partyId: 'nope').joinCode, isNull);
      expect(const PushPayload(url: 'not a url ::').joinCode, isNull);
      expect(const PushPayload().joinCode, isNull);
      expect(PushPayload.fromData({'partyId': 42}).joinCode, isNull);
    });
  });

  group('PushService', () {
    late FakeMessaging fcm;
    late InviteLinks links;
    late ApiClient api;
    late List<Call> calls;
    late PushService push;

    setUp(() {
      fcm = FakeMessaging();
      links = InviteLinks(const Stream.empty());
      (api, calls) = recordingApi((req) => json({'ok': true}));
      push = PushService(
        api: api,
        messaging: fcm,
        links: links,
        platform: 'android',
      );
    });
    tearDown(() {
      push.dispose();
      links.dispose();
    });

    test('registers the token on sign-in and again when it rotates', () async {
      await push.onAuthChanged('alice');
      expect(calls.map((c) => '$c'), ['PUT /api/devices']);
      expect(calls.single.body, {
        'token': 'fcm-token-1',
        'platform': 'android',
      });
      // Same user again (auth stream re-emits): nothing new.
      await push.onAuthChanged('alice');
      expect(calls, hasLength(1));
      fcm.refresh.add('fcm-token-2');
      await pumpEventQueue();
      expect(calls.lastWhere((c) => c.method == 'PUT').body, {
        'token': 'fcm-token-2',
        'platform': 'android',
      });
      expect(push.registeredToken, 'fcm-token-2');
    });

    test('unregisters before sign-out and stops following refreshes', () async {
      await push.onAuthChanged('alice');
      await push.unregister();
      expect(calls.last.method, 'DELETE');
      expect(calls.last.path, '/api/devices/fcm-token-1');
      await push.onAuthChanged(null);
      fcm.refresh.add('fcm-token-2');
      await pumpEventQueue();
      expect(calls.where((c) => c.method == 'PUT'), hasLength(1));
      // Signing in again (another account) registers afresh.
      await push.onAuthChanged('bob');
      expect(calls.last.method, 'PUT');
    });

    test(
      'sign-out waits for an accepted in-flight registration and removes it',
      () async {
        final registered = Completer<http.Response>();
        (api, calls) = recordingApi(
          (req) => req.method == 'PUT' ? registered.future : json({'ok': true}),
        );
        push.dispose();
        push = PushService(api: api, messaging: fcm, links: links);
        final signingIn = push.onAuthChanged('alice');
        await pumpEventQueue();
        expect(calls.single.method, 'PUT');
        var signedOut = false;
        final signingOut = push.unregister().then((_) => signedOut = true);
        await pumpEventQueue();
        expect(signedOut, isFalse);
        registered.complete(json({'ok': true}));
        await Future.wait([signingIn, signingOut]);
        expect(calls.map((c) => '$c'), [
          'PUT /api/devices',
          'DELETE /api/devices/fcm-token-1',
        ]);
        expect(push.registeredToken, isNull);
        fcm.refresh.add('late-token');
        await pumpEventQueue();
        expect(calls, hasLength(2));
      },
    );

    test(
      'rotations remain ordered and sign-out removes every accepted token',
      () async {
        final first = Completer<http.Response>();
        (api, calls) = recordingApi(
          (req) =>
              req.method == 'PUT' &&
                  jsonDecode(req.body)['token'] == 'fcm-token-1'
              ? first.future
              : json({'ok': true}),
        );
        push.dispose();
        push = PushService(api: api, messaging: fcm, links: links);
        final signingIn = push.onAuthChanged('alice');
        await pumpEventQueue();
        fcm.refresh.add('fcm-token-2');
        await pumpEventQueue();
        expect(calls, hasLength(1));
        first.complete(json({'ok': true}));
        await signingIn;
        await pumpEventQueue();
        expect(push.registeredToken, 'fcm-token-2');
        expect(calls.last.toString(), 'DELETE /api/devices/fcm-token-1');
        expect(calls.where((c) => c.method == 'DELETE'), hasLength(1));
        await push.unregister();
        expect(calls.where((c) => c.method == 'DELETE').map((c) => c.path), [
          '/api/devices/fcm-token-1',
          '/api/devices/fcm-token-2',
        ]);
        expect(push.registeredToken, isNull);
      },
    );

    test(
      'an initial token lookup cannot overwrite a newer refresh token',
      () async {
        final initialToken = Completer<String?>();
        fcm.pendingToken = initialToken.future;
        final signingIn = push.onAuthChanged('alice');
        await pumpEventQueue();
        fcm.refresh.add('fcm-token-2');
        await pumpEventQueue();
        initialToken.complete('fcm-token-1');
        await signingIn;
        expect(calls, hasLength(1));
        expect(calls.single.body, {
          'token': 'fcm-token-2',
          'platform': 'android',
        });
        expect(push.registeredToken, 'fcm-token-2');
      },
    );

    test(
      'sign-out removes the discovered token without registering it',
      () async {
        final initialToken = Completer<String?>();
        fcm.pendingToken = initialToken.future;
        final signingIn = push.onAuthChanged('alice');
        await pumpEventQueue();
        final signingOut = push.unregister();
        initialToken.complete('fcm-token-1');
        await signingIn;
        await signingOut;
        expect(calls.single.toString(), 'DELETE /api/devices/fcm-token-1');
        expect(push.registeredToken, isNull);
      },
    );

    test(
      'an earlier account lookup cannot register after an account change',
      () async {
        final initialToken = Completer<String?>();
        fcm.pendingToken = initialToken.future;
        final alice = push.onAuthChanged('alice');
        await pumpEventQueue();
        fcm.pendingToken = null;
        fcm.token = 'bob-token';
        await push.onAuthChanged('bob');
        initialToken.complete('alice-token');
        await alice;
        expect(calls, hasLength(1));
        expect(calls.single.body, {
          'token': 'bob-token',
          'platform': 'android',
        });
        expect(push.registeredToken, 'bob-token');
        await push.unregister();
        expect(calls.last.path, '/api/devices/bob-token');
      },
    );

    test(
      'a failed registration does not block the next refresh or cleanup',
      () async {
        (api, calls) = recordingApi(
          (req) =>
              req.method == 'PUT' &&
                  jsonDecode(req.body)['token'] == 'fcm-token-1'
              ? json({'error': 'unavailable'}, 503)
              : json({'ok': true}),
        );
        push.dispose();
        push = PushService(api: api, messaging: fcm, links: links);
        await push.onAuthChanged('alice');
        expect(push.registeredToken, isNull);
        fcm.refresh.add('fcm-token-2');
        await pumpEventQueue();
        expect(push.registeredToken, 'fcm-token-2');
        await push.unregister();
        expect(calls.where((c) => c.method == 'DELETE').map((c) => c.path), [
          '/api/devices/fcm-token-1',
          '/api/devices/fcm-token-2',
        ]);
      },
    );

    test('a failed refresh cancellation still cleans up and allows the next account', () async {
      final refresh = StreamController<String>(
        onCancel: () async => throw StateError('private cancellation detail'),
      );
      fcm.refreshStream = refresh.stream;
      await push.onAuthChanged('alice');
      await push.unregister();
      expect(calls.last.toString(), 'DELETE /api/devices/fcm-token-1');
      expect(push.registeredToken, isNull);
      fcm.refreshStream = null;
      fcm.token = 'fcm-token-2';
      await push.onAuthChanged('bob');
      expect(push.registeredToken, 'fcm-token-2');
      await push.unregister();
      expect(calls.last.toString(), 'DELETE /api/devices/fcm-token-2');
      await refresh.close();
    });

    test('no token (no Play services / APNs) is not an error', () async {
      fcm.token = null;
      await push.onAuthChanged('alice');
      expect(calls, isEmpty);
      await push.unregister();
      expect(calls, isEmpty);
    });

    test('asks for notification permission once', () async {
      await push.requestPermissionOnce();
      await push.requestPermissionOnce();
      expect(fcm.permissionAsks, 1);
    });

    test('a notification that launched the app queues its party', () async {
      fcm.initial = invite;
      await push.start();
      expect(links.pending.value, 'ABCDEFGH');
    });

    test('a newer tap wins even after the join flow took the code', () async {
      final launch = Completer<PushPayload?>();
      fcm.launch = launch.future;
      final started = push.start();
      fcm.opened.add(const PushPayload(partyId: 'K7Q2MXAB'));
      await pumpEventQueue();
      expect(links.take(), 'K7Q2MXAB');
      launch.complete(invite);
      await started;
      expect(links.take(), isNull);
      fcm.opened.add(invite);
      await pumpEventQueue();
      expect(links.take(), 'ABCDEFGH');
    });

    test('a newer app link survives a late launch notification', () async {
      final stream = StreamController<Uri>();
      final routed = InviteLinks(stream.stream);
      final service = PushService(api: api, messaging: fcm, links: routed);
      addTearDown(() async {
        service.dispose();
        routed.dispose();
        await stream.close();
      });
      final launch = Completer<PushPayload?>();
      fcm.launch = launch.future;
      final started = service.start();
      stream.add(Uri.parse('$host/j/K7Q2MXAB'));
      await pumpEventQueue();
      launch.complete(invite);
      await started;
      expect(routed.take(), 'K7Q2MXAB');
    });

    for (final change in ['switch accounts', 'sign out', 'dispose']) {
      test('a pending launch invite expires on $change', () async {
        fcm.token = null;
        await push.onAuthChanged('alice');
        final launch = Completer<PushPayload?>();
        fcm.launch = launch.future;
        final started = push.start();
        switch (change) {
          case 'switch accounts':
            await push.onAuthChanged('bob');
          case 'sign out':
            await push.unregister();
          case 'dispose':
            push.dispose();
        }
        launch.complete(invite);
        await started;
        expect(links.take(), isNull);
      });
    }

    test('first sign-in and an invalid tap keep the launch invite', () async {
      final launch = Completer<PushPayload?>();
      fcm.launch = launch.future;
      final started = push.start();
      fcm.opened.add(const PushPayload(partyId: 'invalid'));
      fcm.opened.add(const PushPayload(url: '$host/j/%FF'));
      await push.onAuthChanged('alice');
      await pumpEventQueue();
      launch.complete(invite);
      await started;
      expect(links.take(), 'ABCDEFGH');
    });

    test(
      'a tapped notification queues its party; others are ignored',
      () async {
        await push.start();
        fcm.opened.add(const PushPayload(type: 'other'));
        await pumpEventQueue();
        expect(links.pending.value, isNull);
        fcm.opened.add(const PushPayload(partyId: 'k7q2mxab'));
        await pumpEventQueue();
        expect(links.pending.value, 'K7Q2MXAB');
      },
    );

    test('foreground party pushes reach the banner stream', () async {
      await push.start();
      final got = <PushPayload>[];
      push.foreground.listen(got.add);
      fcm.foreground.add(const PushPayload(type: 'other'));
      fcm.foreground.add(invite);
      await pumpEventQueue();
      expect(got.map((p) => p.joinCode), ['ABCDEFGH']);
    });
  });

  group('routing into the join flow', () {
    testWidgets('tapping a notification opens the join screen', (tester) async {
      final fcm = FakeMessaging();
      final links = InviteLinks(const Stream.empty());
      final api = fakeApi(partyRoutes);
      final push = PushService(api: api, messaging: fcm, links: links);
      addTearDown(() {
        push.dispose();
        links.dispose();
      });
      await tester.pumpWidget(
        app(
          await testPrefs(),
          InviteLinkJoiner(
            links: links,
            api: api,
            child: const Scaffold(body: Text('home')),
          ),
        ),
      );
      await push.start();
      fcm.opened.add(invite);
      await tester.pumpAndSettle();
      expect(find.byType(JoinPartyScreen), findsOneWidget);
      expect(find.textContaining('Dune'), findsWidgets);
    });

    testWidgets('a foreground push shows a banner whose Join opens the room', (
      tester,
    ) async {
      final messages = StreamController<PushPayload>.broadcast();
      final links = InviteLinks(const Stream.empty());
      addTearDown(() {
        messages.close();
        links.dispose();
      });
      final api = fakeApi(partyRoutes);
      await tester.pumpWidget(
        app(
          await testPrefs(),
          InviteLinkJoiner(
            links: links,
            api: api,
            child: PushBanner(
              messages: messages.stream,
              links: links,
              child: const Scaffold(body: Text('home')),
            ),
          ),
        ),
      );
      messages.add(invite);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        find.text('You’re invited to a watch party\nOpen Yapcorn to join.'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Bob invited you to watch Dune'),
        findsNothing,
      );
      expect(find.byType(JoinPartyScreen), findsNothing);
      await tester.tap(find.text('Join'));
      await tester.pumpAndSettle();
      expect(find.byType(JoinPartyScreen), findsOneWidget);
    });
  });

  group('Invite friends', () {
    Map<String, Object?> friendsJson() => {
      'code': 'K7Q2MXA',
      'friends': [
        {
          'id': 'u1',
          'name': 'Aarav',
          'image': null,
          'presence': {
            'state': 'watching',
            'partyId': 'ABCDEFGH',
            'partyTitle': 'Dune',
            'since': 0,
          },
        },
        {
          'id': 'u2',
          'name': 'Priya',
          'image': null,
          'presence': {'state': 'offline', 'lastSeenAt': null},
        },
        {
          'id': 'u3',
          'name': 'Rohan',
          'image': null,
          'presence': {'state': 'offline', 'lastSeenAt': null},
        },
      ],
      'incoming': [],
      'outgoing': [],
    };

    Future<List<Call>> mount(
      WidgetTester tester, {
      http.Response Function()? onInvite,
      Map<String, Object?>? friends,
    }) async {
      tester.view.physicalSize = phone * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final (api, calls) = recordingApi((req) {
        if (req.method == 'GET' && req.url.path == '/api/friends') {
          return json(friends ?? friendsJson());
        }
        if (req.method == 'POST' &&
            req.url.path == '/api/parties/ABCDEFGH/invite') {
          return onInvite?.call() ??
              json({
                'invited':
                    ((jsonDecode(req.body) as Map)['userIds'] as List).length,
              });
        }
        return http.Response('not found', 404);
      });
      await tester.pumpWidget(
        app(
          await testPrefs(),
          Scaffold(
            body: InviteSheet(code: 'ABCDEFGH', title: 'Dune', api: api),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return calls;
    }

    testWidgets('lists friends and sends the checked ones', (tester) async {
      final calls = await mount(tester);
      expect(find.text('Invite friends'), findsOneWidget);
      expect(find.text('Aarav'), findsOneWidget);
      expect(find.text('Priya'), findsOneWidget);
      expect(find.text('Rohan'), findsOneWidget);
      // Aarav is already in this room: shown, but can't be picked.
      expect(find.text('In this room'), findsOneWidget);
      final aarav = tester.widget<CheckboxListTile>(
        find.byKey(const ValueKey('invite-u1')),
      );
      expect(aarav.onChanged, isNull);

      // Nothing picked: the button is off.
      await tester.tap(find.text('Send invite'));
      await tester.pump();
      expect(calls.where((c) => c.method == 'POST'), isEmpty);

      await tester.tap(find.text('Priya'));
      await tester.tap(find.text('Rohan'));
      await tester.pump();
      await tester.tap(find.text('Send invites to 2 friends'));
      await tester.pumpAndSettle();
      final post = calls.singleWhere((c) => c.method == 'POST');
      expect(post.path, '/api/parties/ABCDEFGH/invite');
      expect(post.body, {
        'userIds': ['u2', 'u3'],
      });
      expect(
        find.text('Invites requested for 2 friends. Delivery isn’t confirmed.'),
        findsOneWidget,
      );
      expect(find.text('Invite requested'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('one accepted invite does not claim notification delivery', (
      tester,
    ) async {
      await mount(tester);
      await tester.tap(find.text('Priya'));
      await tester.pump();
      await tester.tap(find.text('Send invite to 1 friend'));
      await tester.pumpAndSettle();
      expect(
        find.text('Invite requested. Delivery isn’t confirmed.'),
        findsOneWidget,
      );
      expect(find.text('Invite requested'), findsOneWidget);
    });

    testWidgets(
      'a timed-out invite keeps selection without retrying or claiming delivery',
      (tester) async {
        final calls = await mount(
          tester,
          onInvite: () => throw ApiTimeoutException(),
        );
        await tester.tap(find.text('Priya'));
        await tester.pump();
        await tester.tap(find.text('Send invite to 1 friend'));
        await tester.pumpAndSettle();
        expect(
          find.text(
            'Couldn’t confirm the invite. Check with your friend or share the room link.',
          ),
          findsOneWidget,
        );
        final selected = tester.widget<CheckboxListTile>(
          find.byKey(const ValueKey('invite-u2')),
        );
        expect(selected.value, isTrue);
        expect(selected.onChanged, isNotNull);
        expect(find.text('Invite requested'), findsNothing);
        expect(calls.where((call) => call.method == 'POST'), hasLength(1));
        await tester.pump(const Duration(seconds: 10));
        expect(calls.where((call) => call.method == 'POST'), hasLength(1));
      },
    );

    testWidgets('shows why an invite failed', (tester) async {
      await mount(tester, onInvite: () => json({'error': 'rate_limited'}, 429));
      await tester.tap(find.text('Priya'));
      await tester.pump();
      await tester.tap(find.text('Send invite to 1 friend'));
      await tester.pumpAndSettle();
      expect(find.textContaining('a lot of invites'), findsOneWidget);
    });

    testWidgets('no friends yet points to the Friends tab', (tester) async {
      await mount(
        tester,
        friends: {'code': 'K7Q2MXA', 'friends': [], 'incoming': []},
      );
      expect(find.textContaining('Add friends on the Friends tab'), findsOne);
      expect(find.text('Send invite'), findsNothing);
    });

    test('error messages', () {
      String msg(int status, String code) =>
          inviteErrorMessage(ApiException(status, jsonEncode({'error': code})));
      expect(msg(403, 'not_friends'), contains('friends list'));
      expect(msg(410, 'party_ended'), contains('ended'));
      expect(msg(403, 'not_in_party'), contains('Join the room'));
      expect(
        inviteErrorMessage(ApiException(500, 'oops')),
        contains('Try again'),
      );
    });

    testWidgets('the sheet without an API has no friends section', (
      tester,
    ) async {
      tester.view.physicalSize = phone * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        app(
          await testPrefs(),
          const Scaffold(body: InviteSheet(code: 'ABCDEFGH')),
        ),
      );
      expect(find.text('Invite friends'), findsNothing);
    });
  });
}
