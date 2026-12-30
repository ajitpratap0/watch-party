import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/apps/companion.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/party/auto_sync_card.dart';
import 'package:watch_party/party/companion_room.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/party/sync_health.dart';
import 'package:watch_party/party/tv_mode.dart';
import 'package:watch_party/prefs/app_prefs.dart';
import 'package:watch_party/sync/media_sync.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/voice/voice_service.dart';

import 'support/harness.dart';
import 'support/screens.dart';

class _Voice extends CloudflareVoice {
  _Voice() : super(api: fakeApi(), code: 'K7Q2MXAB', announce: (_) {});
  bool? mutedAtJoin;
  @override
  Future<void> join() async => mutedAtJoin = muted.value;
}

class _Session extends FakeSession {
  _Session() {
    client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
  }
  final sent = <double>[];
  @override
  int serverNow() => 0;
  @override
  void reportPosition(double pos) => sent.add(pos);
}

class _Media implements MediaSync {
  @override
  bool supports(CompanionApp app) => true;
  @override
  Future<bool> hasAccess() async => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _host = Member(id: 'host', name: 'Maya');
const _guest = Member(id: 'guest', name: 'Ari');

PlaybackState _state({
  bool playing = true,
  double position = 754,
  String mediaId = 'pv:q-1',
}) => PlaybackState(
  mediaId: mediaId,
  mediaTitle: 'Night Shift',
  playing: playing,
  position: position,
  refTime: 0,
  rate: 1,
  version: 1,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Session session;
  late List<Object?> awake;

  setUp(() {
    session = _Session();
    awake = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(KeepAwake.channel, (call) async {
          awake.add(call.arguments);
          return null;
        });
  });
  tearDown(() {
    session.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(KeepAwake.channel, null);
  });

  void show(PlaybackState state, {Member me = _guest}) => session.show(
    members: const [_host, _guest],
    me: me,
    host: _host.id,
    state: state,
  );

  Future<AppPrefs> panel(WidgetTester tester, {String? place}) async {
    final prefs = await testPrefs({'watch_place': ?place});
    await tester.pumpWidget(
      app(
        prefs,
        Scaffold(
          body: SingleChildScrollView(child: CompanionPanel(session: session)),
        ),
      ),
    );
    return prefs;
  }

  Future<void> close(WidgetTester tester) =>
      tester.pumpWidget(const SizedBox.shrink());

  testWidgets('asks where you watch, then remembers the TV', (tester) async {
    final voice = CloudflareVoice(
      api: fakeApi(),
      code: 'K7Q2MXAB',
      announce: (_) {},
    );
    session.voice = voice;
    show(_state());
    final prefs = await panel(tester);
    expect(find.text('Where are you watching?'), findsOneWidget);
    expect(find.text('Open in Prime Video'), findsOneWidget);

    await tester.tap(find.text('TV'));
    await tester.pump();
    expect(prefs.watchPlace, WatchPlace.tv);
    expect((await AppPrefs.load()).watchPlace, WatchPlace.tv);
    expect(voice.muted.value, isTrue);
    expect(find.text('Where are you watching?'), findsNothing);
    expect(find.text('Open in Prime Video'), findsNothing);
    expect(find.text('Playing on your TV'), findsOneWidget);
    final clock = tester.widget<Text>(find.byKey(const ValueKey('host-clock')));
    expect(clock.style!.fontSize, 72);

    await tester.tap(find.byTooltip('Change where you’re watching'));
    await tester.pump();
    await tester.tap(find.text('This phone'));
    await tester.pump();
    expect(prefs.watchPlace, WatchPlace.phone);
    expect(find.text('Open in Prime Video'), findsOneWidget);
    expect(find.text('Where are you watching?'), findsNothing);
    await close(tester);
    session.voice = null;
    await tester.runAsync(voice.dispose);
  });

  testWidgets('a TV viewer isn’t asked to follow the app on this phone', (
    tester,
  ) async {
    for (final mediaId in ['nf:80100172', 'jh:q-1']) {
      show(_state(mediaId: mediaId));
      final prefs = await testPrefs({'watch_place': 'phone'});
      await tester.pumpWidget(
        app(
          prefs,
          Scaffold(
            body: SingleChildScrollView(
              child: CompanionPanel(session: session, media: _Media()),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(AutoSyncCard), findsOne);
      await prefs.setWatchPlace(WatchPlace.tv);
      await tester.pump();
      expect(find.byType(AutoSyncCard), findsNothing);
    }
    await close(tester);
  });

  testWidgets('one tap says where the TV is', (tester) async {
    show(_state());
    await panel(tester, place: 'tv');
    await tester.tap(find.text('I’m at 12:34'));
    expect(session.sent, [754]);
    await tester.tap(find.text('+10'));
    await tester.pump();
    await tester.tap(find.text('I’m at 12:44'));
    expect(session.sent, [754, 764]);
    expect(find.text('You’re 10s ahead, pause for 10s'), findsOneWidget);
    await close(tester);
  });

  testWidgets('laptop wording names the laptop', (tester) async {
    show(_state(playing: false));
    await panel(tester, place: 'laptop');
    expect(
      find.text('Pause your laptop at 12:34. Wait for the countdown.'),
      findsOneWidget,
    );
    await close(tester);
  });

  testWidgets('the screen stays on only while a TV title runs', (tester) async {
    show(_state(playing: false));
    final prefs = await panel(tester, place: 'tv');
    expect(awake, isEmpty);
    show(_state());
    await tester.pump();
    expect(awake, [true]);
    await prefs.setWatchPlace(WatchPlace.phone);
    await tester.pump();
    expect(awake, [true, false]);
    await prefs.setWatchPlace(WatchPlace.tv);
    await tester.pump();
    expect(awake, [true, false, true]);
    await close(tester);
    expect(awake, [true, false, true, false]);
  });

  test('a forgotten clock lets the screen sleep', () {
    expect(keepsScreenAwake(_state(), 4 * 3600), isTrue);
    expect(keepsScreenAwake(_state(), 5 * 3600), isFalse);
  });

  test('YouTube is never TV mode', () async {
    final prefs = await testPrefs({'watch_place': 'tv'});
    show(_state());
    expect(inTvMode(prefs, session), isTrue);
    show(_state(mediaId: 'dQw4w9WgXcQ'));
    expect(inTvMode(prefs, session), isFalse);
    expect((await testPrefs({'watch_place': 'moon'})).watchPlace, isNull);
  });

  group('hold to talk', () {
    late CloudflareVoice voice;
    setUp(() async {
      voice = CloudflareVoice(
        api: fakeApi(),
        code: 'K7Q2MXAB',
        announce: (_) {},
      );
      await voice.setMuted(true);
    });

    Future<TestGesture> hold(WidgetTester tester) async {
      await tester.pumpWidget(
        app(
          await testPrefs(),
          Scaffold(body: Center(child: HoldToTalk(voice))),
        ),
      );
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('Hold to talk')),
      );
      await tester.pump();
      expect(voice.muted.value, isFalse);
      expect(find.text('Talking…'), findsOneWidget);
      return gesture;
    }

    testWidgets('opens the mic only while held', (tester) async {
      final gesture = await hold(tester);
      // Sliding off the button is still holding it.
      await gesture.moveBy(const Offset(0, 200));
      await tester.pump();
      expect(voice.muted.value, isFalse);
      await gesture.up();
      await tester.pump();
      expect(voice.muted.value, isTrue);
      await close(tester);
      await tester.runAsync(voice.dispose);
    });

    testWidgets('closes the mic when the app leaves or the button goes', (
      tester,
    ) async {
      final gesture = await hold(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(voice.muted.value, isTrue);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await gesture.up();
      final again = await hold(tester);
      await close(tester);
      await tester.pump();
      expect(voice.muted.value, isTrue);
      await again.up();
      await tester.runAsync(voice.dispose);
    });

    testWidgets('leaving the room while talking is safe', (tester) async {
      final gesture = await hold(tester);
      await close(tester);
      await tester.runAsync(voice.dispose);
      await tester.pump();
      expect(tester.takeException(), isNull);
      await gesture.up();
    });

    testWidgets('a mic left on is one tap to close', (tester) async {
      await tester.pumpWidget(
        app(await testPrefs(), Scaffold(body: HoldToTalk(voice))),
      );
      await voice.setMuted(false);
      await tester.pump();
      await tester.tap(find.text('Mic on. Tap to mute'));
      await tester.pump();
      expect(voice.muted.value, isTrue);
      await close(tester);
      await tester.runAsync(voice.dispose);
    });

    testWidgets('screen readers switch the mic without holding', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        app(await testPrefs(), Scaffold(body: HoldToTalk(voice))),
      );
      tester.semantics.tap(find.semantics.byLabel('Turn microphone on'));
      await tester.pump();
      expect(voice.muted.value, isFalse);
      semantics.dispose();
      await close(tester);
      await tester.runAsync(voice.dispose);
    });
  });

  for (final (place, muted) in [('tv', true), ('phone', false)]) {
    testWidgets('voice joined while watching on $place starts muted: $muted', (
      tester,
    ) async {
      show(_state());
      final voice = _Voice();
      final chat = TextEditingController();
      final video = TextEditingController();
      final health = ValueNotifier(SyncHealth.ok);
      addTearDown(chat.dispose);
      addTearDown(video.dispose);
      addTearDown(health.dispose);
      await tester.pumpWidget(
        app(
          await testPrefs({'watch_place': place}),
          RoomView(
            title: 'Movie',
            app: StreamingApp.byId('prime')!,
            session: session,
            player: const SizedBox.shrink(),
            health: health,
            voice: voice,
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
      );
      await tester.tap(find.text('Join voice'));
      await tester.pump();
      expect(voice.mutedAtJoin, muted);
      await close(tester);
      await tester.runAsync(voice.dispose);
    });
  }

  for (final (size, scale) in [
    (const Size(320, 640), 1.0),
    (const Size(320, 640), 2.0),
    (const Size(393, 873), 1.0),
    (const Size(873, 393), 1.3),
  ]) {
    testWidgets('the TV room fits $size at text $scale', (tester) async {
      tester.view.physicalSize = size * 3;
      tester.view.devicePixelRatio = 3;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(await figmaScreens()['room_tv']!());
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(find.byType(TvPosition), findsOneWidget);
      expect(find.byType(HoldToTalk).hitTestable(), findsOneWidget);
      await close(tester);
    });
  }
}
