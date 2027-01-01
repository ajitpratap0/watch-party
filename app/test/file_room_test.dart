import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/files/file_field.dart';
import 'package:watch_party/files/file_stage.dart';
import 'package:watch_party/files/local_video.dart';
import 'package:watch_party/party/create_party_screen.dart';
import 'package:watch_party/party/join_party_screen.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/party/sync_health.dart';
import 'package:watch_party/party/tv_mode.dart';
import 'package:watch_party/prefs/app_prefs.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/theme/syncroom.dart';
import 'package:watch_party/ui/glass.dart';

import 'support/files.dart';
import 'support/harness.dart';

const _me = Member(id: 'me', name: 'Me');
const _ria = Member(id: 'ria', name: 'Ria');

class _Session extends FakeSession {
  _Session() {
    client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
  }
  @override
  String? get appId => 'file';
  final sent = <Map<String, Object?>>[];
  @override
  int serverNow() => 0;
  @override
  void sendRaw(Map<String, Object?> message) => sent.add(message);
}

class _Destination extends NavigatorObserver {
  PartyScreen? room;

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (newRoute is MaterialPageRoute<void>) {
      room = newRoute.builder(navigator!.context) as PartyScreen;
    }
  }
}

void main() {
  var ids = 0;
  // Opened files are remembered for the life of the app.
  String fresh([int ms = 7200000]) => 'file:$ms-t${ids++}';

  Future<_Session> room(
    WidgetTester tester, {
    String? mediaId,
    String host = 'ria',
    bool playing = false,
    FakePicker? picker,
    FakeFilePlayer Function()? player,
    Size size = phone,
  }) async {
    tester.view.physicalSize = size * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final session = _Session();
    addTearDown(session.dispose);
    final health = ValueNotifier(SyncHealth.ok);
    final chat = TextEditingController();
    final video = TextEditingController();
    addTearDown(health.dispose);
    addTearDown(chat.dispose);
    addTearDown(video.dispose);
    session.show(
      members: const [_me, _ria],
      me: _me,
      host: host,
      state: PlaybackState(
        mediaId: mediaId,
        mediaTitle: mediaId == null ? null : 'Holiday film',
        playing: playing,
        position: 0,
        refTime: 0,
        rate: 1,
        version: 1,
      ),
    );
    await tester.pumpWidget(
      withFiles(
        app(
          await testPrefs(),
          RoomView(
            title: 'Movie night',
            app: StreamingApp.file,
            session: session,
            player: const Text('YouTube player'),
            health: health,
            voice: null,
            events: const [],
            chatInput: chat,
            videoInput: video,
            onSend: () {},
            onLoadVideo: () {},
            onResync: () {},
            onStats: () {},
            onInvite: () {},
            onPassRemote: () {},
          ),
        ),
        picker: picker ?? FakePicker(file: pickedFile()),
        player: player ?? FakeFilePlayer.new,
      ),
    );
    await tester.pump();
    return session;
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  }

  testWidgets('a guest opens their own copy and tells the room', (
    tester,
  ) async {
    late FakeFilePlayer copy;
    final session = await room(
      tester,
      mediaId: fresh(),
      player: () => copy = FakeFilePlayer(),
    );
    expect(find.text('Holiday film'), findsOneWidget);
    expect(find.text('2:00:00'), findsOneWidget);
    expect(find.text('YouTube player'), findsNothing);
    expect(find.textContaining('YouTube link'), findsNothing);
    await tester.tap(find.text('Open your copy'));
    await settle(tester);
    expect(find.text('Open your copy'), findsNothing);
    expect(session.sent.single, containsPair('t', 'at'));
    // The guest follows; only the host gets buttons that move the room.
    expect(find.byType(Slider), findsNothing);
    expect(find.byTooltip('Play for everyone'), findsNothing);
    expect(find.text('Waiting for Ria to open their copy'), findsOneWidget);
    // Nothing about the file itself is ever sent.
    expect(jsonEncode(session.sent), isNot(contains('content')));
    expect(jsonEncode(session.sent), isNot(contains('mp4')));
    await leave(tester);
    expect(copy.closed, isTrue);
  });

  testWidgets('a copy is remembered when its viewer comes back', (
    tester,
  ) async {
    final id = fresh();
    final picker = FakePicker(file: pickedFile());
    await room(tester, mediaId: id, picker: picker);
    await tester.tap(find.text('Open your copy'));
    await settle(tester);
    await leave(tester);
    await room(tester, mediaId: id, picker: picker);
    await settle(tester);
    expect(find.text('Open your copy'), findsNothing);
    expect(picker.asked, 1);
    await leave(tester);
  });

  testWidgets('the host plays, seeks and sees who is missing', (tester) async {
    final id = fresh();
    final session = await room(tester, mediaId: id, host: 'me');
    // The remote works even before the host has opened a copy.
    await tester.tap(find.byTooltip('Play for everyone'));
    expect(session.sent.single, containsPair('op', 'play'));
    await tester.tap(find.text('Open your copy'));
    await settle(tester);
    session.sent.clear();
    expect(find.text('Waiting for Ria to open their copy'), findsOneWidget);
    await tester.tap(find.byTooltip('Play for everyone'));
    await tester.tap(find.byType(Slider));
    await tester.pump();
    expect(session.sent.first, containsPair('op', 'play'));
    expect(session.sent.last, containsPair('op', 'seek'));
    expect(session.sent.last['pos'], closeTo(3600, 60));
    await leave(tester);
  });

  testWidgets('a different cut is pointed out', (tester) async {
    await room(
      tester,
      mediaId: fresh(),
      player: () => FakeFilePlayer(length: const Duration(minutes: 117)),
    );
    await tester.tap(find.text('Open your copy'));
    await settle(tester);
    expect(find.textContaining('3 minutes shorter'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('sound this phone cannot play is pointed out', (tester) async {
    await room(
      tester,
      mediaId: fresh(),
      player: () => FakeFilePlayer(silent: true),
    );
    await tester.tap(find.text('Open your copy'));
    await settle(tester);
    expect(find.textContaining('can’t play this file’s sound'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('a file that will not play says so and lets you try again', (
    tester,
  ) async {
    final session = await room(
      tester,
      mediaId: fresh(),
      player: () => FakeFilePlayer(broken: true),
    );
    await tester.tap(find.text('Open your copy'));
    await settle(tester);
    expect(find.text('This phone can’t play it.'), findsOneWidget);
    expect(find.text('Open your copy'), findsOneWidget);
    expect(session.sent, isEmpty);
    await leave(tester);
  });

  testWidgets('backing out of the picker changes nothing', (tester) async {
    await room(tester, mediaId: fresh(), picker: FakePicker());
    await tester.tap(find.text('Open your copy'));
    await settle(tester);
    expect(find.text('Open your copy'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('a phone without support still sees what is on', (tester) async {
    await room(tester, mediaId: fresh(), picker: FakePicker(supported: false));
    expect(find.text('Holiday film'), findsOneWidget);
    expect(find.textContaining('Android phones for now'), findsOneWidget);
    expect(find.text('Open your copy'), findsNothing);
    await leave(tester);
  });

  testWidgets('full screen closes when the host changes the video', (
    tester,
  ) async {
    final session = await room(tester, mediaId: fresh(), playing: true);
    await tester.tap(find.text('Open your copy'));
    await settle(tester);
    await tester.tap(find.byTooltip('Full screen'));
    await settle(tester);
    expect(find.byTooltip('Leave full screen'), findsOneWidget);
    // Left alone, the controls get out of the picture's way.
    await tester.pump(const Duration(seconds: 5));
    expect(find.byTooltip('Leave full screen'), findsNothing);
    session.show(
      members: session.members,
      me: _me,
      host: 'ria',
      state: PlaybackState(
        mediaId: fresh(),
        mediaTitle: 'Second film',
        playing: false,
        position: 0,
        refTime: 0,
        rate: 1,
        version: 2,
      ),
    );
    await settle(tester);
    expect(find.text('Second film').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await leave(tester);
  });

  testWidgets('a host with no video yet picks and names one', (tester) async {
    final session = await room(tester, host: 'me');
    expect(find.text('Choose the video to watch together'), findsOneWidget);
    await tester.tap(find.text('Choose a video'));
    await settle(tester);
    expect(find.text('Holiday Film 2024'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'Our trip');
    await tester.tap(find.text('Use this video'));
    await settle(tester);
    expect(session.sent.single, containsPair('op', 'load'));
    expect(session.sent.single['title'], 'Our trip');
    expect(isFileId(session.sent.single['mediaId'] as String?), isTrue);
    await leave(tester);
  });

  testWidgets('a guest waits for the host to pick', (tester) async {
    await room(tester);
    expect(find.text('Waiting for the host to choose a video'), findsOneWidget);
    expect(find.text('Choose a video'), findsNothing);
    await leave(tester);
  });

  testWidgets('sideways, a warning and the controls both fit', (tester) async {
    const size = Size(844, 390);
    await room(
      tester,
      mediaId: fresh(7380000),
      host: 'me',
      size: size,
      player: FakeFilePlayer.new,
    );
    final open = find.text('Open your copy');
    await tester.ensureVisible(open);
    await tester.tap(open);
    await settle(tester);
    for (final seen in [
      find.textContaining('shorter than the host'),
      find.byType(Slider),
    ]) {
      final box = tester.getRect(seen);
      expect(box.top, greaterThanOrEqualTo(0));
      expect(box.bottom, lessThanOrEqualTo(size.height));
    }
    expect(find.textContaining('Ria to open').hitTestable(), findsOneWidget);
    await leave(tester);
  });

  for (final size in const [Size(320, 640), Size(844, 390), Size(820, 1180)]) {
    for (final host in ['me', 'ria']) {
      testWidgets('fits $size as ${host == 'me' ? 'host' : 'guest'}', (
        tester,
      ) async {
        await room(tester, mediaId: fresh(), host: host, size: size);
        final open = find.text('Open your copy');
        await tester.ensureVisible(open);
        await tester.tap(open);
        await settle(tester);
        expect(tester.takeException(), isNull);
        await leave(tester);
      });
    }
  }

  test('TV mode leaves file rooms alone', () async {
    final prefs = await testPrefs({'watch_place': 'tv'});
    final session = _Session();
    session.show(
      members: const [_me],
      me: _me,
      host: 'me',
      state: PlaybackState(
        mediaId: fresh(),
        playing: false,
        position: 0,
        refTime: 0,
        rate: 1,
        version: 1,
      ),
    );
    expect(inTvMode(prefs, session), isFalse);
    session.dispose();
  });

  group('setting up', () {
    late List<Map<String, dynamic>> created;
    late _Destination destination;

    Future<void> mount(
      WidgetTester tester, {
      bool supported = true,
      int status = 201,
    }) async {
      tester.view.physicalSize = phone * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      created = [];
      destination = _Destination();
      final api = ApiClient(
        token: () async => 'token',
        httpClient: MockClient((request) async {
          if (request.method != 'POST') return http.Response('{}', 404);
          created.add(jsonDecode(request.body) as Map<String, dynamic>);
          return http.Response(
            jsonEncode({
              'id': 'ABCDEFGH',
              'title': 'Movie night',
              'hostUserId': 'me',
              ...created.last,
            }),
            status,
          );
        }),
      );
      await tester.pumpWidget(
        withFiles(
          PrefsScope(
            prefs: await testPrefs(),
            child: MaterialApp(
              theme: SyncRoom.dark(),
              navigatorObservers: [destination],
              home: CreatePartyScreen(api: api),
            ),
          ),
          picker: FakePicker(file: pickedFile(), supported: supported),
          player: FakeFilePlayer.new,
        ),
      );
    }

    Future<void> pickFile(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey(StreamingApp.file)));
      await tester.pump();
      final field = find.descendant(
        of: find.byType(FileField),
        matching: find.text('Choose a video'),
      );
      await tester.ensureVisible(field);
      await tester.tap(field);
      await settle(tester);
    }

    testWidgets('a video becomes the room’s first title', (tester) async {
      await mount(tester);
      await pickFile(tester);
      expect(find.text('Holiday Film 2024'), findsOneWidget);
      await tester.tap(find.text('Launch watch room'));
      // Read the destination without building its YouTube player.
      await tester.idle();
      expect(created.single['appId'], 'file');
      expect(jsonEncode(created), isNot(contains('mp4')));
      expect(isFileId(destination.room!.initialVideoId), isTrue);
      expect(destination.room!.initialTitle, 'Holiday Film 2024');
      await leave(tester);
    });

    testWidgets('choosing it does not add a second choice', (tester) async {
      await mount(tester);
      final choice = find.byKey(
        const ValueKey(StreamingApp.file),
        skipOffstage: false,
      );
      await tester.tap(choice);
      await tester.pump();
      expect(choice, findsOneWidget);
      await leave(tester);
    });

    testWidgets('launching without a video asks for one', (tester) async {
      await mount(tester);
      await tester.tap(find.byKey(const ValueKey(StreamingApp.file)));
      await tester.pump();
      await tester.tap(find.text('Launch watch room'));
      await settle(tester);
      expect(find.text('Choose the video you want to watch.'), findsOneWidget);
      expect(created, isEmpty);
      await leave(tester);
    });

    testWidgets('an older server is explained', (tester) async {
      await mount(tester, status: 400);
      await pickFile(tester);
      await tester.tap(find.text('Launch watch room'));
      await settle(tester);
      expect(find.textContaining('isn’t switched on yet'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('an unsupported phone is not offered it', (tester) async {
      await mount(tester, supported: false);
      expect(find.byKey(const ValueKey(StreamingApp.file)), findsNothing);
      await leave(tester);
    });
  });

  testWidgets('an invite says to bring your own copy', (tester) async {
    final screen = JoinPartyScreen(
      api: fakeApi({
        'GET /api/voice': {'enabled': false},
      }),
      party: PartyInfo(
        id: 'ABCDEFGH',
        title: 'Invited room',
        hostUserId: 'ria',
        appId: 'file',
      ),
    );
    await tester.pumpWidget(app(await testPrefs(), screen));
    await tester.pumpAndSettle();
    expect(find.text('Everyone plays their own copy'), findsOneWidget);
    expect(find.textContaining('Open your own copy'), findsOneWidget);
    expect(find.byType(AppBadge), findsOneWidget);
    expect(find.byType(FileStage), findsNothing);
  });
}
