import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/auth/auth_service.dart';
import 'package:watch_party/home/welcome_screen.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/profile/profile_screen.dart';
import 'package:watch_party/safety/block_list.dart';
import 'package:watch_party/safety/blocked_people_screen.dart';
import 'package:watch_party/safety/people_sheet.dart';
import 'package:watch_party/safety/person_sheet.dart';
import 'package:watch_party/safety/report_sheet.dart';
import 'package:watch_party/safety/room_closed_view.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'support/harness.dart';
import 'support/screens.dart';

class _Sink implements WebSocketSink {
  @override
  void add(Object? data) {}
  @override
  Future close([int? closeCode, String? closeReason]) async {}
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Channel implements WebSocketChannel {
  final incoming = StreamController<dynamic>();
  @override
  final WebSocketSink sink = _Sink();
  @override
  int? closeCode;
  @override
  Stream get stream => incoming.stream;
  @override
  Future<void> get ready async {}
  void push(Map<String, Object?> msg) => incoming.add(jsonEncode(msg));
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

const _asha = Member(id: 'asha', name: 'Asha');
const _ravi = Member(id: 'ravi', name: 'Ravi');
const _mina = Member(id: 'mina', name: 'Mina');

/// Records each request; [status] decides the answer.
(ApiClient, List<(String, Object?)>) _recorder({
  int Function(http.Request)? status,
  Object? body,
}) {
  final calls = <(String, Object?)>[];
  final api = ApiClient(
    token: () async => 'token',
    base: Uri.parse('http://test'),
    httpClient: MockClient((r) async {
      calls.add((
        '${r.method} ${r.url.path}',
        r.body.isEmpty ? null : jsonDecode(r.body),
      ));
      return http.Response(jsonEncode(body ?? {}), status?.call(r) ?? 200);
    }),
  );
  return (api, calls);
}

class _User extends Fake implements User {
  _User({this.deleteFails = false});
  final bool deleteFails;
  final log = <String>[];
  @override
  bool get isAnonymous => true;
  @override
  String get uid => 'guest';
  @override
  String? get displayName => 'Guest';
  @override
  String? get email => null;
  @override
  Future<void> updateDisplayName(String? name) async => log.add('name $name');
  @override
  Future<void> delete() async {
    log.add('delete');
    if (deleteFails) {
      throw FirebaseAuthException(code: 'requires-recent-login');
    }
  }
}

class _Firebase extends Fake implements FirebaseAuth {
  _Firebase(this.user) : currentUser = user;
  final _User user;
  @override
  User? currentUser;
  @override
  Stream<User?> userChanges() => const Stream.empty();
  @override
  Future<void> signOut() async {
    user.log.add('sign out');
    currentUser = null;
  }
}

void main() {
  group('a room closed to you', () {
    for (final reason in RoomClosure.values) {
      test('$reason stops the client for good', () async {
        for (final viaMessage in [true, false]) {
          final opened = <_Channel>[];
          final client = PartyClient(
            uri: () async => Uri.parse('ws://test'),
            connect: (_) {
              opened.add(_Channel());
              return opened.last;
            },
          );
          client.start();
          await pumpEventQueue();
          if (viaMessage) {
            opened.single.push({'t': 'err', 'code': reason.code, 'msg': ''});
          } else {
            opened.single.closeCode = reason.closeCode;
            unawaited(opened.single.incoming.close());
          }
          await pumpEventQueue();
          expect(client.closure, reason);
          expect(client.currentStatus, ConnectionStatus.closed);
          client.start();
          await pumpEventQueue();
          expect(opened, hasLength(1));
          await client.close();
        }
      });
    }

    test('a ticket for an ended or hidden room does not retry', () async {
      for (final (status, reason) in [
        (410, RoomClosure.ended),
        (404, RoomClosure.unavailable),
      ]) {
        final (api, calls) = _recorder(status: (_) => status);
        final client = PartyClient(uri: () => api.partySocketUri('K7Q2MXAB'));
        client.start();
        await pumpEventQueue();
        expect(client.closure, reason);
        expect(client.currentStatus, ConnectionStatus.closed);
        expect(calls, hasLength(1));
        await client.close();
      }
    });

    testWidgets('each reason has its own page', (tester) async {
      for (final (reason, text) in [
        (RoomClosure.removed, 'You were removed from this room'),
        (RoomClosure.ended, 'This room has ended'),
        (RoomClosure.unavailable, 'This room isn’t available'),
      ]) {
        await tester.pumpWidget(
          app(await testPrefs(), RoomClosedView(reason: reason, title: 'Heat')),
        );
        expect(find.text(text), findsOneWidget);
      }
    });
  });

  group('a session', () {
    late _Channel channel;
    late PartySession session;
    setUp(() async {
      session = PartySession(
        'K7Q2MXAB',
        PartyClient(
          uri: () async => Uri.parse('ws://test'),
          connect: (_) => channel = _Channel(),
        ),
      );
      await pumpEventQueue();
    });
    tearDown(() => session.dispose());

    Future<void> chat(String id, String from) async {
      channel.push({
        't': 'chat',
        'id': id,
        'from': {'id': from, 'name': from},
        'text': id,
        'at': 1,
      });
      await pumpEventQueue();
    }

    test('hides what blocked people wrote and send', () async {
      final emoji = <String>[];
      final sub = session.reactions.listen((r) => emoji.add(r.from));
      addTearDown(sub.cancel);
      await chat('before', 'ravi');
      await chat('mine', 'asha');
      session.hidePeople({'ravi'});
      expect(session.chat.map((m) => m.id), ['mine']);
      await chat('after', 'ravi');
      for (final from in ['ravi', 'asha']) {
        channel.push({'t': 'react', 'from': from, 'e': '🔥', 'at': 1});
      }
      await pumpEventQueue();
      expect(session.chat.map((m) => m.id), ['mine']);
      expect(emoji, ['asha']);
      session.hidePeople({});
      await chat('later', 'ravi');
      expect(session.chat.map((m) => m.id), ['mine', 'later']);
    });
  });

  test('only the creator or the remote holder can remove people', () {
    final s = FakeSession();
    addTearDown(s.dispose);
    void as(Member me, String host) =>
        s.show(members: const [_asha, _ravi, _mina], me: me, host: host);
    as(_asha, 'ravi');
    expect(s.canRemove('ravi'), isFalse, reason: 'older server');
    s.creatorId = 'asha';
    expect(s.canRemove('ravi'), isTrue);
    expect(s.canRemove('asha'), isFalse);
    as(_ravi, 'ravi');
    expect(s.canRemove('mina'), isTrue);
    expect(s.canRemove('asha'), isFalse);
    as(_mina, 'ravi');
    expect(s.canRemove('ravi'), isFalse);
  });

  testWidgets('a report needs a reason and sends the message', (tester) async {
    final (api, calls) = _recorder(status: (_) => 201);
    await tester.pumpWidget(
      app(
        await testPrefs(),
        Scaffold(
          body: ReportSheet(
            api: api,
            person: _ravi,
            roomCode: 'K7Q2MXAB',
            message: 'nasty words',
          ),
        ),
      ),
    );
    Future<void> tap(String text) async {
      await tester.ensureVisible(find.text(text));
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
    }

    await tap('Send report');
    expect(find.text('Choose a reason first'), findsOneWidget);
    expect(calls, isEmpty);
    await tap('A child may be at risk');
    expect(find.textContaining('local police'), findsOneWidget);
    await tester.ensureVisible(find.byType(TextField));
    await tester.enterText(find.byType(TextField), ' It kept going ');
    await tap('Send report');
    expect(calls.single.$1, 'POST /api/reports');
    expect(calls.single.$2, {
      'userId': 'ravi',
      'reason': 'child_safety',
      'details': 'It kept going',
      'partyId': 'K7Q2MXAB',
      'message': 'nasty words',
    });
  });

  testWidgets('blocking asks first, then offers to undo', (tester) async {
    final (api, calls) = _recorder(
      status: (r) => r.method == 'DELETE' ? 204 : 200,
    );
    final blocks = BlockList(api);
    addTearDown(blocks.dispose);
    await tester.pumpWidget(
      app(
        await testPrefs(),
        Scaffold(
          body: PersonSheet(
            api: api,
            blocks: blocks,
            person: _ravi,
            roomCode: 'K7Q2MXAB',
            canRemove: () => true,
          ),
        ),
      ),
    );
    expect(find.text('Report this message'), findsNothing);
    await tester.tap(find.text('Block Ravi'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    await tester.tap(find.text('Block Ravi'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Block'));
    await tester.pumpAndSettle();
    expect(calls.single.$1, 'PUT /api/blocks/ravi');
    expect(calls.single.$2, {'partyId': 'K7Q2MXAB'});
    expect(blocks.ids, {'ravi'});
    await tester.tap(find.text('Unblock Ravi'));
    await tester.pumpAndSettle();
    expect(blocks.ids, isEmpty);
    await tester.tap(find.text('Remove from room'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(calls.last.$1, 'POST /api/parties/K7Q2MXAB/remove');
    expect(find.text('Ravi was removed.'), findsOneWidget);
    expect(find.text('Remove from room'), findsNothing);
  });

  testWidgets('typing report details scrolls them above the keyboard', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      app(await testPrefs(), const Scaffold(body: Text('Room'))),
    );
    unawaited(
      showModalBottomSheet<void>(
        context: tester.element(find.text('Room')),
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => ReportSheet(api: fakeApi(), person: _ravi),
      ),
    );
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    await tester.ensureVisible(field);
    await tester.pumpAndSettle();
    await tester.tap(field);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(find.byType(EditableText).hitTestable(), findsOneWidget);
    expect(
      tester.getBottomLeft(find.byType(EditableText)).dy,
      lessThanOrEqualTo(400),
    );
    expect(tester.takeException(), isNull);
  });

  test(
    'repeats a change once when the connection drops, but not a POST',
    () async {
      final sent = <String>[];
      final api = ApiClient(
        token: () async => 'token',
        base: Uri.parse('http://test'),
        httpClient: MockClient((r) async {
          sent.add(r.method);
          if (sent.length == 1) throw http.ClientException('closed');
          return http.Response('', 201);
        }),
      );
      await api.blockPerson('ravi');
      expect(sent, ['PUT', 'PUT']);
      sent.clear();
      await expectLater(
        api.report('ravi', reason: 'spam'),
        throwsA(isA<http.ClientException>()),
      );
      expect(sent, ['POST']);
    },
  );

  testWidgets('only the creator can end the room', (tester) async {
    final (api, calls) = _recorder(status: (_) => 204);
    final blocks = BlockList(api);
    addTearDown(blocks.dispose);
    final session = FakeSession()..creatorId = 'asha';
    addTearDown(session.dispose);
    session.show(members: const [_asha, _ravi], me: _ravi, host: 'ravi');
    Member? tapped;
    await tester.pumpWidget(
      app(
        await testPrefs(),
        Scaffold(
          body: PeopleSheet(
            api: api,
            session: session,
            blocks: blocks,
            onPerson: (m) => tapped = m,
          ),
        ),
      ),
    );
    expect(find.text('End room for everyone'), findsNothing);
    await tester.tap(find.text('Ravi (you)'));
    expect(tapped, isNull);
    await tester.tap(find.text('Asha'));
    expect(tapped?.id, 'asha');
    session.show(members: const [_asha, _ravi], me: _asha, host: 'ravi');
    await tester.pump();
    await tester.tap(find.text('End room for everyone'));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    await tester.tap(find.text('End room'));
    await tester.pumpAndSettle();
    expect(calls.single.$1, 'POST /api/parties/K7Q2MXAB/end');
  });

  testWidgets('blocked people can be unblocked', (tester) async {
    final (api, calls) = _recorder(
      status: (r) => r.method == 'DELETE' ? 204 : 200,
      body: {
        'blocked': [
          {'id': 'ravi', 'name': 'Ravi', 'image': null},
        ],
      },
    );
    await tester.pumpWidget(
      app(await testPrefs(), BlockedPeopleScreen(api: api)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unblock'));
    await tester.pumpAndSettle();
    expect(calls.last.$1, 'DELETE /api/blocks/ravi');
    expect(find.text('You haven’t blocked anyone.'), findsOneWidget);
  });

  testWidgets('the room offers safety tools on a small phone', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(await figmaScreens()['room_companion']!());
    final room = tester.widget<RoomView>(find.byType(RoomView));
    var opened = 0;
    await tester.pumpWidget(
      app(
        await testPrefs(),
        RoomView(
          session: room.session,
          title: room.title,
          app: room.app,
          health: room.health,
          player: room.player,
          voice: room.voice,
          events: room.events,
          chatInput: room.chatInput,
          videoInput: room.videoInput,
          onSend: room.onSend,
          onLoadVideo: room.onLoadVideo,
          onResync: room.onResync,
          onStats: room.onStats,
          onInvite: room.onInvite,
          onPassRemote: room.onPassRemote,
          onPeople: () => opened++,
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    final button = find.byTooltip('People and safety');
    // The same size as the buttons beside it.
    expect(
      tester.getSize(button),
      tester.getSize(find.byTooltip('Invite friends')),
    );
    await tester.tap(button);
    expect(opened, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the terms come before either way to sign in', (tester) async {
    await tester.pumpWidget(
      app(
        await testPrefs(),
        WelcomeScreen(
          auth: AuthService(auth: _Firebase(_User())..currentUser = null),
          api: fakeApi(),
        ),
      ),
    );
    final terms = tester.getTopLeft(find.textContaining('18 or over')).dy;
    expect(
      terms,
      lessThan(tester.getTopLeft(find.text('Continue with Google')).dy),
    );
    expect(find.text('Read the Terms'), findsOneWidget);
    expect(find.text('Read the Privacy Policy'), findsOneWidget);
  });

  group('deleting an account', () {
    test('erases the server first, then the sign-in record', () async {
      final user = _User();
      final auth = AuthService(auth: _Firebase(user))
        ..beforeSignOut = () async => user.log.add('clear phone');
      expect(
        await auth.deleteAccount(() async => user.log.add('erase')),
        isTrue,
      );
      expect(user.log, ['erase', 'clear phone', 'delete', 'sign out']);
    });

    test('changes nothing on the phone when the server fails', () async {
      final user = _User();
      final auth = AuthService(auth: _Firebase(user))
        ..beforeSignOut = () async => user.log.add('clear phone');
      await expectLater(
        auth.deleteAccount(() async => throw ApiException(500, '')),
        throwsA(isA<ApiException>()),
      );
      expect(user.log, isEmpty);
      expect(auth.user, isNotNull);
    });

    test('says so when the sign-in record stays', () async {
      final user = _User(deleteFails: true);
      final auth = AuthService(auth: _Firebase(user));
      expect(await auth.deleteAccount(() async {}), isFalse);
      expect(user.log, ['delete', 'name null', 'sign out']);
    });

    test('repeats while the server has more to erase', () async {
      var n = 0;
      final (api, calls) = _recorder(status: (_) => ++n < 3 ? 202 : 204);
      await api.deleteAccount();
      expect(calls.map((c) => c.$1), List.filled(3, 'DELETE /api/me'));
    });

    testWidgets('asks first in the profile', (tester) async {
      final user = _User();
      final (api, calls) = _recorder(status: (_) => 204);
      await tester.pumpWidget(
        app(await testPrefs(), const Scaffold(body: Text('Home'))),
      );
      unawaited(
        Navigator.of(tester.element(find.text('Home'))).push(
          MaterialPageRoute<void>(
            builder: (_) => ProfileScreen(
              auth: AuthService(auth: _Firebase(user)),
              api: api,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> open() async {
        await tester.scrollUntilVisible(find.text('Delete account'), 200);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete account'));
        await tester.pumpAndSettle();
      }

      await open();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      await open();
      await tester.tap(find.text('Delete account').last);
      await tester.pumpAndSettle();
      expect(calls.single.$1, 'DELETE /api/me');
      expect(user.log, ['delete', 'sign out']);
      expect(find.byType(ProfileScreen), findsNothing);
      expect(find.text('Your account is deleted.'), findsOneWidget);
    });
  });
}
