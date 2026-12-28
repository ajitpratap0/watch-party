import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/sync/drift_stats.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import 'support/harness.dart';

class _Client extends PartyClient {
  _Client() : super(uri: () async => Uri.parse('ws://test')) {
    clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
  }

  final incoming = StreamController<ServerMessage>.broadcast(sync: true);
  final statuses = StreamController<ConnectionStatus>.broadcast(sync: true);
  final sent = <Map<String, Object?>>[];
  int starts = 0;
  int closes = 0;
  int probes = 0;

  @override
  void probeConnection() => probes++;

  @override
  Stream<ServerMessage> get messages => incoming.stream;
  @override
  Stream<ConnectionStatus> get status => statuses.stream;
  @override
  ConnectionStatus get currentStatus => ConnectionStatus.connected;
  @override
  int serverNow() => 0;
  @override
  void start() {
    starts++;
    statuses.add(ConnectionStatus.connected);
  }

  @override
  void send(Map<String, Object?> message) => sent.add(message);
  @override
  Future<void> close() async {
    closes++;
    await incoming.close();
    await statuses.close();
    await super.close();
  }
}

class _Player implements YoutubePlayerController {
  final changes = StreamController<YoutubePlayerValue>.broadcast(sync: true);
  final targets = <(String, String, double?)>[];
  final seeks = <double>[];
  final closing = Completer<void>();
  int closes = 0;
  double position = 0;
  Future<double>? pendingRead;
  Future<void>? pendingCue;
  Future<void>? pendingSeek;
  int plays = 0;
  int pauses = 0;
  int failedReads = 0;
  int reads = 0;
  String? failingCommand;
  bool commandTimeout = false;
  final commands = <String>[];

  void _checkCommand(String operation) {
    commands.add(operation);
    if (failingCommand != operation) return;
    if (commandTimeout) throw TimeoutException('renderer unavailable');
    throw PlatformException(code: 'renderer-unavailable');
  }

  @override
  YoutubePlayerValue value = YoutubePlayerValue();
  @override
  Stream<YoutubePlayerValue> get stream => changes.stream;
  @override
  Future<double> get currentTime async {
    reads++;
    if (failedReads > 0) {
      failedReads--;
      throw PlatformException(code: 'player-unavailable');
    }
    final pending = pendingRead;
    return pending == null ? position : await pending;
  }

  @override
  Future<void> cueVideoById({
    required String videoId,
    double? startSeconds,
    double? endSeconds,
  }) async {
    targets.add(('cue', videoId, startSeconds));
    _checkCommand('cue');
    await pendingCue;
    position = startSeconds ?? 0;
  }

  void emit(PlayerState state) {
    value = YoutubePlayerValue(playerState: state);
    changes.add(value);
  }

  @override
  Future<void> loadVideoById({
    required String videoId,
    double? startSeconds,
    double? endSeconds,
  }) async {
    targets.add(('load', videoId, startSeconds));
    _checkCommand('load');
    position = startSeconds ?? 0;
  }

  @override
  Future<void> seekTo({
    required double seconds,
    bool allowSeekAhead = false,
  }) async {
    seeks.add(seconds);
    _checkCommand('seek');
    await pendingSeek;
    position = seconds;
  }

  @override
  Future<void> playVideo() async {
    plays++;
    _checkCommand('play');
  }

  @override
  Future<void> pauseVideo() async {
    pauses++;
    _checkCommand('pause');
  }

