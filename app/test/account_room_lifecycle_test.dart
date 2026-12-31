import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/party/create_party_screen.dart';
import 'package:watch_party/ui/glass.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/auth/auth_service.dart';
import 'package:watch_party/home/welcome_screen.dart';
import 'package:watch_party/profile/profile_screen.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/party/join_party_screen.dart';
import 'package:watch_party/safety/room_closed_view.dart';
import 'package:watch_party/shell/app_shell.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import 'support/harness.dart';

class _Client extends PartyClient {
  _Client() : super(uri: () async => Uri.parse('ws://test'));
  final incoming = StreamController<ServerMessage>.broadcast(sync: true);
  final statuses = StreamController<ConnectionStatus>.broadcast(sync: true);
  int closes = 0;
  final sent = <Map<String, Object?>>[];
  @override
  ConnectionStatus currentStatus = ConnectionStatus.connected;
  @override
  Stream<ServerMessage> get messages => incoming.stream;
  @override
  Stream<ConnectionStatus> get status => statuses.stream;
  @override
  void start() => statuses.add(currentStatus);
  @override
  void send(Map<String, Object?> message) => sent.add(message);
  @override
  Future<void> close() async {
    closes++;
    await super.close();
  }

  void report(ConnectionStatus status) {
    currentStatus = status;
    statuses.add(status);
  }

  @override
  RoomClosure? closure;
  void shut(RoomClosure reason) {
    closure = reason;
    report(ConnectionStatus.closed);
  }

  static const me = Member(id: 'me', name: 'Me');
  static const guest = Member(id: 'guest', name: 'Guest');
  void welcome({String host = 'me'}) => incoming.add(
    Welcome(
      you: me,
      host: host,
      members: const [me, guest],
      state: PlaybackState.empty,
      serverNow: 0,
    ),
  );
}

