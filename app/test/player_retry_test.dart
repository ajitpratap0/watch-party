import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/party/sync_health.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import 'support/harness.dart';

class _Player implements YoutubePlayerController {
  final changes = StreamController<YoutubePlayerValue>.broadcast(sync: true);
  @override
  YoutubePlayerValue value = YoutubePlayerValue();
  @override
  Stream<YoutubePlayerValue> get stream => changes.stream;
  void emit(PlayerState state) {
    value = YoutubePlayerValue(playerState: state);
    changes.add(value);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late FakeSession session;
  late _Player player;
  var retries = 0;
  late ValueNotifier<bool> commandPending;
  const me = Member(id: 'me', name: 'Me');
  void show({
    String? media = 'aqz-KE-bpKQ',
    ConnectionStatus status = ConnectionStatus.connected,
  }) {
    session.show(
      members: const [me],
      me: me,
      host: me.id,
      status: status,
      state: PlaybackState(
        mediaId: media,
        playing: false,
        position: 245,
        refTime: 0,
        rate: 1,
        version: 1,
      ),
    );
  }

  Future<void> mount(WidgetTester tester, {bool typing = false}) async {
    await tester.pumpWidget(
      app(
        await testPrefs(),
        Scaffold(
          body: PlayerRecovery(
            session: session,
            player: player,
            commandPending: commandPending,
            typing: typing,
            onRetry: () => retries++,
          ),
        ),
      ),
    );
  }

  setUp(() {
    session = FakeSession();
    player = _Player();
    retries = 0;
    commandPending = ValueNotifier(false);
    show();
  });
  tearDown(() async {
    commandPending.dispose();
    session.dispose();
    await player.changes.close();
  });

  testWidgets(
    'only offers accessible manual retry after sustained initialization',
    (tester) async {
      await mount(tester);
      await tester.pump(const Duration(seconds: 19));
      expect(find.text('Retry player'), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.widgetWithText(OutlinedButton, 'Retry player'),
        findsOneWidget,
      );
      final semantics = tester.ensureSemantics();
      expect(
        tester
            .getSemantics(find.widgetWithText(OutlinedButton, 'Retry player'))
            .label,
        contains('Retry player'),
      );
      semantics.dispose();
      final original = session.state;
      await tester.tap(find.text('Retry player'));
      await tester.pump();
      expect(retries, 1);
      expect(identical(session.state, original), isTrue);
      expect(session.state.position, 245);
      expect(find.text('Retry player'), findsNothing);
      await tester.pump(const Duration(seconds: 19));
      expect(retries, 1);
      await tester.pump(const Duration(seconds: 21));
      expect(retries, 1);
      expect(find.text('Retry player'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final condition in ['companion', 'empty', 'offline', 'typing']) {
    testWidgets('initial $condition never offers a retry', (tester) async {
      switch (condition) {
        case 'companion':
          show(media: 'nf:80100172');
        case 'empty':
          show(media: null);
        case 'offline':
          show(status: ConnectionStatus.reconnecting);
      }
      await mount(tester, typing: condition == 'typing');
      await tester.pump(const Duration(seconds: 40));
      expect(find.text('Retry player'), findsNothing);
      expect(retries, 0);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final state in [
    PlayerState.cued,
    PlayerState.paused,
    PlayerState.playing,
    PlayerState.buffering,
    PlayerState.ended,
  ]) {
    testWidgets('ready $state hides retry and rejects a queued tap', (
      tester,
    ) async {
      await mount(tester);
      await tester.pump(const Duration(seconds: 20));
      final tap = tester
          .widget<OutlinedButton>(find.byType(OutlinedButton))
          .onPressed!;
      player.emit(state);
      tap();
      await tester.pump();
      expect(retries, 0);
      expect(find.text('Retry player'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final change in [
    'disconnect',
    'companion',
    'empty',
    'media',
    'typing',
    'dispose',
    'controller',
  ]) {
    testWidgets('$change resets retry and rejects stale callbacks', (
      tester,
    ) async {
      await mount(tester);
      await tester.pump(const Duration(seconds: 20));
      final tap = tester
          .widget<OutlinedButton>(find.byType(OutlinedButton))
          .onPressed!;
      final old = player;
      switch (change) {
        case 'disconnect':
          show(status: ConnectionStatus.reconnecting);
        case 'companion':
          show(media: 'nf:80100172');
        case 'empty':
          show(media: null);
        case 'media':
          show(media: 'dQw4w9WgXcQ');
        case 'typing':
          await mount(tester, typing: true);
        case 'dispose':
          await tester.pumpWidget(const SizedBox());
        case 'controller':
          player = _Player();
          await mount(tester);
      }
      tap();
      await tester.pump();
      expect(retries, 0);
      expect(find.text('Retry player'), findsNothing);
      if (change == 'media' || change == 'controller') {
        await tester.pump(const Duration(seconds: 19));
        expect(find.text('Retry player'), findsNothing);
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('Retry player'), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox());
      if (old != player) await old.changes.close();
    });
  }

  testWidgets(
    'unStarted also offers recovery and disposal cancels a pending timer',
    (tester) async {
      player.emit(PlayerState.unStarted);
      await mount(tester);
      await tester.pump(const Duration(seconds: 20));
      expect(find.text('Retry player'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 25));
      expect(retries, 0);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('navigation invalidates a queued retry and resets its deadline', (
    tester,
  ) async {
    await mount(tester);
    await tester.pump(const Duration(seconds: 20));
    final button = find.byType(OutlinedButton);
    final tap = tester.widget<OutlinedButton>(button).onPressed!;
    final navigator = Navigator.of(tester.element(button));
    unawaited(
      navigator.push<void>(
        MaterialPageRoute(
          builder: (_) => const Scaffold(body: Text('Other screen')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    tap();
    expect(retries, 0);
    navigator.pop();
    await tester.pumpAndSettle();
    expect(find.text('Retry player'), findsNothing);
    await tester.pump(const Duration(seconds: 20));
    expect(find.text('Retry player'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('short commands do not restart sustained initialization', (
    tester,
  ) async {
    await mount(tester);
    for (var i = 0; i < 4; i++) {
      commandPending.value = true;
      await tester.pump(const Duration(seconds: 4));
      commandPending.value = false;
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.text('Retry player'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('sustained pending command offers retry for a ready player', (
    tester,
  ) async {
    player.emit(PlayerState.playing);
    await mount(tester);
    commandPending.value = true;
    await tester.pump(const Duration(seconds: 19));
    expect(find.text('Retry player'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Retry player'), findsOneWidget);
    await tester.tap(find.text('Retry player'));
    await tester.pump();
    expect(retries, 1);
    expect(find.text('Retry player'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('pending command needs continuous foreground time', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(() {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    player.emit(PlayerState.playing);
    commandPending.value = true;
    await mount(tester);
    await tester.pump(const Duration(seconds: 19));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 40));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(seconds: 19));
    expect(find.text('Retry player'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Retry player'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('new recovery reason starts a fresh deadline', (tester) async {
    await mount(tester);
    await tester.pump(const Duration(seconds: 19));
    commandPending.value = true;
    player.emit(PlayerState.playing);
    await tester.pump(const Duration(seconds: 19));
    expect(find.text('Retry player'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Retry player'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('completed command rejects a queued retry and resets deadline', (
    tester,
  ) async {
    player.emit(PlayerState.buffering);
    await mount(tester);
    commandPending.value = true;
    await tester.pump(const Duration(seconds: 20));
    final tap = tester
        .widget<OutlinedButton>(find.byType(OutlinedButton))
        .onPressed!;
    commandPending.value = false;
    commandPending.value = true;
    tap();
    await tester.pump();
    expect(retries, 0);
    expect(find.text('Retry player'), findsNothing);
    await tester.pump(const Duration(seconds: 19));
    expect(find.text('Retry player'), findsNothing);
    commandPending.value = false;
    await tester.pump(const Duration(seconds: 40));
    expect(find.text('Retry player'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('replacing pending signal invalidates old commands and taps', (
    tester,
  ) async {
    player.emit(PlayerState.playing);
    await mount(tester);
    commandPending.value = true;
    await tester.pump(const Duration(seconds: 20));
    final tap = tester
        .widget<OutlinedButton>(find.byType(OutlinedButton))
        .onPressed!;
    final old = commandPending;
    commandPending = ValueNotifier(true);
    await mount(tester);
    tap();
    old.value = false;
    await tester.pump();
    expect(retries, 0);
    expect(find.text('Retry player'), findsNothing);
    await tester.pump(const Duration(seconds: 19));
    expect(find.text('Retry player'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Retry player'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    old.dispose();
  });

  for (final lifecycle in [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.detached,
  ]) {
    testWidgets('$lifecycle interrupts the visible initialization deadline', (
      tester,
    ) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      addTearDown(() {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      });
      await mount(tester);
      await tester.pump(const Duration(seconds: 19));
      tester.binding.handleAppLifecycleStateChanged(lifecycle);
      await tester.pump(const Duration(seconds: 40));
      expect(find.text('Retry player'), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.text('Retry player'), findsNothing);
      await tester.pump(const Duration(seconds: 19));
      expect(find.text('Retry player'), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Retry player'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('backgrounding invalidates a queued retry through resume', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(() {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    await mount(tester);
    await tester.pump(const Duration(seconds: 20));
    final tap = tester
        .widget<OutlinedButton>(find.byType(OutlinedButton))
        .onPressed!;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tap();
    expect(retries, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tap();
    await tester.pump();
    expect(retries, 0);
    expect(find.text('Retry player'), findsNothing);
    await tester.pump(const Duration(seconds: 20));
    expect(find.text('Retry player'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('mounting in background waits for a full foreground deadline', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    addTearDown(() {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    await mount(tester);
    await tester.pump(const Duration(seconds: 40));
    expect(find.text('Retry player'), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(seconds: 19));
    expect(find.text('Retry player'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Retry player'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('ordinary buffering never offers initialization retry', (
    tester,
  ) async {
    await mount(tester);
    await tester.pump(const Duration(seconds: 19));
    player.emit(PlayerState.buffering);
    await tester.pump(const Duration(seconds: 40));
    expect(find.text('Retry player'), findsNothing);
    expect(retries, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('disposal before the deadline cancels the recovery offer', (
    tester,
  ) async {
    await mount(tester);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 25));
    expect(retries, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('retry stays outside the player overlay on a narrow phone', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final chat = TextEditingController();
    final video = TextEditingController();
    final health = ValueNotifier(SyncHealth.ok);
    addTearDown(chat.dispose);
    addTearDown(video.dispose);
    addTearDown(health.dispose);
    await tester.pumpWidget(
      app(
        await testPrefs(),
        MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 568),
            textScaler: TextScaler.linear(2),
          ),
          child: RoomView(
            title: 'Movie',
            app: StreamingApp.youtube,
            session: session,
            player: const IgnorePointer(child: ColoredBox(color: Colors.black)),
            playerRecovery: PlayerRecovery(
              session: session,
              player: player,
              typing: false,
              onRetry: () => retries++,
            ),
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
      ),
    );
    await tester.pump(const Duration(seconds: 20));
    await tester.ensureVisible(find.text('Retry player'));
    await tester.tap(find.text('Retry player'));
    await tester.pump();
    expect(retries, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
