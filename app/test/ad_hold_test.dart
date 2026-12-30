import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watch_party/apps/streaming_apps.dart';
import 'package:watch_party/party/ad_hold.dart';
import 'package:watch_party/party/fullscreen_reactions.dart';
import 'package:watch_party/party/hold_banner.dart';
import 'package:watch_party/party/party_screen.dart' show RoomView;
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/party/player_sync.dart';
import 'package:watch_party/party/sync_health.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import 'support/harness.dart';

const video = 'dQw4w9WgXcQ';

class _Client extends PartyClient {
  _Client() : super(uri: () async => Uri.parse('ws://test'));
  final incoming = StreamController<ServerMessage>.broadcast(sync: true);
  final statuses = StreamController<ConnectionStatus>.broadcast(sync: true);
  final sent = <Map<String, Object?>>[];
  int time = 0;
  List<Map<String, Object?>> get holds => [
    for (final m in sent)
      if (m['t'] == 'hold') m,
  ];
  @override
  Stream<ServerMessage> get messages => incoming.stream;
  @override
  Stream<ConnectionStatus> get status => statuses.stream;
  @override
  ConnectionStatus get currentStatus => ConnectionStatus.connected;
  @override
  int serverNow() => time;
  @override
  void start() {}
  @override
  void send(Map<String, Object?> message) => sent.add(message);
  @override
  Future<void> close() async {
    await incoming.close();
    await statuses.close();
    await super.close();
  }
}

class _Player implements YoutubePlayerController {
  final values = StreamController<YoutubePlayerValue>.broadcast(sync: true);
  final states = StreamController<YoutubeVideoState>.broadcast(sync: true);
  final calls = <String>[];
  double position = 0;
  @override
  YoutubePlayerValue value = YoutubePlayerValue(playerState: PlayerState.cued);
  @override
  Stream<YoutubePlayerValue> get stream => values.stream;
  @override
  Stream<YoutubeVideoState> get videoStateStream => states.stream;
  @override
  Future<double> get currentTime async => position;
  void become(PlayerState s) {
    value = YoutubePlayerValue(playerState: s);
    values.add(value);
  }

  @override
  Future<void> loadVideoById({
    required String videoId,
    double? startSeconds,
    double? endSeconds,
  }) async => calls.add('load');
  @override
  Future<void> cueVideoById({
    required String videoId,
    double? startSeconds,
    double? endSeconds,
  }) async => calls.add('cue');
  @override
  Future<void> playVideo() async => calls.add('play');
  @override
  Future<void> pauseVideo() async => calls.add('pause');
  @override
  Future<void> seekTo({
    required double seconds,
    bool allowSeekAhead = false,
  }) async => calls.add('seek');
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// One phone in a room, on the test's clock.
class _Phone {
  _Phone(this.tester, {bool host = false, bool holds = true}) {
    client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
    session = PartySession('ABCDEFGH', client);
    client.statuses.add(ConnectionStatus.connected);
    client.incoming.add(
      Welcome(
        you: const Member(id: 'me', name: 'Me'),
        host: host ? 'me' : 'other',
        state: PlaybackState.empty,
        members: const [
          Member(id: 'me', name: 'Me'),
          Member(id: 'other', name: 'Priya'),
        ],
        holds: holds,
        serverNow: 0,
      ),
    );
    late final PlayerSync next;
    ads = AdHold(
      session,
      player,
      loadedMedia: () => next.loadedMedia,
      now: tester.binding.clock.now,
    );
    sync = next = PlayerSync(
      session,
      player,
      now: tester.binding.clock.now,
      adShowing: () => ads.blocking,
    );
  }
  final WidgetTester tester;
  final client = _Client();
  final player = _Player();
  late final PartySession session;
  late final AdHold ads;
  late final PlayerSync sync;

  void room(int version, {required bool playing, double position = 0}) =>
      client.incoming.add(
        StateUpdate(
          PlaybackState(
            mediaId: video,
            playing: playing,
            position: position,
            refTime: client.time,
            rate: 1,
            version: version,
          ),
          by: 'other',
        ),
      );

  void hold(int version, List<String> from) =>
      client.incoming.add(RoomHold(version: version, from: from));