class _Player implements YoutubePlayerController {
  @override
  YoutubePlayerValue get value => YoutubePlayerValue();
  @override
  Stream<YoutubeVideoState> get videoStateStream => const Stream.empty();
  @override
  Stream<YoutubePlayerValue> get stream => const Stream.empty();
  @override
  Future<void> close() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _User implements User {
  _User(this.uid);
  @override
  final String uid;
  @override
  String get displayName => 'Synthetic A';
  @override
  String get email => 'a@example.test';
  @override
  bool get isAnonymous => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Firebase extends Fake implements FirebaseAuth {
  @override
  User? currentUser = _User('me');
  final changes = StreamController<User?>.broadcast(sync: true);
  @override
  Stream<User?> userChanges() => changes.stream;
  @override
  Stream<User?> authStateChanges() => changes.stream;
  bool failSignOut = false;
  void change(String? uid) {
    currentUser = uid == null ? null : _User(uid);
    changes.add(currentUser);
  }

  @override
  Future<void> signOut() async {
    if (failSignOut) throw StateError('synthetic failure');
    change(null);
  }
}

class _RoomNavigator extends Navigator {
  const _RoomNavigator({
    required this.clients,
    required super.onGenerateRoute,
    this.beforeRoomBuild,
  });
  final VoidCallback? beforeRoomBuild;
  final List<_Client> clients;
  @override
  NavigatorState createState() => _RoomNavigatorState();
}

class _RoomNavigatorState extends NavigatorState {
  bool interceptedRoom = false;
  @override
  Future<T?> pushReplacement<T extends Object?, TO extends Object?>(
    Route<T> newRoute, {
    TO? result,
  }) {
    final original = newRoute as MaterialPageRoute<T>;
    (widget as _RoomNavigator).beforeRoomBuild?.call();
    return super.pushReplacement<T, TO>(
      MaterialPageRoute<T>(
        builder: (context) {
          final incoming = original.builder(context);
          if (incoming is! PartyScreen) return incoming;
          interceptedRoom = true;
          final room = incoming;
          return PartyScreen.testing(
            api: room.api,
            code: room.code,
            title: room.title,
            app: room.app,
            initialVideoId: room.initialVideoId,
            initialTitle: room.initialTitle,
            chatOn: room.chatOn,
            voiceOn: room.voiceOn,
            clientFactory: () {
              final client = _Client();
              (widget as _RoomNavigator).clients.add(client);
              return client;
            },
            playerFactory: _Player.new,
            playerBuilder: (_) => const SizedBox.shrink(),
          );
        },
      ),
      result: result,
    );
  }
}

Future<void> frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump();
}

Future<void> closeExpired(WidgetTester tester) async {
  final notice = find.text(
    'Your account changed. Reopen the room to continue.',
  );
  expect(notice, findsOneWidget);
  expect(
    find.ancestor(of: notice, matching: find.byType(Material)),
    findsWidgets,
  );
  await tester.tap(find.widgetWithText(TextButton, 'Close'));
  await frames(tester);
  expect(notice, findsNothing);
}

void main() {
  Future<void> enter(WidgetTester tester) async {
    await tester.tap(find.text('Join with code').hitTestable());
    await frames(tester);
    await tester.enterText(
      find
          .descendant(
            of: find.byType(BottomSheet),
            matching: find.byType(TextField),
          )
          .last,
      'ABCDEFGH',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await frames(tester);
    expect(find.byType(JoinPartyScreen), findsOneWidget);
  }

  for (final (reason, kept) in [
    (RoomClosure.removed, false),
    (RoomClosure.ended, false),
    (RoomClosure.unavailable, true),
  ]) {
    testWidgets('a room closed as ${reason.name} is '
        '${kept ? 'kept in' : 'taken off'} recent rooms', (tester) async {
      final prefs = await testPrefs();
      await prefs.rememberRoom('ABCDEFGH', 'Fixture');
      await prefs.rememberRoom('K7Q2MXAB', 'Other room');
      final client = _Client();
      await tester.pumpWidget(
        app(
          prefs,
          PartyScreen.testing(
            api: ApiClient(
              base: Uri.parse('http://fixture'),
              token: () async => 'synthetic',
              httpClient: MockClient(
                (_) async => http.Response('{"enabled":false}', 200),
              ),
            ),
            code: 'ABCDEFGH',
            title: 'Fixture',
            clientFactory: () => client,
            playerFactory: _Player.new,
            playerBuilder: (_) => const SizedBox.shrink(),
          ),
        ),
      );
      await frames(tester);
      client.welcome();
      await tester.pump();
      client.shut(reason);
      await frames(tester);
      expect(find.byType(RoomClosedView), findsOneWidget);
      expect(prefs.recentRooms.map((r) => r.code), [
        'K7Q2MXAB',
        if (kept) 'ABCDEFGH',
      ]);
      await tester.pumpWidget(const SizedBox());
      await frames(tester);
    });
  }

  for (final fails in [false, true]) {
    for (final alreadyOpen in [false, true]) {
      testWidgets(
        'sign-out fails=$fails alreadyOpen=$alreadyOpen blocks stale rooms',
        (tester) async {
          tester.view.physicalSize = const Size(1000, 1800);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final prefs = await testPrefs();
          await prefs.bindAccount('me');
          await prefs.rememberRoom('ABCDEFGH', 'Old shortcut');
          final firebase = _Firebase()..failSignOut = fails;
          final auth = AuthService(auth: firebase);
          final cleanup = Completer<void>();
          var started = false;
          auth.beforeSignOut = () async {
            await prefs.bindAccount(null);
            started = true;
            await cleanup.future;
          };
          final binding = auth.changes.listen(
            (user) => unawaited(prefs.bindAccount(user?.uid)),
          );
          final clients = <_Client>[];
          final api = fakeApi({
            'GET /api/me': {
              'id': 'me',
              'name': 'Synthetic A',
              'friendCode': 'AAAAAAA',
            },
            'GET /api/voice': {'enabled': false},
            'GET /api/parties/ABCDEFGH': {
              'id': 'ABCDEFGH',
              'title': 'Fixture room',
              'hostUserId': 'me',
              'chatOn': true,
              'voiceOn': false,
            },
          });
          try {
            await tester.pumpWidget(
              app(
                prefs,
                _RoomNavigator(
                  clients: clients,
                  onGenerateRoute: (_) => MaterialPageRoute<void>(
                    builder: (_) => AppShell(auth: auth, api: api),
                  ),
                ),
              ),
            );
            await frames(tester);
            RoomView? oldRoom;
            if (alreadyOpen) {
              await enter(tester);
              await tester.tap(find.text('Join watch room'));
              await frames(tester);
              clients.single.welcome();
              await tester.pump();
              oldRoom = tester.widget<RoomView>(find.byType(RoomView));
              expect(oldRoom.session.ready, isTrue);
              // Open the real settings route over the already joined room.
              unawaited(
                Navigator.of(tester.element(find.byType(RoomView))).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ProfileScreen(auth: auth, api: api),
                  ),
                ),
              );
            } else {
              await tester.tap(
                find.byTooltip('Profile & settings').hitTestable().first,
              );
            }
            await frames(tester);
            await tester.ensureVisible(find.text('Sign out').last);
            await tester.tap(find.text('Sign out').hitTestable().last);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 100));
            expect(started, isTrue);
            expect(auth.user?.uid, 'me');
            if (oldRoom != null) {
              expect(oldRoom.session.ready, isFalse);
              oldRoom.onSend();
              oldRoom.onInvite();
              oldRoom.onPassRemote();
              oldRoom.session.sendChat('stale');
              oldRoom.session.play(0);
              clients.single.welcome();
              await tester.pump();
              expect(oldRoom.session.ready, isFalse);
              expect(clients.single.sent, isEmpty);
            }
            await tester.tap(find.byTooltip('Back').hitTestable().first);
            await frames(tester);
            if (alreadyOpen) {
              expect(find.byType(RoomView), findsNothing);
              expect(clients.single.closes, 1);
              expect(
                find.text('Your account changed. Reopen the room to join.'),
                findsOneWidget,
              );
              await tester.tap(find.byTooltip('Back').hitTestable().first);
              await frames(tester);
            }
            expect(find.byType(ProfileScreen), findsNothing);
            await enter(tester);
            expect(find.text('Join watch room'), findsNothing);
            expect(
              find.text('Your account changed. Reopen the invite to join.'),
              findsOneWidget,
            );
            expect(clients, hasLength(alreadyOpen ? 1 : 0));
            cleanup.complete();
            await frames(tester);
            expect(auth.user?.uid, fails ? 'me' : null);
            expect(find.text('Join watch room'), findsNothing);
            await tester.tap(find.byTooltip('Back').hitTestable().first);
            await frames(tester);
            if (fails) {
              // A failed logout permits a fresh entry, never revival of old state.
              await enter(tester);
              await tester.tap(find.text('Join watch room'));
              await frames(tester);
              clients.last.welcome();
              await tester.pump();
              expect(
                tester.widget<RoomView>(find.byType(RoomView)).session.ready,
                isTrue,
              );
              expect(clients, hasLength(alreadyOpen ? 2 : 1));
            } else {
              expect(
                find.byType(WelcomeScreen, skipOffstage: false),
                findsOneWidget,
              );
              expect(find.byType(RoomView), findsNothing);
            }
            expect(tester.takeException(), isNull);
          } finally {
            if (!cleanup.isCompleted) cleanup.complete();
            await frames(tester);
            await tester.pumpWidget(const SizedBox.shrink());
            unawaited(binding.cancel());
            await frames(tester);
            unawaited(firebase.changes.close());
            for (final client in clients) {
              unawaited(client.incoming.close());
              unawaited(client.statuses.close());
            }
          }
        },
      );
    }
  }

  testWidgets(
    'completed Profile sign-out preserves an unrelated covering dialog',
    (tester) async {
      final prefs = await testPrefs();
      await prefs.bindAccount('me');
      final firebase = _Firebase();
      final auth = AuthService(auth: firebase);
      final cleanup = Completer<void>();
      auth.beforeSignOut = () async {
        await prefs.bindAccount(null);
        await cleanup.future;
      };
      try {
        await tester.pumpWidget(
          app(
            prefs,
            Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ProfileScreen(auth: auth, api: fakeApi()),
                    ),
                  ),
                  child: const Text('Open Profile'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open Profile'));
        await frames(tester);
        await tester.scrollUntilVisible(find.text('Sign out'), 300);
        await tester.tap(find.text('Sign out'));
        await tester.pump();
        final context = tester.element(find.byType(ProfileScreen));
        unawaited(
          showDialog<void>(
            context: context,
            builder: (_) => const AlertDialog(title: Text('Unrelated cover')),
          ),
        );
        await frames(tester);
        cleanup.complete();
        await frames(tester);
        expect(auth.user, isNull);
        expect(find.text('Unrelated cover'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        if (!cleanup.isCompleted) cleanup.complete();
        await frames(tester);
        await tester.pumpWidget(const SizedBox.shrink());
        await frames(tester);
        unawaited(firebase.changes.close());
      }
    },
  );

  for (final transition in ['refresh', 'signout', 'A-B-A']) {
    testWidgets(
      'room account generation handles $transition without popping cover',
      (tester) async {
        final prefs = await testPrefs();
        await prefs.bindAccount('me');
        final firebase = _Firebase();
        final auth = AuthService(auth: firebase);
        final binding = auth.changes.listen(
          (user) => unawaited(prefs.bindAccount(user?.uid)),
        );
        final client = _Client();
        try {
          await tester.pumpWidget(
            app(
              prefs,
              PartyScreen.testing(
                api: fakeApi({
                  'GET /api/voice': {'enabled': false},
                }),
                code: 'ABCDEFGH',
                title: 'Fixture',
                clientFactory: () => client,
                playerFactory: _Player.new,
                playerBuilder: (_) => const SizedBox.shrink(),
              ),
            ),
          );
          client.welcome();
          await tester.pump();
          final room = tester.widget<RoomView>(find.byType(RoomView));
          client.incoming.add(
            const ChatReceived(
              ChatMessage(
                id: 'prior',
                from: _Client.guest,
                text: 'Transcript fixture',
                at: 0,
              ),
            ),
          );
          await tester.pump();
          expect(find.text('Transcript fixture'), findsOneWidget);
          if (transition == 'refresh') {
            room.chatInput.text = 'Uncertain fixture';
            room.onSend();
          }
          room.chatInput.text = 'Keep draft';
          final context = tester.element(find.byType(RoomView));
          unawaited(
            showDialog<void>(
              context: context,
              builder: (_) => const AlertDialog(title: Text('Unrelated cover')),
            ),
          );
          await tester.pumpAndSettle();
          if (transition == 'refresh') {
            firebase.change('me');
          } else if (transition == 'signout') {
            firebase.change(null);
          } else {
            firebase.change('other');
            firebase.change('me');
          }
          // Exercise retained callbacks before a rebuild and after teardown.
          if (transition != 'refresh') {
            room.onSend();
            room.onInvite();
            room.onPassRemote();
            room.session.react('heart');
            expect(client.sent, isEmpty);
          }
          await tester.pumpAndSettle();
          expect(find.text('Unrelated cover'), findsOneWidget);
          expect(client.closes, transition == 'refresh' ? 0 : 1);
          if (transition == 'refresh') {
            expect(room.session.ready, isTrue);
            expect(room.chatInput.text, 'Keep draft');
            client.report(ConnectionStatus.reconnecting);
            client.report(ConnectionStatus.connected);
            client.welcome();
            await tester.pump();
            expect(room.session.ready, isTrue);
            expect(room.chatInput.text, 'Keep draft');
            expect(
              room.session.chat.where((m) => m.id == 'prior'),
              hasLength(1),
            );
            Navigator.of(tester.element(find.text('Unrelated cover'))).pop();
            await tester.pumpAndSettle();
            room.chatInput.clear();
            tester.widget<RoomView>(find.byType(RoomView)).onReviewChat!();
            await tester.pumpAndSettle();
            expect(find.byType(SelectableText), findsOneWidget);
            await tester.tap(find.widgetWithText(TextButton, 'Restore draft'));
            await tester.pumpAndSettle();
            expect(room.chatInput.text, 'Uncertain fixture');
            expect(
              tester.widget<RoomView>(find.byType(RoomView)).onReviewChat,
              isNull,
            );
            expect(client.sent.where((m) => m['t'] == 'chat'), hasLength(1));
          } else {
            client.welcome();
            client.incoming.add(
              const ChatReceived(
                ChatMessage(
                  id: 'late',
                  from: _Client.me,
                  text: 'Late fixture',
                  at: 0,
                ),
              ),
            );
            room.onSend();
            room.onStats();
            room.session.handOver('guest');
            await tester.pump();
            expect(room.session.ready, isFalse);
            expect(room.session.chat, isEmpty);
            expect(
              find.text('Transcript fixture', skipOffstage: false),
              findsNothing,
            );
            expect(client.sent, isEmpty);
          }
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          unawaited(binding.cancel());
          await frames(tester);
          unawaited(firebase.changes.close());
          unawaited(client.incoming.close());
          unawaited(client.statuses.close());
        }
      },
    );
  }

  for (final launch in [false, true]) {
    for (final transition in ['refresh', 'A-B', 'A-B-A']) {
      testWidgets('room first mount launch=$launch after $transition', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(1000, 1800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final prefs = await testPrefs();
        await prefs.bindAccount('me');
        final clients = <_Client>[];
        final api = fakeApi({
          'GET /api/voice': {'enabled': false},
          'POST /api/parties': {
            'id': 'ABCDEFGH',
            'title': 'Fixture',
            'hostUserId': 'me',
          },
        });
        try {
          await tester.pumpWidget(
            app(
              prefs,
              _RoomNavigator(
                clients: clients,
                beforeRoomBuild: () {
                  if (transition != 'refresh') {
                    unawaited(prefs.bindAccount('other'));
                  }
                  if (transition != 'A-B') unawaited(prefs.bindAccount('me'));
                },
                onGenerateRoute: (_) => MaterialPageRoute<void>(
                  builder: (_) => launch
                      ? CreatePartyScreen(api: api)
                      : JoinPartyScreen(
                          api: api,
                          party: PartyInfo(
                            id: 'ABCDEFGH',
                            title: 'Fixture',
                            hostUserId: 'me',
                          ),
                        ),
                ),
              ),
            ),
          );
          await frames(tester);
          await tester.ensureVisible(
            find.text(launch ? 'Launch watch room' : 'Join watch room'),
          );
          await tester.tap(
            find.text(launch ? 'Launch watch room' : 'Join watch room'),
          );
          await frames(tester);
          expect(clients, hasLength(transition == 'refresh' ? 1 : 0));
          expect(
            find.byType(RoomView),
            transition == 'refresh' ? findsOneWidget : findsNothing,
          );
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await frames(tester);
          for (final client in clients) {
            unawaited(client.incoming.close());
            unawaited(client.statuses.close());
          }
        }
      });
    }
  }

  for (final fromCreate in [false, true]) {
    for (final sameAccount in [false, true]) {
      testWidgets(
        'open Invite fromCreate=$fromCreate sameAccount=$sameAccount',
        (tester) async {
          tester.view.physicalSize = const Size(1000, 1800);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final prefs = await testPrefs();
          await prefs.bindAccount('me');
          var sends = 0;
          var platformCalls = 0;
          const share = MethodChannel('dev.fluttercommunity.plus/share');
          final messenger = tester.binding.defaultBinaryMessenger;
          messenger.setMockMethodCallHandler(SystemChannels.platform, (
            _,
          ) async {
            platformCalls++;
            return null;
          });
          messenger.setMockMethodCallHandler(share, (_) async {
            platformCalls++;
            return 'dev.fluttercommunity.plus/share/unavailable';
          });
          addTearDown(() {
            messenger.setMockMethodCallHandler(SystemChannels.platform, null);
            messenger.setMockMethodCallHandler(share, null);
          });
          final api = ApiClient(
            base: Uri.parse('http://fixture'),
            token: () async => 'synthetic',
            httpClient: MockClient((request) async {
              if (request.method == 'POST' &&
                  request.url.path.endsWith('/invite')) {
                sends++;
                return http.Response('{"invited":1}', 200);
              }
              final body = request.url.path == '/api/friends'
                  ? {
                      'code': 'AAAAAAA',
                      'friends': [
                        {'id': 'friend-a', 'name': 'Private A friend'},
                      ],
                      'incoming': [],
                      'outgoing': [],
                    }
                  : request.url.path == '/api/voice'
                  ? {'enabled': false}
                  : {'id': 'ABCDEFGH', 'title': 'Fixture', 'hostUserId': 'me'};
              return http.Response(
                jsonEncode(body),
                request.method == 'POST' && request.url.path == '/api/parties'
                    ? 201
                    : 200,
              );
            }),
          );
          final client = _Client();
          try {
            await tester.pumpWidget(
              app(
                prefs,
                fromCreate
                    ? CreatePartyScreen(api: api)
                    : PartyScreen.testing(
                        api: api,
                        code: 'ABCDEFGH',
                        title: 'Fixture',
                        clientFactory: () => client,
                        playerFactory: _Player.new,
                        playerBuilder: (_) => const SizedBox.shrink(),
                      ),
              ),
            );
            await frames(tester);
            if (fromCreate) {
              await tester.tap(find.text('Invite'));
            } else {
              client.welcome();
              await tester.pump();
              tester.widget<RoomView>(find.byType(RoomView)).onInvite();
            }
            await frames(tester);
            expect(find.text('Private A friend'), findsOneWidget);
            await tester.tap(find.text('Private A friend'));
            await tester.pump();
            final copy = tester
                .widget<InkWell>(
                  find
                      .ancestor(
                        of: find.text('ABCDEFGH'),
                        matching: find.byType(InkWell),
                      )
                      .first,
                )
                .onTap!;
            final shareAction = tester
                .widget<PrimaryPill>(
                  find.widgetWithText(PrimaryPill, 'Share invite'),
                )
                .onPressed!;
            final send = tester
                .widget<GlassPillButton>(
                  find.widgetWithText(
                    GlassPillButton,
                    'Send invite to 1 friend',
                  ),
                )
                .onPressed!;
            final context = tester.element(find.byType(InviteSheet));
            unawaited(
              showDialog<void>(
                context: context,
                builder: (_) =>
                    const AlertDialog(title: Text('Unrelated cover')),
              ),
            );
            await frames(tester);
            final priorPlatform = platformCalls;
            await prefs.bindAccount(sameAccount ? 'me' : null);
            if (!sameAccount) {
              copy();
              shareAction();
              send();
            }
            await frames(tester);
            expect(find.text('Unrelated cover'), findsOneWidget);
            expect(sends, 0);
            expect(platformCalls, priorPlatform);
            Navigator.of(tester.element(find.text('Unrelated cover'))).pop();
            await frames(tester);
            expect(
              find.text('Private A friend'),
              sameAccount ? findsOneWidget : findsNothing,
            );
            expect(
              find.text('ABCDEFGH'),
              sameAccount ? findsOneWidget : findsNothing,
            );
            if (!sameAccount) {
              copy();
              shareAction();
              send();
              await frames(tester);
              expect(sends, 0);
              expect(platformCalls, priorPlatform);
              await closeExpired(tester);
            } else {
              send();
              await frames(tester);
              expect(sends, 1);
              expect(
                find.text('Invite requested. Delivery isn’t confirmed.'),
                findsOneWidget,
              );
            }
            expect(tester.takeException(), isNull);
          } finally {
            await tester.pumpWidget(const SizedBox.shrink());
            await frames(tester);
            unawaited(client.incoming.close());
            unawaited(client.statuses.close());
          }
        },
      );
    }
  }

  for (final owned in ['review', 'stats', 'remote']) {
    for (final sameAccount in [false, true]) {
      testWidgets(
        'owned $owned sameAccount=$sameAccount preserves unrelated cover',
        (tester) async {
          final prefs = await testPrefs();
          await prefs.bindAccount('me');
          final client = _Client();
          try {
            await tester.pumpWidget(
              app(
                prefs,
                PartyScreen.testing(
                  api: fakeApi({
                    'GET /api/voice': {'enabled': false},
                  }),
                  code: 'ABCDEFGH',
                  title: 'Fixture',
                  clientFactory: () => client,
                  playerFactory: _Player.new,
                  playerBuilder: (_) => const SizedBox.shrink(),
                ),
              ),
            );
            client.welcome();
            await tester.pump();
            var room = tester.widget<RoomView>(find.byType(RoomView));
            if (owned == 'review') {
              room.chatInput.text = 'Private uncertain A text';
              room.onSend();
              client.report(ConnectionStatus.reconnecting);
              await tester.pump();
              room.chatInput.clear();
              room = tester.widget<RoomView>(find.byType(RoomView));
              room.onReviewChat!();
            } else if (owned == 'stats') {
              room.onStats();
            } else {
              room.onPassRemote();
            }
            await frames(tester);
            final label = owned == 'review'
                ? 'Messages to review'
                : owned == 'stats'
                ? 'Sync stats'
                : 'Pass playback remote';
            expect(find.text(label), findsOneWidget);
            final restore = owned == 'review'
                ? tester
                      .widget<TextButton>(
                        find.widgetWithText(TextButton, 'Restore draft'),
                      )
                      .onPressed
                : null;
            final discard = owned == 'review'
                ? tester
                      .widget<TextButton>(
                        find.widgetWithText(TextButton, 'Discard saved text'),
                      )
                      .onPressed
                : null;
            final close = owned == 'review'
                ? tester
                      .widget<TextButton>(
                        find.widgetWithText(TextButton, 'Close'),
                      )
                      .onPressed
                : null;
            final context = tester.element(find.text(label));
            unawaited(
              showDialog<void>(
                context: context,
                builder: (_) =>
                    const AlertDialog(title: Text('Unrelated cover')),
              ),
            );
            await frames(tester);
            await prefs.bindAccount(sameAccount ? 'me' : null);
            restore?.call();
            discard?.call();
            close?.call();
            await frames(tester);
            expect(find.text('Unrelated cover'), findsOneWidget);
            Navigator.of(tester.element(find.text('Unrelated cover'))).pop();
            await frames(tester);
            expect(
              find.text(label),
              sameAccount ? findsOneWidget : findsNothing,
            );
            if (owned == 'review') {
              expect(
                find.text('Private uncertain A text'),
                sameAccount ? findsOneWidget : findsNothing,
              );
            }
            if (!sameAccount) {
              restore?.call();
              discard?.call();
              close?.call();
              await closeExpired(tester);
            }
            expect(
              client.sent.where((message) => message['t'] == 'chat'),
              hasLength(owned == 'review' ? 1 : 0),
            );
            expect(tester.takeException(), isNull);
          } finally {
            await tester.pumpWidget(const SizedBox.shrink());
            await frames(tester);
            unawaited(client.incoming.close());
            unawaited(client.statuses.close());
          }
        },
      );
    }
  }
}