  @override
  Future<void> close() {
    closes++;
    return closing.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// Replace only the native rendering boundary. Preserve the production player's
// key and capture its controller on mount, as YoutubePlayer itself does.
class _Renderer extends StatefulWidget {
  _Renderer(YoutubePlayer player)
    : controller = player.controller,
      super(key: player.key);
  final YoutubePlayerController controller;

  @override
  State<_Renderer> createState() => _RendererState();
}

class _RendererState extends State<_Renderer> {
  late final controller = widget.controller;
  bool disposed = false;

  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

class _RoomHarness {
  _RoomHarness(this.players);

  final List<_Player> players;
  final client = _Client();
  int created = 0;
  static const members = [Member(id: 'me', name: 'Me')];

  Future<void> mount(
    WidgetTester tester, {
    bool playing = false,
    Stream<void>? networkChanges = const Stream.empty(),
  }) async {
    tester.view.physicalSize = const Size(1000, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(() async {
      for (final player in players) {
        if (!player.closing.isCompleted) player.closing.complete();
        await player.changes.close();
      }
    });
    await tester.pumpWidget(
      app(
        await testPrefs(),
        PartyScreen.testing(
          api: fakeApi({
            'GET /api/voice': {'enabled': false},
          }),
          code: 'ABCDEFGH',
          title: 'Movie night',
          clientFactory: () => client,
          networkChanges: networkChanges,
          playerFactory: () => players[created++],
          playerBuilder: _Renderer.new,
        ),
      ),
    );
    welcome(playing: playing);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    client.sent.clear();
  }

  void welcome({
    String host = 'me',
    String media = 'aqz-KE-bpKQ',
    int version = 1,
    bool playing = false,
  }) {
    client.incoming.add(
      Welcome(
        you: members.single,
        host: host,
        state: PlaybackState(
          mediaId: media,
          playing: playing,
          position: 245,
          refTime: 0,
          rate: 1,
          version: version,
        ),
        members: members,
        serverNow: 0,
      ),
    );
  }

  Future<VoidCallback> offer(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 20));
    final retry = find.widgetWithText(OutlinedButton, 'Retry player');
    expect(retry, findsOneWidget);
    client.sent.clear();
    return tester.widget<OutlinedButton>(retry).onPressed!;
  }

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(client.closes, 1);
    expect(tester.takeException(), isNull);
  }
}

void main() {
  testWidgets('the room exposes private bookmarks only in opted-in builds', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final room = _RoomHarness([_Player()]);
    await room.mount(tester);
    final button = find.byTooltip('Private moments');
    if (const bool.fromEnvironment('WP_MOMENTS')) {
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.text('Mark this moment'));
      await tester.pump();
      expect(find.text('Your bookmark'), findsOneWidget);
      expect(find.text('04:05'), findsOneWidget);
      expect(room.client.sent, isEmpty);
    } else {
      expect(button, findsNothing);
    }
    await room.dispose(tester);
  });

  testWidgets('path changes probe only a foreground room and detach on exit', (
    tester,
  ) async {
    late MockStreamHandlerEventSink paths;
    var cancelled = false;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.binding.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('app.watchparty/network_changes'),
      MockStreamHandler.inline(
        onListen: (_, events) {
          paths = events;
        },
        onCancel: (_) {
          cancelled = true;
        },
      ),
    );
    final room = _RoomHarness([_Player()]);
    await room.mount(tester, networkChanges: null);
    expect(room.client.probes, 0);
    paths.success(null);
    await tester.pump();
    expect(room.client.probes, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    paths.success(null);
    await tester.pump();
    expect(room.client.probes, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(room.client.probes, 2);
    await room.dispose(tester);
    expect(cancelled, isTrue);
  });

  testWidgets('a foreground return probes only the mounted room', (
    tester,
  ) async {
    final room = _RoomHarness([_Player()]);
    await room.mount(tester);
    expect(room.client.probes, 0);
    void resume() {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }

    resume();
    await tester.pump();
    expect(room.client.probes, 1);
    await room.dispose(tester);
    resume();
    await tester.pump();
    expect(room.client.probes, 1);
  });

  for (final host in ['me', 'other']) {
    for (final operation in ['cue', 'load', 'seek', 'play', 'pause']) {
      for (final timeout in [false, true]) {
        testWidgets(
          '$host retains recovery through repeated $operation command failures (timeout=$timeout)',
          (tester) async {
            final player = _Player();
            final room = _RoomHarness([player]);
            await room.mount(tester);
            room.welcome(host: host);
            await tester.pump();
            player.emit(
              operation == 'pause' ? PlayerState.playing : PlayerState.paused,
            );
            player.failingCommand = operation;
            player.commandTimeout = timeout;
            final playing = operation == 'load' || operation == 'play';
            final target = PlaybackState(
              mediaId: operation == 'cue' || operation == 'load'
                  ? 'dQw4w9WgXcQ'
                  : 'aqz-KE-bpKQ',
              playing: playing,
              position: 321,
              refTime: 0,
              rate: 1,
              version: 2,
            );
            room.client.incoming.add(StateUpdate(target, by: host));
            await tester.pump();
            room.client.sent.clear();
            for (var i = 0; i < 19; i++) {
              await tester.pump(const Duration(seconds: 1));
            }
            expect(find.text('Retry player'), findsNothing);
            await tester.pump(const Duration(seconds: 1));
            final retry = tester
                .widget<OutlinedButton>(
                  find.widgetWithText(OutlinedButton, 'Retry player'),
                )
                .onPressed!;
            expect(
              room.created,
              1,
              reason: 'Recovery requires an explicit tap',
            );
            expect(
              player.commands.where((command) => command == operation).length,
              greaterThan(2),
            );
            expect(room.client.sent, isEmpty);

            player.failingCommand = null;
            player.emit(playing ? PlayerState.playing : PlayerState.paused);
            room.client.incoming.add(StateUpdate(target, by: host));
            await tester.pump();
            retry();
            await tester.pump(const Duration(seconds: 25));
            expect(room.created, 1);
            expect(find.text('Retry player'), findsNothing);
            await room.dispose(tester);
          },
        );
      }
    }
  }

  for (final host in ['me', 'other']) {
    testWidgets(
      '$host rejects an old command failure across reconnect, title change and calibration',
      (tester) async {
        final player = _Player();
        final room = _RoomHarness([player]);
        final delayed = Completer<void>();
        addTearDown(() {
          if (!delayed.isCompleted) delayed.complete();
        });
        await room.mount(tester);
        room.welcome(host: host);
        await tester.pump();
        player.emit(PlayerState.paused);
        player.pendingSeek = delayed.future;
        final target = PlaybackState(
          mediaId: 'aqz-KE-bpKQ',
          playing: false,
          position: 321,
          refTime: 0,
          rate: 1,
          version: 2,
        );
        room.client.incoming.add(StateUpdate(target, by: host));
        await tester.pump();
        expect(player.seeks, [321.0]);
        room.client.clock.reset();
        room.client.statuses.add(ConnectionStatus.reconnecting);
        room.client.statuses.add(ConnectionStatus.connected);
        room.welcome(host: host, media: 'dQw4w9WgXcQ', version: 3);
        await tester.pump();
        final current = tester.widget<RoomView>(find.byType(RoomView)).session;
        final playback = current.state;
        room.client.sent.clear();
        player.pendingSeek = null;
        delayed.completeError(PlatformException(code: 'retired-seek'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('Calibrating clock…'), findsOneWidget);
        expect(player.targets, hasLength(1));
        expect(player.plays, 0);
        expect(player.pauses, 0);
        expect(room.client.sent, isEmpty);
        room.client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
        room.client.incoming.add(const Pong(clientSent: 0, serverTime: 0));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(player.targets.last, ('cue', 'dQw4w9WgXcQ', 245.0));
        await tester.pump(const Duration(seconds: 25));
        expect(current.state, same(playback));
        expect(find.text('Retry player'), findsNothing);
        expect(room.created, 1);
        expect(room.client.sent, isEmpty);
        await room.dispose(tester);
      },
    );
  }

  for (final host in ['me', 'other']) {
    for (final failure in ['platform', 'timeout']) {
      for (final nativeState in [PlayerState.paused, PlayerState.cued]) {
        testWidgets(
          '$host gets local-only recovery after repeated $failure corrections while $nativeState',
          (tester) async {
            final retired = _Player();
            final replacement = _Player();
            final room = _RoomHarness([retired, replacement]);
            final delayed = Completer<double>();
            addTearDown(() {
              if (!delayed.isCompleted) delayed.complete(999);
            });
            await room.mount(tester);
            room.welcome(host: host);
            await tester.pump();
            retired.emit(nativeState);
            replacement.emit(PlayerState.paused);
            final before = tester.widget<RoomView>(find.byType(RoomView));
            final playback = before.session.state;
            before.chatInput.text = 'Keep this draft';
            if (failure == 'platform') {
              retired.failedReads = 100;
            } else {
              retired.pendingRead = delayed.future;
            }
            room.client.incoming.add(StateUpdate(playback, by: host));
            await tester.pump();
            if (failure == 'timeout') {
              await tester.pump(const Duration(seconds: 5));
            }
            room.client.sent.clear();
            for (var i = 0; i < 19; i++) {
              await tester.pump(const Duration(seconds: 1));
            }
            expect(find.text('Retry player'), findsNothing);
            await tester.pump(const Duration(seconds: 1));
            final retry = find.widgetWithText(OutlinedButton, 'Retry player');
            expect(retry, findsOneWidget);
            expect(room.created, 1, reason: 'Never retry automatically');
            expect(retired.targets, hasLength(1));
            expect(retired.reads, greaterThan(2));
            final staleTap = tester.widget<OutlinedButton>(retry).onPressed!;
            await tester.tap(retry);
            await tester.pump();
            await tester.pump(const Duration(seconds: 1));
            staleTap();
            delayed.complete(999);
            await tester.pump();
            final after = tester.widget<RoomView>(find.byType(RoomView));
            expect(room.created, 2);
            expect(retired.closes, 1);
            expect(after.session, same(before.session));
            expect(after.session.state, same(playback));
            expect(after.chatInput.text, 'Keep this draft');
            expect(replacement.targets.single, ('cue', 'aqz-KE-bpKQ', 245.0));
            expect(replacement.seeks, isEmpty);
            expect(room.client.sent, isEmpty);
            expect(find.text('Retry player'), findsNothing);
            await room.dispose(tester);
          },
        );
      }
    }
  }

  for (final host in ['me', 'other']) {
    testWidgets(
      '$host starts a fresh retry deadline when same-state seek fails again after recovery',
      (tester) async {
        final player = _Player();
        final room = _RoomHarness([player]);
        await room.mount(tester);
        room.welcome(host: host);
        player.emit(PlayerState.paused);
        await tester.pump();
        final session = tester.widget<RoomView>(find.byType(RoomView)).session;
        expect(session.isHost, host == 'me');
        final renderer = tester.state<_RendererState>(find.byType(_Renderer));
        final retry = find.widgetWithText(OutlinedButton, 'Retry player');
        player.position = 0;
        player.failingCommand = 'seek';
        room.client.incoming.add(StateUpdate(session.state, by: host));
        await tester.pump();
        expect(player.seeks, [245.0]);
        for (var i = 0; i < 19; i++) {
          await tester.pump(const Duration(seconds: 1));
          final recovery = tester.widget<PlayerRecovery>(
            find.byType(PlayerRecovery),
          );
          expect(recovery.commandPending!.value, isFalse);
          expect(recovery.correctionFailed!.value, isTrue);
          expect(retry, findsNothing);
        }
        await tester.pump(const Duration(seconds: 1));
        expect(retry, findsOneWidget);
        expect(player.seeks.length, greaterThanOrEqualTo(20));
        expect(player.position, 0, reason: 'Rejected seeks never succeeded');
        expect(
          room.created,
          1,
          reason: 'Never replace the renderer automatically',
        );
        expect(player.closes, 0);
        expect(
          tester.state<_RendererState>(find.byType(_Renderer)),
          same(renderer),
        );
        final staleTap = tester.widget<OutlinedButton>(retry).onPressed!;

        player.failingCommand = null;
        room.client.incoming.add(StateUpdate(session.state, by: host));
        await tester.pump();
        expect(player.position, 245);
        final recovered = tester.widget<PlayerRecovery>(
          find.byType(PlayerRecovery),
        );
        expect(recovered.commandPending!.value, isFalse);
        expect(recovered.correctionFailed!.value, isFalse);
        expect(retry, findsNothing);
        staleTap();
        await tester.pump(const Duration(seconds: 25));
        expect(retry, findsNothing);
        expect(room.created, 1);

        player.position = 0;
        player.failingCommand = 'seek';
        room.client.incoming.add(StateUpdate(session.state, by: host));
        await tester.pump();
        staleTap();
        for (var i = 0; i < 19; i++) {
          await tester.pump(const Duration(seconds: 1));
          expect(retry, findsNothing);
        }
        await tester.pump(const Duration(seconds: 1));
        expect(retry, findsOneWidget);
        expect(
          room.created,
          1,
          reason: 'A new failure needs its own retry tap',
        );
        expect(player.closes, 0);
        expect(room.client.starts, 1);
        expect(room.client.sent.where((m) => m['op'] != 'heartbeat'), isEmpty);
        expect(tester.takeException(), isNull);
        await room.dispose(tester);
      },
    );
  }

  testWidgets(
    'successful correction clears failure and rejects retained retry',
    (tester) async {
      final player = _Player();
      final room = _RoomHarness([player]);
      await room.mount(tester);
      player.emit(PlayerState.paused);
      player.failedReads = 100;
      final session = tester.widget<RoomView>(find.byType(RoomView)).session;
      room.client.incoming.add(StateUpdate(session.state, by: 'me'));
      await tester.pump();
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      final tap = tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'Retry player'),
          )
          .onPressed!;
      player.failedReads = 0;
      room.client.incoming.add(StateUpdate(session.state, by: 'me'));
      await tester.pump();
      room.client.sent.clear();
      tap();
      await tester.pump(const Duration(seconds: 25));
      expect(room.created, 1);
      expect(find.text('Retry player'), findsNothing);
      expect(room.client.sent.where((m) => m['op'] != 'heartbeat'), isEmpty);
      await room.dispose(tester);
    },
  );

  for (final change in ['title', 'role', 'reconnect', 'dispose']) {
    testWidgets('$change invalidates a failed-correction retry callback', (
      tester,
    ) async {
      final player = _Player();
      final room = _RoomHarness([player]);
      await room.mount(tester);
      player.emit(PlayerState.cued);
      player.failedReads = 100;
      final session = tester.widget<RoomView>(find.byType(RoomView)).session;
      room.client.incoming.add(StateUpdate(session.state, by: 'me'));
      await tester.pump();
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      final tap = tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'Retry player'),
          )
          .onPressed!;
      switch (change) {
        case 'title':
          room.welcome(media: 'dQw4w9WgXcQ', version: 2);
        case 'role':
          room.client.incoming.add(
            const MembersUpdate(_RoomHarness.members, host: 'other'),
          );
        case 'reconnect':
          room.client.statuses.add(ConnectionStatus.reconnecting);
        case 'dispose':
          await tester.pumpWidget(const SizedBox.shrink());
      }
      tap();
      await tester.pump();
      expect(room.created, 1);
      expect(find.text('Retry player'), findsNothing);
      if (change != 'dispose') {
        await room.dispose(tester);
      } else {
        expect(tester.takeException(), isNull);
      }
    });
  }

  for (final change in ['title', 'role', 'reconnect', 'dispose']) {
    testWidgets(
      'late renderer failure after $change cannot offer stale recovery',
      (tester) async {
        final player = _Player();
        final room = _RoomHarness([player]);
        final delayed = Completer<double>();
        await room.mount(tester);
        player.emit(PlayerState.cued);
        player.pendingRead = delayed.future;
        final session = tester.widget<RoomView>(find.byType(RoomView)).session;
        room.client.incoming.add(StateUpdate(session.state, by: 'me'));
        await tester.pump();
        switch (change) {
          case 'title':
            room.welcome(media: 'dQw4w9WgXcQ', version: 2);
          case 'role':
            room.client.incoming.add(
              const MembersUpdate(_RoomHarness.members, host: 'other'),
            );
          case 'reconnect':
            room.client.statuses.add(ConnectionStatus.reconnecting);
          case 'dispose':
            await tester.pumpWidget(const SizedBox.shrink());
        }
        player.pendingRead = null;
        delayed.completeError(PlatformException(code: 'retired-read'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 25));
        expect(room.created, 1);
        expect(find.text('Retry player'), findsNothing);
        expect(tester.takeException(), isNull);
        if (change != 'dispose') await room.dispose(tester);
      },
    );
  }

  testWidgets('local retry and replacement await a fresh playback reading', (
    tester,
  ) async {
    final replacement = _Player();
    final room = _RoomHarness([_Player(), replacement]);
    await room.mount(tester, playing: true);
    final retry = await room.offer(tester);
    expect(find.textContaining('Synced •'), findsNothing);
    expect(find.text('Checking playback…'), findsOneWidget);
    retry();
    await tester.pump();
    expect(find.textContaining('Synced •'), findsNothing);
    final reading = Completer<double>();
    replacement.pendingRead = reading.future;
    replacement.emit(PlayerState.playing);
    // Inject a synthetic measurement into the replacement's diagnostic
    // window. A fake timer does not advance the renderer's wall clock.
    await tester.tap(find.byTooltip('Sync stats'));
    await tester.pumpAndSettle();
    final sheet = find.byType(SyncStatsSheet);
    final stats = tester.widget<SyncStatsSheet>(sheet).stats;
    Navigator.of(tester.element(sheet)).pop();
    await tester.pumpAndSettle();
    void sample(int ageMs) => stats.add(
      DriftSample(
        at: DateTime.now().millisecondsSinceEpoch - ageMs,
        drift: .1,
        corrected: false,
      ),
    );
    sample(5000);
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('Synced •'), findsNothing);
    sample(0);
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('Synced •'), findsOneWidget);
    room.client.clock.reset();
    room.client.statuses.add(ConnectionStatus.reconnecting);
    room.client.statuses.add(ConnectionStatus.connected);
    room.welcome(playing: true, version: 2);
    await tester.pump();
    expect(find.textContaining('Synced •'), findsNothing);
    room.client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
    room.client.incoming.add(const Pong(clientSent: 0, serverTime: 0));
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('Synced •'), findsNothing);
    expect(stats.samples, hasLength(2));
    await room.dispose(tester);
    reading.complete(245);
    await tester.pump();
  });

  for (final playing in [false, true]) {
    testWidgets('sync status waits for first pong (playing=$playing)', (
      tester,
    ) async {
      final room = _RoomHarness([_Player()]);
      room.client.clock.reset();
      await room.mount(tester, playing: playing);
      expect(find.text('Calibrating clock…'), findsOneWidget);
      expect(find.textContaining('Synced •'), findsNothing);
      expect(find.textContaining('Paused •'), findsNothing);
      final session = tester.widget<RoomView>(find.byType(RoomView)).session;
      var notifications = 0;
      session.addListener(() => notifications++);
      void pong() {
        room.client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
        room.client.incoming.add(const Pong(clientSent: 0, serverTime: 0));
      }

      pong();
      await tester.pump();
      expect(find.text('Calibrating clock…'), findsNothing);
      expect(
        find.textContaining(playing ? 'Checking playback' : 'Paused •'),
        findsOneWidget,
      );
      expect(notifications, 1);
      pong();
      await tester.pump();
      expect(
        notifications,
        1,
        reason: 'Later pongs do not rebuild the whole room',
      );
      room.client.clock.reset();
      room.client.statuses.add(ConnectionStatus.reconnecting);
      room.client.statuses.add(ConnectionStatus.connected);
      room.welcome(playing: playing, version: 2);
      await tester.pump();
      expect(find.text('Calibrating clock…'), findsOneWidget);
      final beforePong = notifications;
      pong();
      await tester.pump();
      expect(find.text('Calibrating clock…'), findsNothing);
      expect(notifications, beforePong + 1);
      await room.dispose(tester);
    });
  }

  testWidgets(
    'a stalled manual resync can be retried without overlapping seeks',
    (tester) async {
      final first = _Player();
      final replacement = _Player();
      final room = _RoomHarness([first, replacement]);
      await room.mount(tester);
      first.emit(PlayerState.paused);
      final pending = Completer<void>();
      addTearDown(() {
        if (!pending.isCompleted) pending.complete();
      });
      first.pendingSeek = pending.future;
      final original = tester.widget<RoomView>(find.byType(RoomView));
      original.chatInput.text = 'Still drafting';
      original.onResync();
      await tester.pump();
      expect(first.seeks, [245.0]);
      final retry = await room.offer(tester);
      original.onResync();
      await tester.pump();
      await tester.pump();
      expect(
        find.text('Already syncing. Try again in a moment.'),
        findsOneWidget,
      );
      expect(first.seeks, [245.0]);
      retry();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(replacement.targets.single, ('cue', 'aqz-KE-bpKQ', 245.0));
      original.onResync();
      pending.complete();
      await tester.pump();
      expect(replacement.seeks, isEmpty);
      expect(first.closes, 1);
      expect(room.created, 2);
      final current = tester.widget<RoomView>(find.byType(RoomView));
      expect(current.session, same(original.session));
      expect(current.chatInput.text, 'Still drafting');
      expect(room.client.sent, isEmpty);
      await room.dispose(tester);
    },
  );

  testWidgets('after a manual seek fails the latest room update still runs', (
    tester,
  ) async {
    final player = _Player();
    final room = _RoomHarness([player]);
    await room.mount(tester);
    player.emit(PlayerState.paused);
    final pending = Completer<void>();
    addTearDown(() {
      if (!pending.isCompleted) pending.complete();
    });
    player.pendingSeek = pending.future;
    final screen = tester.widget<RoomView>(find.byType(RoomView));
    screen.onResync();
    await tester.pump();
    expect(player.seeks, [245.0]);
    room.welcome(media: 'dQw4w9WgXcQ', version: 2);
    await tester.pump();
    expect(player.targets, hasLength(1));
    pending.completeError(PlatformException(code: 'unavailable'));
    await tester.pump();
    expect(player.targets.last, ('cue', 'dQw4w9WgXcQ', 245.0));
    await tester.pump(const Duration(seconds: 21));
    expect(find.text('Retry player'), findsNothing);
    expect(room.created, 1);
    await room.dispose(tester);
  });

  for (final scenario in [
    ('seek', PlayerState.paused),
    ('cue', PlayerState.playing),
    ('cue', PlayerState.buffering),
  ]) {
    testWidgets(
      'manual recovery preserves the room when ${scenario.$1} stalls with native ${scenario.$2.name}',
      (tester) async {
        final retired = _Player();
        final replacement = _Player();
        final room = _RoomHarness([retired, replacement]);
        final pending = Completer<void>();
        addTearDown(() {
          if (!pending.isCompleted) pending.complete();
        });
        await room.mount(tester);
        final original = tester.widget<RoomView>(find.byType(RoomView));
        final session = original.session;
        original.chatInput.text = 'Keep my chat draft';
        original.videoInput.text = 'Keep my video draft';
        final renderer = tester.state<_RendererState>(find.byType(_Renderer));
        retired.emit(scenario.$2);
        final media = scenario.$1 == 'cue' ? 'dQw4w9WgXcQ' : 'aqz-KE-bpKQ';
        if (scenario.$1 == 'cue') {
          retired.pendingCue = pending.future;
        } else {
          retired.pendingSeek = pending.future;
        }
        final target = PlaybackState(
          mediaId: media,
          playing: false,
          position: 321,
          refTime: 0,
          rate: 1,
          version: 2,
        );
        room.client.incoming.add(StateUpdate(target, by: 'other'));
        await tester.pump();
        expect(retired.targets.length, scenario.$1 == 'cue' ? 2 : 1);
        expect(retired.seeks, scenario.$1 == 'seek' ? [321.0] : isEmpty);
        expect(find.text('Retry player'), findsNothing);
        // A tap from the previous sync card cannot overtake a native command.
        original.onResync();
        await tester.pump(const Duration(seconds: 5));
        expect(find.text('Retry player'), findsNothing);
        await tester.pump(const Duration(seconds: 20));
        final retry = find.widgetWithText(OutlinedButton, 'Retry player');
        expect(retry, findsOneWidget);
        // Waiting must never send a second command into the stuck controller.
        expect(retired.targets.length, scenario.$1 == 'cue' ? 2 : 1);
        expect(retired.seeks, scenario.$1 == 'seek' ? [321.0] : isEmpty);
        final staleTap = tester.widget<OutlinedButton>(retry).onPressed!;
        room.client.sent.clear();
        await tester.tap(retry);
        await tester.pump();
        staleTap();
        await tester.pump(const Duration(seconds: 1));
        expect(room.created, 2);
        expect(retired.closes, 1);
        expect(renderer.disposed, isTrue);
        expect(replacement.targets.single, ('cue', media, 321.0));
        expect(replacement.seeks, isEmpty);
        expect(find.text('Retry player'), findsNothing);
        final recovered = tester.widget<RoomView>(find.byType(RoomView));
        expect(recovered.session, same(session));
        expect(recovered.session.state, same(target));
        expect(recovered.chatInput.text, 'Keep my chat draft');
        expect(recovered.videoInput.text, 'Keep my video draft');
        expect(room.client.starts, 1);
        expect(room.client.closes, 0);
        expect(room.client.sent, isEmpty);

        // Native completion after disposal cannot finish an old play/pause
        // continuation or alter the recovered room and controller.
        pending.complete();
        retired.emit(PlayerState.playing);
        staleTap();
        await tester.pump();
        expect(retired.plays, 0);
        expect(retired.pauses, 0);
        expect(retired.targets.length, scenario.$1 == 'cue' ? 2 : 1);
        expect(retired.seeks, scenario.$1 == 'seek' ? [321.0] : isEmpty);
        expect(retired.changes.hasListener, isFalse);
        expect(replacement.targets, [('cue', media, 321.0)]);
        expect(replacement.seeks, isEmpty);
        expect(room.created, 2);
        expect(session.state, same(target));
        expect(room.client.sent, isEmpty);
        await room.dispose(tester);
      },
    );
  }

  testWidgets('responsive seek and cue never offer manual recovery', (
    tester,
  ) async {
    final player = _Player();
    final room = _RoomHarness([player]);
    await room.mount(tester);
    player.emit(PlayerState.paused);
    room.client.incoming.add(
      StateUpdate(
        PlaybackState(
          mediaId: 'aqz-KE-bpKQ',
          playing: false,
          position: 321,
          refTime: 0,
          rate: 1,
          version: 2,
        ),
        by: 'other',
      ),
    );
    await tester.pump();
    expect(player.seeks, [321.0]);
    await tester.pump(const Duration(seconds: 25));
    expect(find.text('Retry player'), findsNothing);
    room.welcome(media: 'dQw4w9WgXcQ', version: 3);
    await tester.pump();
    expect(player.targets.last, ('cue', 'dQw4w9WgXcQ', 245.0));
    await tester.pump(const Duration(seconds: 25));
    expect(find.text('Retry player'), findsNothing);
    expect(room.created, 1);
    await room.dispose(tester);
  });
  testWidgets(
    'failed replacement can retry again despite native close errors',
    (tester) async {
      final retired = _Player();
      final failed = _Player()..failedReads = 1;
      final recovered = _Player();
      final room = _RoomHarness([retired, failed, recovered]);
      await room.mount(tester);
      final session = tester.widget<RoomView>(find.byType(RoomView)).session;
      final firstTap = await room.offer(tester);
      firstTap();
      await tester.pump();
      retired.closing.completeError(PlatformException(code: 'close-failed'));
      await tester.pump();
      // The replacement rejected its first position read. The existing sync
      // tick must retry initialization, and a stuck renderer can still be replaced.
      await tester.pump(const Duration(seconds: 1));
      expect(failed.failedReads, 0);
      expect(failed.targets, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(failed.targets.single, ('cue', 'aqz-KE-bpKQ', 245.0));
      final secondTap = await room.offer(tester);
      secondTap();
      await tester.pump();
      failed.closing.completeError(PlatformException(code: 'close-failed'));
      firstTap();
      secondTap();
      await tester.pump(const Duration(seconds: 1));
      expect(room.created, 3);
      expect(retired.closes, 1);
      expect(failed.closes, 1);
      expect(recovered.targets.single, ('cue', 'aqz-KE-bpKQ', 245.0));
      expect(
        tester.widget<RoomView>(find.byType(RoomView)).session,
        same(session),
      );
      expect(room.client.sent, isEmpty);
      expect(room.client.starts, 1);
      await room.dispose(tester);
      expect(recovered.closes, 1);
    },
  );

  for (final change in ['unchanged room', 'media', 'reconnect', 'handoff']) {
    testWidgets('recovery discards a retired read across $change', (
      tester,
    ) async {
      final retired = _Player();
      final replacement = _Player();
      final room = _RoomHarness([retired, replacement]);
      await room.mount(tester);
      final staleTap = await room.offer(tester);
      final pending = Completer<double>();
      retired.pendingRead = pending.future;
      final reads = retired.reads;
      // A room correction is still reading the retiring player when retry
      // replaces it. Its late answer must never reach the replacement or room.
      final session = tester.widget<RoomView>(find.byType(RoomView)).session;
      room.client.incoming.add(StateUpdate(session.state, by: 'other'));
      await tester.pump();
      expect(retired.reads, reads + 1);
      staleTap();
      await tester.pump();
      switch (change) {
        case 'media':
          room.welcome(media: 'dQw4w9WgXcQ', version: 2);
        case 'reconnect':
          room.client.statuses.add(ConnectionStatus.reconnecting);
          staleTap();
          room.client.statuses.add(ConnectionStatus.connected);
          room.welcome(host: 'other', media: 'dQw4w9WgXcQ', version: 2);
        case 'handoff':
          room.client.incoming.add(
            const MembersUpdate(_RoomHarness.members, host: 'other'),
          );
      }
      pending.complete(999);
      staleTap();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(room.created, 2);
      expect(retired.targets, [('cue', 'aqz-KE-bpKQ', 245.0)]);
      expect(retired.seeks, isEmpty);
      final media = change == 'media' || change == 'reconnect'
          ? 'dQw4w9WgXcQ'
          : 'aqz-KE-bpKQ';
      expect(replacement.targets.last, ('cue', media, 245.0));
      expect(retired.changes.hasListener, isFalse);
      expect(room.client.sent, isEmpty);
      expect(room.client.starts, 1);
      expect(session.isHost, change == 'media' || change == 'unchanged room');
      expect(session.ready, isTrue);
      await room.dispose(tester);
    });
  }

  testWidgets(
    'a guest reconnects before recovering a stuck seek on the new host title',
    (tester) async {
      final retired = _Player();
      final replacement = _Player();
      final room = _RoomHarness([retired, replacement]);
      final pending = Completer<void>();
      addTearDown(() {
        if (!pending.isCompleted) pending.complete();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      });
      await room.mount(tester);
      room.welcome(host: 'old-host');
      await tester.pump();
      retired.emit(PlayerState.paused);
      final original = tester.widget<RoomView>(find.byType(RoomView));
      final session = original.session;
      final renderer = tester.state<_RendererState>(find.byType(_Renderer));
      expect(session.isHost, isFalse);
      original.chatInput.text = 'Keep my guest draft';
      original.videoInput.text = 'Keep my video suggestion';
      retired.pendingSeek = pending.future;
      original.onResync();
      await tester.pump();
      expect(retired.seeks, [245.0]);
      final staleTap = await room.offer(tester);

      room.client.statuses.add(ConnectionStatus.reconnecting);
      await tester.pump();
      staleTap();
      await tester.pump(const Duration(seconds: 25));
      expect(session.ready, isFalse);
      expect(room.created, 1);
      expect(find.text('Retry player'), findsNothing);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      room.client.statuses.add(ConnectionStatus.connected);
      final target = PlaybackState(
        mediaId: 'dQw4w9WgXcQ',
        playing: false,
        position: 87,
        refTime: 0,
        rate: 1,
        version: 1,
      );
      room.client.incoming.add(
        Welcome(
          you: _RoomHarness.members.single,
          host: 'new-host',
          state: target,
          members: _RoomHarness.members,
          serverNow: 0,
        ),
      );
      await tester.pump(const Duration(seconds: 25));
      staleTap();
      expect(session.ready, isTrue);
      expect(session.hostId, 'new-host');
      expect(session.isHost, isFalse);
      expect(session.state, same(target));
      expect(room.created, 1);
      expect(find.text('Retry player'), findsNothing);
      expect(retired.targets, [('cue', 'aqz-KE-bpKQ', 245.0)]);
      expect(retired.seeks, [245.0]);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 19));
      expect(find.text('Retry player'), findsNothing);
      staleTap();
      expect(room.created, 1);
      await tester.pump(const Duration(seconds: 1));
      final retry = find.widgetWithText(OutlinedButton, 'Retry player');
      expect(retry, findsOneWidget);
      await tester.tap(retry);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(room.created, 2);
      expect(renderer.disposed, isTrue);
      expect(retired.closes, 1);
      expect(retired.closing.isCompleted, isFalse);
      expect(replacement.targets, [('cue', 'dQw4w9WgXcQ', 87.0)]);
      expect(replacement.seeks, isEmpty);
      final recovered = tester.widget<RoomView>(find.byType(RoomView));
      expect(recovered.session, same(session));
      expect(recovered.chatInput.text, 'Keep my guest draft');
      expect(recovered.videoInput.text, 'Keep my video suggestion');
      expect(room.client.starts, 1);
      expect(room.client.closes, 0);
      expect(room.client.sent, isEmpty);

      pending.complete();
      retired.emit(PlayerState.playing);
      staleTap();
      await tester.pump();
      expect(retired.changes.hasListener, isFalse);
      expect(retired.plays, 0);
      expect(retired.pauses, 0);
      expect(replacement.targets, [('cue', 'dQw4w9WgXcQ', 87.0)]);
      expect(session.state, same(target));
      expect(room.created, 2);
      expect(room.client.sent, isEmpty);

      replacement.emit(PlayerState.paused);
      room.client.incoming.add(
        StateUpdate(
          PlaybackState(
            mediaId: target.mediaId,
            playing: true,
            position: 87,
            refTime: 0,
            rate: 1,
            version: 2,
          ),
          by: 'new-host',
        ),
      );
      await tester.pump();
      expect(replacement.targets, [('cue', 'dQw4w9WgXcQ', 87.0)]);
      expect(replacement.plays, 1);
      expect(replacement.position, 87);
      expect(session.state.mediaId, 'dQw4w9WgXcQ');
      expect(session.state.playing, isTrue);
      expect(room.client.sent, isEmpty);
      await room.dispose(tester);
    },
  );

  for (final host in [true, false]) {
    testWidgets(
      'Retry player replaces the renderer and recovers the ${host ? 'host' : 'guest'} without replacing the room',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 1800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final client = _Client();
        final retired = _Player();
        final replacement = _Player();
        final players = [retired, replacement];
        var created = 0;
        addTearDown(() async {
          for (final player in players) {
            if (!player.closing.isCompleted) player.closing.complete();
            await player.changes.close();
          }
        });
        await tester.pumpWidget(
          app(
            await testPrefs(),
            PartyScreen.testing(
              api: fakeApi({
                'GET /api/voice': {'enabled': true},
              }),
              code: 'ABCDEFGH',
              title: 'Movie night',
              clientFactory: () => client,
              playerFactory: () => players[created++],
              playerBuilder: _Renderer.new,
            ),
          ),
        );
        final playback = PlaybackState(
          mediaId: 'aqz-KE-bpKQ',
          playing: !host,
          position: 245,
          refTime: 0,
          rate: 1,
          version: 1,
        );
        client.incoming.add(
          Welcome(
            you: const Member(id: 'me', name: 'Me'),
            host: host ? 'me' : 'other',
            state: playback,
            members: const [Member(id: 'me', name: 'Me')],
            serverNow: 0,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        final room = tester.widget<RoomView>(find.byType(RoomView));
        final session = room.session;
        final voice = room.voice;
        expect(voice, isNotNull);
        room.chatInput.text = 'Unsent chat';
        room.videoInput.text = 'Unsubmitted video';
        final renderer = tester.state<_RendererState>(find.byType(_Renderer));
        expect(renderer.controller, same(retired));
        expect(retired.targets.single, (
          host ? 'cue' : 'load',
          'aqz-KE-bpKQ',
          245.0,
        ));
        await tester.pump(const Duration(seconds: 19));
        final retry = find.widgetWithText(OutlinedButton, 'Retry player');
        expect(retry, findsOneWidget);
        final staleTap = tester.widget<OutlinedButton>(retry).onPressed!;
        client.sent.clear();
        await tester.tap(retry);
        await tester.pump();
        expect(created, 2);
        expect(retired.closes, 1);
        expect(retired.closing.isCompleted, isFalse);
        expect(renderer.disposed, isTrue);
        final newRenderer = tester.state<_RendererState>(
          find.byType(_Renderer),
        );
        expect(newRenderer, isNot(same(renderer)));
        expect(newRenderer.controller, same(replacement));
        staleTap();
        await tester.pump(const Duration(seconds: 1));
        expect(created, 2);
        expect(replacement.targets.single, (
          host ? 'cue' : 'load',
          'aqz-KE-bpKQ',
          245.0,
        ));
        expect(retired.changes.hasListener, isFalse);
        final recovered = tester.widget<RoomView>(find.byType(RoomView));
        expect(recovered.session, same(session));
        expect(recovered.session.state, same(playback));
        expect(recovered.session.isHost, host);
        expect(recovered.session.ready, isTrue);
        expect(recovered.voice, same(voice));
        expect(recovered.chatInput.text, 'Unsent chat');
        expect(recovered.videoInput.text, 'Unsubmitted video');
        expect(client.starts, 1);
        expect(client.closes, 0);
        expect(client.sent, isEmpty);
        expect(find.text('Retry player'), findsNothing);
        retired.closing.complete();
        await tester.pump();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(replacement.closes, 1);
        expect(client.closes, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