  /// Let time pass. A playing video reports its position every 100 ms, as the
  /// plugin does; during an ad ([moving] false) that position stands still.
  Future<void> run(int ms, {bool moving = true}) async {
    for (var i = 0; i < ms ~/ 100; i++) {
      client.time += 100;
      if (player.value.playerState == PlayerState.playing) {
        if (moving) player.position += .1;
        player.states.add(
          YoutubeVideoState(
            position: Duration(milliseconds: (player.position * 1000).round()),
          ),
        );
      }
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// In step with a playing room.
  Future<void> watch() async {
    room(1, playing: true);
    await run(100);
    player.become(PlayerState.playing);
    player.position = client.time / 1000;
    await run(5000);
    expect(client.holds, isEmpty);
    player.calls.clear();
  }

  void dispose() {
    ads.dispose();
    sync.dispose();
    session.dispose();
  }
}

Future<Widget> _room(PartySession session, Widget player) async => app(
  await testPrefs(),
  RoomView(
    title: 'Movie night',
    app: StreamingApp.youtube,
    session: session,
    player: player,
    health: ValueNotifier(SyncHealth.ok),
    voice: null,
    events: const [],
    chatInput: TextEditingController(),
    videoInput: TextEditingController(),
    onSend: () {},
    onLoadVideo: () {},
    onResync: () {},
    onStats: () {},
    onInvite: () {},
    onPassRemote: () {},
  ),
);

void main() {
  testWidgets('an ad mid-video holds the room and is left alone', (
    tester,
  ) async {
    final p = _Phone(tester);
    await p.watch();
    await p.run(4500, moving: false);
    final ask = p.client.holds.single;
    expect((ask['on'], ask['version']), (true, 1));
    expect(ask['pos'] as double, closeTo(p.player.position, 1));

    // The room pauses for us. Pausing or seeking now would break the ad.
    p.player.calls.clear();
    p.hold(2, ['me']);
    p.room(2, playing: false, position: p.player.position);
    await p.run(8000, moving: false);
    expect(p.session.heldFor, ['me']);
    expect(p.player.calls, isEmpty);
    expect(p.client.holds, hasLength(1));

    await p.run(1000);
    expect(p.client.holds, hasLength(2));
    expect(p.client.holds.last['on'], isFalse);
    expect(
      p.client.holds.last['pos'] as double,
      closeTo(p.player.position, .6),
    );
    // Still playing while the server's answer travels back.
    expect(p.player.calls, isEmpty);
    p.room(3, playing: true, position: p.player.position);
    await p.run(3000);
    expect(p.session.held, isFalse);
    expect(p.player.calls, isEmpty);
    p.dispose();
  });

  testWidgets('an ad before the video starts holds the room', (tester) async {
    final p = _Phone(tester);
    p.room(1, playing: true);
    await p.run(200);
    p.player.become(PlayerState.unStarted);
    await p.run(4500);
    expect(p.client.holds.single['on'], isTrue);
    expect(p.client.holds.single['pos'] as double, lessThan(1.5));
    p.player.become(PlayerState.playing);
    await p.run(1500);
    expect(p.client.holds.last['on'], isFalse);
    p.dispose();
  });

  testWidgets('a second phone keeps its own ad when the room pauses first', (
    tester,
  ) async {
    final p = _Phone(tester);
    p.room(1, playing: true);
    await p.run(200);
    p.player.become(PlayerState.unStarted);
    await p.run(1500);
    p.player.calls.clear();
    p.hold(2, ['other']);
    p.room(2, playing: false);
    await p.run(3500);
    expect(p.player.calls, isEmpty);
    expect(p.client.holds.single, containsPair('version', 2));
    p.dispose();
  });

  testWidgets('a phone without an ad pauses and waits', (tester) async {
    final p = _Phone(tester);
    await p.watch();
    p.hold(2, ['other']);
    p.room(2, playing: false, position: p.player.position);
    await p.run(200);
    expect(p.player.calls, contains('pause'));
    p.player.become(PlayerState.paused);
    await p.run(20000);
    expect(p.client.holds, isEmpty);
    p.dispose();
  });

  testWidgets('a short stop or a normal seek never holds the room', (
    tester,
  ) async {
    final p = _Phone(tester);
    await p.watch();
    await p.run(1500, moving: false);
    await p.run(2000);
    p.player.become(PlayerState.buffering);
    await p.run(4000);
    p.player.become(PlayerState.playing);
    await p.run(2000);
    expect(p.client.holds, isEmpty);
    p.dispose();
  });

  testWidgets('after the host carries on, the same ad does not hold again', (
    tester,
  ) async {
    final p = _Phone(tester);
    await p.watch();
    await p.run(4500, moving: false);
    p.hold(2, ['me']);
    p.room(2, playing: false, position: p.player.position);
    await p.run(1000, moving: false);
    p.room(3, playing: true, position: p.player.position);
    p.player.calls.clear();
    await p.run(5000, moving: false);
    expect(p.client.holds, hasLength(1));
    expect(p.player.calls, isEmpty);
    // Then it catches up with the room.
    await p.run(3000);
    expect(p.player.calls, contains('seek'));
    p.dispose();
  });

  testWidgets('the host also holds, without sending a pause or a seek', (
    tester,
  ) async {
    final p = _Phone(tester, host: true);
    await p.watch();
    p.client.sent.clear();
    await p.run(4500, moving: false);
    p.hold(2, ['me']);
    p.room(2, playing: false, position: p.player.position);
    await p.run(6000, moving: false);
    await p.run(1000);
    p.room(3, playing: true, position: p.player.position);
    await p.run(3000);
    expect(p.client.holds.map((m) => m['on']), [true, false]);
    expect(
      p.client.sent.where((m) => m['op'] == 'play' || m['op'] == 'pause'),
      isEmpty,
    );
    p.dispose();
  });

  testWidgets('an older server is never sent a hold', (tester) async {
    final p = _Phone(tester, holds: false);
    await p.watch();
    await p.run(10000, moving: false);
    await p.run(2000);
    expect(p.client.holds, isEmpty);
    p.dispose();
  });

  testWidgets('a player that never recovers is handed back to the room', (
    tester,
  ) async {
    final p = _Phone(tester);
    p.room(1, playing: true);
    await p.run(200);
    p.player.become(PlayerState.unStarted);
    await p.run(5000);
    p.player.calls.clear();
    await p.run(80000);
    expect(p.player.calls, isEmpty);
    await p.run(12000);
    expect(p.player.calls, contains('play'));
    expect(p.client.holds, hasLength(1));
    p.dispose();
  });

  testWidgets('the banner names who is waiting; only the host can go on', (
    tester,
  ) async {
    for (final host in [true, false]) {
      final p = _Phone(tester, host: host);
      p.hold(2, ['other']);
      p.room(2, playing: false, position: 42);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: p.session,
              builder: (_, _) => HoldBanner(session: p.session),
            ),
          ),
        ),
      );
      expect(find.textContaining('Priya'), findsOneWidget);
      expect(find.text('Don’t wait'), host ? findsOneWidget : findsNothing);
      if (host) {
        await tester.tap(find.text('Don’t wait'));
        expect(p.client.sent.last, containsPair('op', 'play'));
        expect(p.client.sent.last, containsPair('pos', 42.0));
      }
      p.room(3, playing: true, position: 42);
      await tester.pump();
      expect(find.textContaining('Priya'), findsNothing);
      p.dispose();
    }
  });

  for (final (size, chat) in [
    (phone, true),
    (phone, false),
    (const Size(873, 393), true),
    (const Size(320, 568), true),
  ]) {
    testWidgets('room reactions never touch the player: $size chat=$chat', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final client = _Client();
      final session = PartySession('ABCDEFGH', client);
      client.statuses.add(ConnectionStatus.connected);
      client.incoming.add(
        Welcome(
          you: const Member(id: 'me', name: 'Me'),
          host: 'me',
          state: const PlaybackState(
            mediaId: video,
            playing: false,
            position: 0,
            refTime: 0,
            rate: 1,
            version: 1,
          ),
          members: const [Member(id: 'me', name: 'Me')],
          chatOn: chat,
          serverNow: 0,
        ),
      );
      const playerKey = Key('player');
      await tester.pumpWidget(
        await _room(session, const SizedBox.expand(key: playerKey)),
      );
      final player = tester.getRect(find.byKey(playerKey));
      for (var i = 0; i < 5; i++) {
        client.incoming.add(
          const ReactionReceived(from: 'me', emoji: '😮', at: 0),
        );
      }
      await tester.pump();
      await tester.pump();
      expect(find.text('😮'), findsNWidgets(5));
      for (var t = 0; t < 1500; t += 100) {
        for (final e in find.text('😮').evaluate()) {
          final box = e.renderObject! as RenderBox;
          final rect = MatrixUtils.transformRect(
            box.getTransformTo(null),
            Offset.zero & box.size,
          );
          expect(rect.overlaps(player), isFalse, reason: '$rect at $t ms');
        }
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpWidget(const SizedBox.shrink());
      session.dispose();
    });
  }

  for (final (name, size, shown) in [
    ('wide phone', const Size(873, 393), true),
    ('portrait', const Size(393, 873), true),
    ('16:9 screen', const Size(640, 360), false),
  ]) {
    testWidgets('full-screen reactions stay off the video: $name', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final reactions = StreamController<ReactionReceived>.broadcast();
      addTearDown(reactions.close);
      await tester.pumpWidget(
        MaterialApp(home: FullscreenReactions(reactions: reactions.stream)),
      );
      final fitted = applyBoxFit(
        BoxFit.contain,
        const Size(16, 9),
        size,
      ).destination;
      final player = Alignment.center.inscribe(fitted, Offset.zero & size);
      for (var i = 0; i < 5; i++) {
        reactions.add(const ReactionReceived(from: 'x', emoji: '🔥', at: 0));
      }
      await tester.pump();
      await tester.pump();
      for (var t = 0; t < 1500; t += 100) {
        final emoji = find.text('🔥').evaluate();
        expect(emoji.isNotEmpty, shown);
        for (final e in emoji) {
          final box = e.renderObject! as RenderBox;
          final rect = MatrixUtils.transformRect(
            box.getTransformTo(null),
            Offset.zero & box.size,
          );
          expect(rect.overlaps(player), isFalse, reason: '$rect at $t ms');
        }
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pump(const Duration(seconds: 2));
    });
  }
}
