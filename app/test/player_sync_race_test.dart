import 'dart:async';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/party/player_sync.dart';
import 'package:watch_party/sync/correction_trace.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

class _Client extends PartyClient {
  _Client() : super(uri: () async => Uri.parse('ws://test'));
  final incoming = StreamController<ServerMessage>.broadcast(sync: true);
  final sent = <Map<String, Object?>>[];
  final statuses = StreamController<ConnectionStatus>.broadcast(sync: true);
  ConnectionStatus connection = ConnectionStatus.connected;
  @override
  Stream<ConnectionStatus> get status => statuses.stream;
  @override
  ConnectionStatus get currentStatus => connection;
  void connectAs(ConnectionStatus next) {
    connection = next;
    if (next != ConnectionStatus.connected) clock.reset();
    statuses.add(next);
  }

  @override
  Stream<ServerMessage> get messages => incoming.stream;
  int serverTimeMs = 0;
  @override
  int serverNow() => serverTimeMs;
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
  final changes = StreamController<YoutubePlayerValue>.broadcast(sync: true);
  final calls = <String>[];
  final targets = <(String, double?)>[];
  Completer<double>? reading;
  int reads = 0;
  double position = 0;
  Completer<void>? seeking;
  Completer<void>? loading;
  Completer<void>? cueing;
  Completer<void>? playback;
  @override
  YoutubePlayerValue value = YoutubePlayerValue(
    playerState: PlayerState.paused,
  );
  @override
  Stream<YoutubePlayerValue> get stream => changes.stream;
  @override
  Future<double> get currentTime {
    reads++;
    return reading?.future ?? Future.value(position);
  }

  @override
  Future<void> cueVideoById({
    required String videoId,
    double? startSeconds,
    double? endSeconds,
  }) async {
    calls.add('cue:$videoId');
    targets.add((videoId, startSeconds));
    await cueing?.future;
  }

  @override
  Future<void> loadVideoById({
    required String videoId,
    double? startSeconds,
    double? endSeconds,
  }) async {
    calls.add('load:$videoId');
    targets.add((videoId, startSeconds));
    await loading?.future;
  }

  @override
  Future<void> pauseVideo() async {
    calls.add('pause');
    final pending = playback;
    if (pending != null) await pending.future;
  }

  @override
  Future<void> playVideo() async {
    calls.add('play');
    final pending = playback;
    if (pending != null) await pending.future;
  }

  @override
  Future<void> seekTo({
    required double seconds,
    bool allowSeekAhead = false,
  }) async {
    calls.add('seek');
    targets.add(('seek', seconds));
    await seeking?.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

PlaybackState state(String media, int version, {bool playing = false}) =>
    PlaybackState(
      mediaId: media,
      playing: playing,
      position: 0,
      refTime: 0,
      rate: 1,
      version: version,
    );

void main() {
  late _Client client;
  late PartySession session;
  late _Player player;
  late PlayerSync sync;
  setUp(() {
    client = _Client();
    client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
    session = PartySession('ABCDEFGH', client);
    client.connectAs(ConnectionStatus.connected);
    client.incoming.add(
      const Welcome(
        you: Member(id: 'guest', name: 'Guest'),
        host: 'host',
        state: PlaybackState.empty,
        members: [],
        serverNow: 0,
      ),
    );
    player = _Player();
    sync = PlayerSync(session, player);
  });
  tearDown(() async {
    sync.dispose();
    session.dispose();
    await player.changes.close();
  });
  void update(PlaybackState next) =>
      client.incoming.add(StateUpdate(next, by: 'host'));

  test('trace is off by default', () {
    expect(sync.trace, isNull);
  });

  for (final exclusion in <TraceExclusion?>[
    null,
    TraceExclusion.buffering,
    TraceExclusion.seekRace,
    TraceExclusion.staleClock,
    TraceExclusion.mediaChanged,
    TraceExclusion.handover,
    TraceExclusion.interrupted,
  ]) {
    testWidgets('shadow guest correction with $exclusion', (tester) async {
      sync.dispose();
      final now = tester.binding.clock.now;
      final start = now().millisecondsSinceEpoch;
      client.clock.reset();
      client.clock.addSample(sentMs: start, serverMs: start, receivedMs: start);
      sync = PlayerSync(session, player, now: now, traceEnabled: true);
      try {
        player.value = YoutubePlayerValue(playerState: PlayerState.playing);
        update(state('dQw4w9WgXcQ', 1, playing: true));
        await tester.runAsync(() => pumpEventQueue());
        await tester.pump();
        for (var i = 0; i < 3; i++) {
          await tester.pump(const Duration(seconds: 1));
        }
        if (exclusion == TraceExclusion.interrupted) {
          player.seeking = Completer<void>();
        }
        client.serverTimeMs = 5000;
        await tester.pump(const Duration(seconds: 1));
        expect(player.targets.last, ('seek', 5.1));
        if (exclusion == TraceExclusion.interrupted) {
          try {
            await tester.pump(const Duration(seconds: 6));
            expect(
              sync.trace!.rows.single.exclusion,
              TraceExclusion.interrupted,
            );
            expect(sync.commandPending.value, isTrue);
            expect(player.calls, ['load:dQw4w9WgXcQ', 'seek']);
          } finally {
            player.seeking!.complete();
            await tester.pump();
          }
          return;
        }
        final prior = sync.stats.samples.length;
        player.position = 5.05;
        switch (exclusion) {
          case TraceExclusion.buffering:
            player.changes.add(
              YoutubePlayerValue(playerState: PlayerState.buffering),
            );
            player.changes.add(player.value);
          case TraceExclusion.seekRace:
            await sync.tryManualResync(() async {});
          case TraceExclusion.staleClock:
            client.clock.reset();
            client.clock.addSample(
              sentMs: start,
              serverMs: start,
              receivedMs: start,
            );
          case TraceExclusion.mediaChanged:
            update(state('aqz-KE-bpKQ', 2, playing: true));
          case TraceExclusion.handover:
            client.incoming.add(const MembersUpdate([], host: 'guest'));
            client.incoming.add(const MembersUpdate([], host: 'host'));
          default:
            break;
        }
        await tester.pump(const Duration(seconds: 1));
        if (exclusion == null) {
          expect(sync.trace!.rows, isEmpty);
          expect(sync.stats.samples, hasLength(prior));
        }
        await tester.pump(const Duration(seconds: 1));
        final row = sync.trace!.rows.single;
        expect(row.exclusion, exclusion);
        expect(row.appliedLeadMs, 100);
        if (exclusion == null) {
          expect(row.readMs! - row.commandMs, 2000);
          expect(row.errorMs, 50);
          expect(player.calls, ['load:dQw4w9WgXcQ', 'seek']);
          expect(sync.stats.samples, hasLength(prior + 1));
        } else {
          expect(row.targetMs, isNull);
        }
        expect(client.sent, isEmpty);
      } finally {
        sync.dispose();
      }
    });
  }

  const rejoinWelcome = Welcome(
    you: Member(id: 'me', name: 'Me'),
    host: 'me',
    state: PlaybackState(
      mediaId: 'dQw4w9WgXcQ',
      playing: false,
      position: 100,
      refTime: 0,
      rate: 1,
      version: 2,
    ),
    members: [],
    serverNow: 0,
  );

  Future<void> readyHost(WidgetTester tester, {bool playing = false}) async {
    sync.dispose();
    session.me = const Member(id: 'me', name: 'Me');
    session.hostId = 'me';
    session.state = state('dQw4w9WgXcQ', 1, playing: playing);
    player.value = YoutubePlayerValue(
      playerState: playing ? PlayerState.playing : PlayerState.paused,
    );
    sync = PlayerSync(session, player, now: tester.binding.clock.now);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 4));
    expect(
      player.calls,
      contains(playing ? 'load:dQw4w9WgXcQ' : 'cue:dQw4w9WgXcQ'),
    );
    expect(player.reads, greaterThan(0));
    client.sent.clear();
  }

  for (final operation in [
    'load',
    'cue',
    'seek',
    'play',
    'pause',
    'companion',
  ]) {
    for (final failure in [false, true]) {
      testWidgets(
        'native $operation stays pending until ${failure ? 'failure' : 'completion'}',
        (tester) async {
          final command = Completer<void>();
          try {
            sync.dispose();
            sync = PlayerSync(session, player, now: tester.binding.clock.now);
            expect(sync.commandPending.value, isFalse);
            if (operation != 'load' && operation != 'cue') {
              update(state('dQw4w9WgXcQ', 1, playing: operation == 'pause'));
              await tester.runAsync(() => pumpEventQueue());
              await tester.pump();
              player.calls.clear();
            }
            final notifications = <bool>[];
            sync.commandPending.addListener(
              () => notifications.add(sync.commandPending.value),
            );
            switch (operation) {
              case 'load':
                player.loading = command;
              case 'cue':
                player.cueing = command;
              case 'seek':
                player.seeking = command;
                player.position = 10;
              case 'play':
              case 'pause':
              case 'companion':
                player.playback = command;
            }
            player.value = YoutubePlayerValue(
              playerState: operation == 'pause'
                  ? PlayerState.playing
                  : PlayerState.paused,
            );
            update(
              state(
                operation == 'companion' ? 'nf:80100172' : 'dQw4w9WgXcQ',
                2,
                playing: operation == 'load' || operation == 'play',
              ),
            );
            await tester.runAsync(() => pumpEventQueue());
            await tester.pump();
            expect(sync.commandPending.value, isTrue);
            expect(notifications.last, isTrue);
            final calls = List<String>.of(player.calls);
            expect(calls, isNotEmpty);

            // A stalled command keeps its place in the controller queue.
            update(state('aqz-KE-bpKQ', 3));
            await tester.pump(const Duration(seconds: 21));
            expect(sync.commandPending.value, isTrue);
            expect(player.calls, calls);
            expect(client.sent, isEmpty);

            player.loading = null;
            player.cueing = null;
            player.seeking = null;
            player.playback = null;
            player.position = 0;
            player.value = YoutubePlayerValue(playerState: PlayerState.paused);
            if (failure) {
              command.completeError(PlatformException(code: 'unavailable'));
            } else {
              command.complete();
            }
            await tester.pump();
            await tester.runAsync(() => pumpEventQueue());
            await tester.pump();
            expect(sync.commandPending.value, isFalse);
            expect(notifications.last, isFalse);
            expect(player.calls.last, 'cue:aqz-KE-bpKQ');
            expect(client.sent, isEmpty);
            expect(tester.takeException(), isNull);
          } finally {
            sync.dispose();
            if (!command.isCompleted) command.complete();
          }
        },
      );
    }
  }

  testWidgets('a position read does not expose a pending native command', (
    tester,
  ) async {
    final reading = Completer<double>();
    try {
      sync.dispose();
      sync = PlayerSync(session, player, now: tester.binding.clock.now);
      player.reading = reading;
      update(state('dQw4w9WgXcQ', 1));
      await tester.pump(const Duration(seconds: 1));
      expect(sync.commandPending.value, isFalse);
      expect(player.calls, isEmpty);
      await tester.pump(const Duration(seconds: 6));
      expect(sync.commandPending.value, isFalse);
      expect(player.calls, isEmpty);
    } finally {
      sync.dispose();
      reading.complete(0);
    }
  });

  for (final failure in [false, true]) {
    testWidgets(
      'disposed native command ${failure ? 'failure' : 'completion'} cannot affect a replacement sync',
      (tester) async {
        final command = Completer<void>();
        final retired = player;
        try {
          sync.dispose();
          sync = PlayerSync(session, player, now: tester.binding.clock.now);
          player.seeking = command;
          update(state('dQw4w9WgXcQ', 1));
          await tester.runAsync(() => pumpEventQueue());
          await tester.pump();
          update(state('dQw4w9WgXcQ', 2, playing: true));
          await tester.runAsync(() => pumpEventQueue());
          await tester.pump();
          expect(player.calls.last, 'seek');
          final pending = sync.commandPending;
          final notifications = <bool>[];
          pending.addListener(() => notifications.add(pending.value));
          expect(pending.value, isTrue);
          sync.dispose();
          expect(notifications, isEmpty);

          player = _Player();
          sync = PlayerSync(session, player, now: tester.binding.clock.now);
          await tester.pump(const Duration(seconds: 1));
          expect(player.calls, ['load:dQw4w9WgXcQ']);
          if (failure) {
            command.completeError(PlatformException(code: 'retired'));
          } else {
            command.complete();
          }
          await tester.pump();
          expect(retired.calls, ['cue:dQw4w9WgXcQ', 'seek']);
          expect(sync.commandPending.value, isFalse);
          expect(notifications, isEmpty);
          expect(client.sent, isEmpty);
          expect(tester.takeException(), isNull);
        } finally {
          sync.dispose();
          if (!command.isCompleted) command.complete();
          await retired.changes.close();
        }
      },
    );
  }

  testWidgets(
    'host tick reads expire without accumulating or reporting late positions',
    (tester) async {
      try {
        await readyHost(tester, playing: true);
        final abandoned = Completer<double>();
        player.reading = abandoned;
        final before = player.reads;
        await tester.pump(const Duration(seconds: 1));
        expect(player.reads, before + 1);
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(seconds: 1));
        }
        expect(player.reads, before + 1);
        expect(client.sent, isEmpty);

        await tester.pump(const Duration(seconds: 1));
        player.reading = null;
        abandoned.complete(999);
        await tester.pump();
        expect(client.sent, isEmpty);
        await tester.pump(const Duration(seconds: 1));
        expect(player.reads, greaterThan(before + 1));
        player.value = YoutubePlayerValue(playerState: PlayerState.paused);
        player.changes.add(player.value);
        await tester.pump();
        expect(client.sent.single['op'], 'pause');
        expect(tester.takeException(), isNull);
      } finally {
        sync.dispose();
      }
    },
  );

  testWidgets('a pending host tick does not swallow a user playback control', (
    tester,
  ) async {
    try {
      await readyHost(tester);
      final pending = Completer<double>();
      player.reading = pending;
      await tester.pump(const Duration(seconds: 1));
      player.reading = null;
      player.value = YoutubePlayerValue(playerState: PlayerState.playing);
      player.changes.add(player.value);
      await tester.pump();
      expect(client.sent.single['op'], 'play');
      pending.complete(0);
      await tester.pump();
    } finally {
      sync.dispose();
    }
  });

  for (final playing in [true, false]) {
    testWidgets(
      'a newer host control supersedes an older tick playing=$playing',
      (tester) async {
        try {
          await readyHost(tester, playing: !playing);
          final older = Completer<double>();
          player.reading = older;
          await tester.pump(const Duration(seconds: 1));
          player.reading = null;
          player.value = YoutubePlayerValue(
            playerState: playing ? PlayerState.playing : PlayerState.paused,
          );
          player.changes.add(player.value);
          await tester.pump();
          expect(client.sent.single['op'], playing ? 'play' : 'pause');
          older.complete(999);
          await tester.pump();
          expect(client.sent, hasLength(1));
        } finally {
          sync.dispose();
        }
      },
    );

    testWidgets(
      'reversed host intent discards pending control playing=$playing',
      (tester) async {
        try {
          await readyHost(tester, playing: !playing);
          final older = Completer<double>();
          player.reading = older;
          player.value = YoutubePlayerValue(
            playerState: playing ? PlayerState.playing : PlayerState.paused,
          );
          player.changes.add(player.value);
          await tester.pump();
          player.reading = null;
          player.value = YoutubePlayerValue(
            playerState: playing ? PlayerState.paused : PlayerState.playing,
          );
          player.changes.add(player.value);
          older.complete(999);
          await tester.pump();
          expect(client.sent, isEmpty);
        } finally {
          sync.dispose();
        }
      },
    );

    testWidgets(
      'periodic ticks preserve pending user intent playing=$playing',
      (tester) async {
        try {
          await readyHost(tester, playing: !playing);
          final pending = Completer<double>();
          player.reading = pending;
          player.value = YoutubePlayerValue(
            playerState: playing ? PlayerState.playing : PlayerState.paused,
          );
          player.changes.add(player.value);
          await tester.pump();
          player.reading = null;
          await tester.pump(const Duration(seconds: 2));
          expect(client.sent, isEmpty);
          pending.complete(7);
          await tester.pump();
          expect(client.sent.single['op'], playing ? 'play' : 'pause');
          expect(client.sent.single['pos'], 7);
        } finally {
          sync.dispose();
        }
      },
    );
  }

  for (final action in ['tick', 'play', 'pause', 'ended']) {
    for (final failure in ['platform', 'timeout', 'deadline']) {
      testWidgets('host $action recovers after a $failure read failure', (
        tester,
      ) async {
        try {
          await readyHost(tester, playing: action != 'play');
          final pending = Completer<double>();
          player.reading = pending;
          if (action == 'tick') {
            await tester.pump(const Duration(seconds: 1));
          } else {
            player.value = YoutubePlayerValue(
              playerState: action == 'play'
                  ? PlayerState.playing
                  : action == 'ended'
                  ? PlayerState.ended
                  : PlayerState.paused,
            );
            player.changes.add(player.value);
            await tester.pump();
          }
          if (failure == 'deadline') {
            // Only this request stalls; later tick reads have their own answers.
            player.reading = null;
            await tester.pump(const Duration(seconds: 5));
            // An expired end read must also release the end-report guard.
            pending.complete(999);
          } else {
            pending.completeError(
              failure == 'platform'
                  ? PlatformException(code: 'player_unavailable')
                  : TimeoutException('player unavailable'),
            );
          }
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(client.sent, isEmpty);

          player.reading = null;
          if (action == 'tick') {
            player.position = 7;
            await tester.pump(const Duration(seconds: 1));
            expect(client.sent.single['op'], 'seek');
            expect(client.sent.single['pos'], 7);
          } else {
            player.changes.add(player.value);
            await tester.pump();
            expect(
              client.sent.single['op'],
              action == 'play' ? 'play' : 'pause',
            );
            expect(client.sent.single['pos'], 0);
          }
        } finally {
          sync.dispose();
        }
      });
    }
  }

  test(
    'a companion update interrupts an older pending YouTube correction',
    () async {
      update(state('dQw4w9WgXcQ', 1));
      await pumpEventQueue();
      expect(player.calls, ['cue:dQw4w9WgXcQ']);
      player.calls.clear();
      player.reading = Completer<double>();
      update(state('aqz-KE-bpKQ', 2, playing: true));
      await pumpEventQueue();
      update(state('nf:80100172', 3));
      await pumpEventQueue();
      player.reading!.complete(0);
      await pumpEventQueue();
      expect(player.calls, ['pause']);
    },
  );

  test('a newer pause prevents an older correction from starting playback after seek', () async {
    update(state('dQw4w9WgXcQ', 1));
    await pumpEventQueue();
    player.calls.clear();
    player.seeking = Completer<void>();
    update(state('dQw4w9WgXcQ', 2, playing: true));
    await pumpEventQueue();
    expect(player.calls, ['seek']);
    update(state('dQw4w9WgXcQ', 3));
    await pumpEventQueue();
    player.seeking!.complete();
    await pumpEventQueue();
    expect(player.calls, isNot(contains('play')));
  });

  for (final change in [
    'handover',
    'disconnect',
    'clock reset',
    'handover and back',
  ]) {
    testWidgets('a pending host control is discarded after $change', (
      tester,
    ) async {
      try {
        await readyHost(tester);
        player.reading = Completer<double>();
        final before = player.reads;
        player.changes.add(
          YoutubePlayerValue(playerState: PlayerState.playing),
        );
        expect(player.reads, before + 1);
        if (change == 'disconnect') {
          client.connectAs(ConnectionStatus.reconnecting);
        } else if (change == 'clock reset') {
          client.clock.reset();
        } else {
          client.incoming.add(const MembersUpdate([], host: 'other'));
          if (change == 'handover and back') {
            client.incoming.add(const MembersUpdate([], host: 'me'));
          }
        }
        player.reading!.complete(5);
        await tester.pump();
        expect(client.sent, isEmpty);
      } finally {
        sync.dispose();
      }
    });
  }

  testWidgets('host controls wait for a fresh welcome even with a new clock', (
    tester,
  ) async {
    try {
      await readyHost(tester);
      client.connectAs(ConnectionStatus.reconnecting);
      client.connectAs(ConnectionStatus.connected);
      client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
      final before = player.reads;
      player.changes.add(YoutubePlayerValue(playerState: PlayerState.playing));
      await tester.pump(const Duration(seconds: 1));
      expect(player.reads, before);
      expect(client.sent, isEmpty);
    } finally {
      sync.dispose();
    }
  });

  test('a guest read cannot correct after reconnect before welcome', () async {
    player.reading = Completer<double>();
    update(state('dQw4w9WgXcQ', 1, playing: true));
    await pumpEventQueue();
    client.connectAs(ConnectionStatus.reconnecting);
    client.connectAs(ConnectionStatus.connected);
    client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
    player.reading!.complete(0);
    await pumpEventQueue();
    expect(player.calls, isEmpty);
  });

  for (final replacement in ['dQw4w9WgXcQ', 'aqz-KE-bpKQ']) {
    testWidgets(
      'guest recovers stalled seek with fresh $replacement position',
      (tester) async {
        final seeking = Completer<void>();
        try {
          sync.dispose();
          sync = PlayerSync(session, player, now: tester.binding.clock.now);
          update(state('dQw4w9WgXcQ', 1));
          await tester.runAsync(() => pumpEventQueue());
          await tester.pump();
          expect(player.calls, ['cue:dQw4w9WgXcQ']);
          player.calls.clear();
          player.targets.clear();
          player.seeking = seeking;
          update(state('dQw4w9WgXcQ', 2, playing: true));
          await tester.runAsync(() => pumpEventQueue());
          await tester.pump();
          expect(player.calls, ['seek']);

          client.connectAs(ConnectionStatus.reconnecting);
          client.connectAs(ConnectionStatus.connected);
          client.incoming.add(
            Welcome(
              you: const Member(id: 'guest', name: 'Guest'),
              host: 'host',
              state: PlaybackState(
                mediaId: replacement,
                playing: false,
                position: 87,
                refTime: 0,
                rate: 1,
                version: 3,
              ),
              members: const [],
              serverNow: 0,
            ),
          );
          await tester.runAsync(() => pumpEventQueue());
          await tester.pump();
          expect(session.clockReady, isFalse);
          // Native commands stay ordered even beyond the read timeout.
          await tester.pump(const Duration(seconds: 6));
          expect(player.calls, ['seek']);
          seeking.complete();
          await tester.runAsync(() => pumpEventQueue());
          await tester.pump();
          expect(player.calls, ['seek']);
          expect(client.sent, isEmpty);

          player.seeking = null;
          client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
          await tester.pump(const Duration(seconds: 1));
          expect(player.calls, [
            'seek',
            replacement == 'dQw4w9WgXcQ' ? 'seek' : 'cue:$replacement',
          ]);
          expect(player.targets.last, (
            replacement == 'dQw4w9WgXcQ' ? 'seek' : replacement,
            87.0,
          ));
          expect(player.calls, isNot(contains('play')));
          expect(client.sent, isEmpty);
          expect(tester.takeException(), isNull);
        } finally {
          sync.dispose();
          if (!seeking.isCompleted) seeking.complete();
        }
      },
    );
  }

  testWidgets('an abandoned read cannot block a fresh welcome indefinitely', (
    tester,
  ) async {
    final abandoned = Completer<double>();
    try {
      sync.dispose();
      sync = PlayerSync(session, player, now: tester.binding.clock.now);
      player.reading = abandoned;
      update(state('dQw4w9WgXcQ', 1, playing: true));
      await tester.pump(const Duration(seconds: 1));
      expect(player.reads, 1);

      client.connectAs(ConnectionStatus.reconnecting);
      client.connectAs(ConnectionStatus.connected);
      client.incoming.add(
        Welcome(
          you: const Member(id: 'guest', name: 'Guest'),
          host: 'host',
          state: state('aqz-KE-bpKQ', 2),
          members: const [],
          serverNow: 0,
        ),
      );
      await tester.pump();
      expect(session.clockReady, isFalse);
      expect(player.calls, isEmpty);
      client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
      player.reading = null;

      // The old read never answers, but the replacement connection recovers.
      await tester.pump(const Duration(seconds: 4));
      expect(player.calls, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(player.calls, ['cue:aqz-KE-bpKQ']);
      expect(client.sent, isEmpty);

      // A late answer cannot issue commands for the abandoned playback.
      abandoned.complete(120);
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(player.calls, ['cue:aqz-KE-bpKQ']);
      expect(client.sent, isEmpty);
    } finally {
      sync.dispose();
      if (!abandoned.isCompleted) abandoned.complete(0);
    }
  });

  for (final (scenario, replacement, playing, disconnect) in [
    ('keeps the same title', 'dQw4w9WgXcQ', false, false),
    (
      'cues the replacement at the paused position',
      'aqz-KE-bpKQ',
      false,
      false,
    ),
    (
      'loads the replacement at the current room time',
      'aqz-KE-bpKQ',
      true,
      false,
    ),
    ('waits after a second disconnect', 'aqz-KE-bpKQ', false, true),
  ]) {
    testWidgets(
      'a guest with a timed-out position read after reconnect $scenario',
      (tester) async {
        final unavailable = Completer<double>();
        try {
          sync.dispose();
          sync = PlayerSync(session, player, now: tester.binding.clock.now);
          update(state('dQw4w9WgXcQ', 1));
          await tester.runAsync(() => pumpEventQueue());
          await tester.pump();
          expect(player.calls, ['cue:dQw4w9WgXcQ']);
          player.calls.clear();
          player.targets.clear();
          player.reading = unavailable;

          client.connectAs(ConnectionStatus.reconnecting);
          client.connectAs(ConnectionStatus.connected);
          client.incoming.add(
            Welcome(
              you: const Member(id: 'guest', name: 'Guest'),
              host: 'host',
              state: PlaybackState(
                mediaId: replacement,
                playing: playing,
                position: 87,
                refTime: 0,
                rate: 1,
                version: 2,
              ),
              members: const [],
              serverNow: 0,
            ),
          );
          await tester.runAsync(() => pumpEventQueue());
          await tester.pump();
          expect(player.calls, isEmpty);
          client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
          final before = player.reads;
          await tester.pump(const Duration(seconds: 1));
          expect(player.reads, before + 1);
          expect(sync.commandPending.value, isFalse);
          await tester.pump(const Duration(seconds: 4));
          expect(player.calls, isEmpty);
          if (disconnect) client.connectAs(ConnectionStatus.reconnecting);

          // The old iframe never reports a position, but it can cue a title.
          client.serverTimeMs = 5000;
          await tester.pump(const Duration(seconds: 1));
          final changedTitle = replacement != 'dQw4w9WgXcQ' && !disconnect;
          final calls = ['${playing ? 'load' : 'cue'}:$replacement'];
          expect(player.calls, changedTitle ? calls : isEmpty);
          expect(
            player.targets,
            changedTitle ? [(replacement, playing ? 92.0 : 87.0)] : isEmpty,
          );
          expect(sync.stats.samples, isEmpty);
          expect(client.sent, isEmpty);

          // An eventual old answer cannot change the selected title.
          unavailable.complete(999);
          await tester.pump();
          expect(player.calls, changedTitle ? calls : isEmpty);
          expect(tester.takeException(), isNull);
        } finally {
          sync.dispose();
          if (!unavailable.isCompleted) unavailable.complete(0);
        }
      },
    );
  }

  testWidgets(
    'guest discards old title reads and follows the first play after reconnect',
    (tester) async {
      final oldTitleRead = Completer<double>();
      final pausedRead = Completer<double>();
      try {
        sync.dispose();
        sync = PlayerSync(session, player, now: tester.binding.clock.now);
        update(state('dQw4w9WgXcQ', 1, playing: true));
        await tester.runAsync(() => pumpEventQueue());
        await tester.pump();
        expect(player.calls, ['load:dQw4w9WgXcQ']);
        player.value = YoutubePlayerValue(playerState: PlayerState.playing);
        player.reading = oldTitleRead;
        final before = player.reads;
        await tester.pump(const Duration(seconds: 1));
        expect(player.reads, before + 1);
        player.calls.clear();
        player.targets.clear();

        client.connectAs(ConnectionStatus.reconnecting);
        client.connectAs(ConnectionStatus.connected);
        client.incoming.add(
          const Welcome(
            you: Member(id: 'guest', name: 'Guest'),
            host: 'host',
            state: PlaybackState(
              mediaId: 'aqz-KE-bpKQ',
              playing: false,
              position: 87,
              refTime: 0,
              rate: 1,
              version: 2,
            ),
            members: [],
            serverNow: 0,
          ),
        );
        await tester.runAsync(() => pumpEventQueue());
        await tester.pump();
        expect(session.clockReady, isFalse);
        expect(player.calls, isEmpty);

        // An old iframe event and read can arrive after the fresh welcome.
        player.value = YoutubePlayerValue(playerState: PlayerState.ended);
        player.changes.add(player.value);
        player.reading = null;
        oldTitleRead.complete(999);
        await tester.pump();
        expect(player.calls, isEmpty);
        client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
        await tester.pump(const Duration(seconds: 1));
        expect(player.calls, ['cue:aqz-KE-bpKQ']);
        expect(player.targets, [('aqz-KE-bpKQ', 87.0)]);

        player.value = YoutubePlayerValue(playerState: PlayerState.paused);
        player.position = 87;
        const sought = PlaybackState(
          mediaId: 'aqz-KE-bpKQ',
          playing: false,
          position: 123,
          refTime: 0,
          rate: 1,
          version: 3,
        );
        update(sought);
        await tester.runAsync(() => pumpEventQueue());
        await tester.pump();
        expect(player.calls, ['cue:aqz-KE-bpKQ', 'seek']);
        expect(player.targets.last, ('seek', 123.0));

        // A paused guest correction must not swallow the host's first Play.
        player.position = 123;
        player.reading = pausedRead;
        final beforePlay = player.reads;
        await tester.pump(const Duration(seconds: 1));
        expect(player.reads, beforePlay + 1);
        update(
          const PlaybackState(
            mediaId: 'aqz-KE-bpKQ',
            playing: true,
            position: 123,
            refTime: 0,
            rate: 1,
            version: 4,
          ),
        );
        await tester.runAsync(() => pumpEventQueue());
        player.reading = null;
        pausedRead.complete(0);
        await tester.pump();
        expect(player.calls, ['cue:aqz-KE-bpKQ', 'seek', 'seek', 'play']);
        expect(player.targets.last, ('seek', 123.0));
        expect(client.sent, isEmpty);
        expect(tester.takeException(), isNull);
      } finally {
        sync.dispose();
        if (!oldTitleRead.isCompleted) oldTitleRead.complete(0);
        if (!pausedRead.isCompleted) pausedRead.complete(0);
      }
    },
  );

  for (final initial in [
    PlayerState.unknown,
    PlayerState.unStarted,
    PlayerState.cued,
  ]) {
    testWidgets('a $initial host cannot rewind a paused room before play', (
      tester,
    ) async {
      sync.dispose();
      client.incoming.add(rejoinWelcome);
      player.value = YoutubePlayerValue(playerState: initial);
      sync = PlayerSync(session, player, now: tester.binding.clock.now);
      try {
        // The iframe can expose zero until the first play, long after the
        // load suppression interval and even the first heartbeat are due.
        for (var i = 0; i < 35; i++) {
          await tester.pump(const Duration(seconds: 1));
        }
        expect(player.calls, ['cue:dQw4w9WgXcQ']);
        expect(client.sent, isEmpty);

        player.position = 100;
        player.value = YoutubePlayerValue(playerState: PlayerState.playing);
        player.changes.add(player.value);
        await tester.pump();
        expect(client.sent.single['op'], 'play');
        expect(client.sent.single['pos'], 100);
      } finally {
        sync.dispose();
      }
    });
  }

  testWidgets('a buffering tick cannot pause the first native play', (
    tester,
  ) async {
    final pending = Completer<double>();
    try {
      await readyHost(tester);
      player.value = YoutubePlayerValue(playerState: PlayerState.buffering);
      player.changes.add(player.value);
      player.reading = pending;
      await tester.pump(const Duration(seconds: 1));

      player.reading = null;
      player.value = YoutubePlayerValue(playerState: PlayerState.playing);
      player.changes.add(player.value);
      pending.complete(0);
      await tester.pump();
      expect(player.calls, ['cue:dQw4w9WgXcQ']);
      expect(client.sent.single['op'], 'play');
    } finally {
      sync.dispose();
      if (!pending.isCompleted) pending.complete(0);
    }
  });

  testWidgets('a pending host read cannot outlive a return to cued', (
    tester,
  ) async {
    try {
      await readyHost(tester);
      final pending = Completer<double>();
      player.reading = pending;
      await tester.pump(const Duration(seconds: 1));
      player.value = YoutubePlayerValue(playerState: PlayerState.cued);
      player.changes.add(player.value);
      player.reading = null;
      pending.complete(50);
      await tester.pump();
      expect(client.sent, isEmpty);

      // A real scrub while paused must still reach the room.
      player.value = YoutubePlayerValue(playerState: PlayerState.paused);
      player.changes.add(player.value);
      player.position = 72;
      await tester.pump(const Duration(seconds: 1));
      expect(client.sent.single['op'], 'seek');
      expect(client.sent.single['pos'], 72);
    } finally {
      sync.dispose();
    }
  });

  for (final playing in [true, false]) {
    for (final reset in [
      PlayerState.unknown,
      PlayerState.cued,
      PlayerState.unStarted,
      PlayerState.buffering,
    ]) {
      testWidgets(
        'a pending host ${playing ? 'play' : 'pause'} cannot survive $reset',
        (tester) async {
          try {
            await readyHost(tester, playing: !playing);
            void emit(PlayerState state) {
              player.value = YoutubePlayerValue(playerState: state);
              player.changes.add(player.value);
            }

            final intent = playing ? PlayerState.playing : PlayerState.paused;
            final stale = Completer<double>();
            player.reading = stale;
            emit(intent);
            emit(reset);
            // The renderer recovers before the old position read returns.
            player.reading = null;
            player.position = 73;
            emit(intent);
            await tester.pump();
            stale.complete(0);
            await tester.pump();

            expect(client.sent, hasLength(1));
            expect(client.sent.single['op'], playing ? 'play' : 'pause');
            expect(client.sent.single['pos'], 73);
          } finally {
            sync.dispose();
          }
        },
      );
    }
  }

  testWidgets('a slow host load settles before it can report a seek', (
    tester,
  ) async {
    final loading = Completer<void>();
    try {
      await readyHost(tester, playing: true);
      player.loading = loading;
      update(
        const PlaybackState(
          mediaId: 'aqz-KE-bpKQ',
          playing: true,
          position: 100,
          refTime: 0,
          rate: 1,
          version: 2,
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(session.state.mediaId, 'aqz-KE-bpKQ');
      expect(player.calls.last, 'load:aqz-KE-bpKQ');
      await tester.pump(const Duration(seconds: 6));
      expect(client.sent, isEmpty);

      // The command completes before the iframe exposes its new position.
      loading.complete();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(client.sent, isEmpty);

      player.position = 100;
      await tester.pump(const Duration(seconds: 3));
      expect(client.sent.where((message) => message['op'] == 'seek'), isEmpty);
      client.sent.clear();
      player.changes.add(YoutubePlayerValue(playerState: PlayerState.paused));
      await tester.pump();
      expect(client.sent.single['op'], 'pause');
    } finally {
      sync.dispose();
      if (!loading.isCompleted) loading.complete();
    }
  });

  testWidgets('a host handover during a load cannot send late controls', (
    tester,
  ) async {
    final loading = Completer<void>();
    try {
      await readyHost(tester, playing: true);
      player.loading = loading;
      update(
        const PlaybackState(
          mediaId: 'aqz-KE-bpKQ',
          playing: true,
          position: 100,
          refTime: 0,
          rate: 1,
          version: 2,
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(player.calls.last, 'load:aqz-KE-bpKQ');
      await tester.pump(const Duration(seconds: 6));
      client.incoming.add(const MembersUpdate([], host: 'other'));
      expect(session.isHost, isFalse);

      loading.complete();
      player.position = 100;
      await tester.pump();
      player.changes.add(YoutubePlayerValue(playerState: PlayerState.paused));
      await tester.pump(const Duration(seconds: 4));
      expect(client.sent, isEmpty);
      expect(player.calls.where((call) => call == 'seek'), isEmpty);
    } finally {
      sync.dispose();
      if (!loading.isCompleted) loading.complete();
    }
  });

  for (final (operation, delaySeek) in [
    ('play', true),
    ('pause', true),
    ('seek', true),
    ('play', false),
    ('pause', false),
  ]) {
    testWidgets(
      'a host $operation settles after a slow ${delaySeek ? 'seek' : 'command'}',
      (tester) async {
        final command = Completer<void>();
        try {
          final playing = operation != 'pause';
          await readyHost(tester, playing: operation != 'play');
          player.seeking = delaySeek ? command : null;
          player.playback = delaySeek ? null : command;
          update(
            PlaybackState(
              mediaId: 'dQw4w9WgXcQ',
              playing: playing,
              position: 100,
              refTime: 0,
              rate: 1,
              version: 2,
            ),
          );
          // setUp creates the session stream outside the widget test clock.
          await tester.runAsync(() => pumpEventQueue());
          await tester.pump();
          expect(player.calls.last, delaySeek ? 'seek' : operation);
          await tester.pump(const Duration(seconds: 6));
          expect(client.sent, isEmpty);

          command.complete();
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));
          expect(client.sent, isEmpty);

          player.position = 100;
          player.value = YoutubePlayerValue(
            playerState: playing ? PlayerState.playing : PlayerState.paused,
          );
          await tester.pump(const Duration(seconds: 2));
          expect(
            client.sent.where((message) => message['op'] == 'seek'),
            isEmpty,
          );
          client.sent.clear();
          player.changes.add(
            YoutubePlayerValue(
              playerState: playing ? PlayerState.paused : PlayerState.playing,
            ),
          );
          await tester.pump();
          expect(client.sent.single['op'], playing ? 'pause' : 'play');
        } finally {
          sync.dispose();
          if (!command.isCompleted) command.complete();
        }
      },
    );
  }

  testWidgets('a slow load stays ordered before a newer title correction', (
    tester,
  ) async {
    final loading = Completer<void>();
    try {
      sync.dispose();
      sync = PlayerSync(session, player, now: tester.binding.clock.now);
      player.loading = loading;
      update(state('dQw4w9WgXcQ', 1, playing: true));
      await tester.pump(const Duration(seconds: 1));
      expect(player.calls, ['load:dQw4w9WgXcQ']);

      update(state('aqz-KE-bpKQ', 2));
      await tester.pump(const Duration(seconds: 6));
      expect(player.calls, ['load:dQw4w9WgXcQ']);

      loading.complete();
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(player.calls, ['load:dQw4w9WgXcQ', 'cue:aqz-KE-bpKQ']);
      expect(client.sent, isEmpty);
    } finally {
      sync.dispose();
      if (!loading.isCompleted) loading.complete();
    }
  });

  for (final change in ['disconnect', 'handover']) {
    test('$change during a correction seek prevents late playback', () async {
      update(state('dQw4w9WgXcQ', 1));
      await pumpEventQueue();
      player.calls.clear();
      player.seeking = Completer<void>();
      update(state('dQw4w9WgXcQ', 2, playing: true));
      await pumpEventQueue();
      expect(player.calls, ['seek']);
      if (change == 'disconnect') {
        client.connectAs(ConnectionStatus.reconnecting);
      } else {
        client.incoming.add(const MembersUpdate([], host: 'guest'));
      }
      player.seeking!.complete();
      await pumpEventQueue();
      expect(player.calls, ['seek']);
    });
  }

  for (final change in ['disconnect', 'clock reset', 'handover and back']) {
    testWidgets('a pending host tick is discarded after $change', (
      tester,
    ) async {
      try {
        await readyHost(tester);
        final before = player.reads;
        player.reading = Completer<double>();
        await tester.pump(const Duration(seconds: 1));
        expect(player.reads, before + 1);
        if (change == 'disconnect') {
          client.connectAs(ConnectionStatus.reconnecting);
        } else if (change == 'clock reset') {
          client.clock.reset();
        } else {
          client.incoming.add(const MembersUpdate([], host: 'other'));
          client.incoming.add(const MembersUpdate([], host: 'me'));
        }
        player.reading!.complete(20);
        await tester.pump();
        expect(client.sent, isEmpty);
      } finally {
        sync.dispose();
      }
    });
  }

  void pong() {
    client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
    client.incoming.add(const Pong(clientSent: 0, serverTime: 0));
  }

  for (final order in ['clock first', 'welcome first', 'same turn']) {
    test('one correction before the safety tick on rejoin ($order)', () async {
      update(state('dQw4w9WgXcQ', 1));
      await pumpEventQueue();
      player.calls.clear();
      final reads = player.reads;
      client.connectAs(ConnectionStatus.reconnecting);
      client.connectAs(ConnectionStatus.connected);
      if (order == 'clock first') {
        pong();
        await pumpEventQueue();
        expect(player.reads, reads);
      }
      client.incoming.add(rejoinWelcome);
      if (order == 'welcome first') {
        await pumpEventQueue();
        expect(player.reads, reads);
      }
      pong();
      pong();
      client.incoming.add(const MembersUpdate([], host: 'me'));
      await pumpEventQueue();
      expect(player.reads, reads + 1);
      expect(player.calls, ['seek']);
      expect(player.targets.last, ('seek', 100.0));
      expect(client.sent, isEmpty);
    });
  }

  test(
    'first clock waits for a busy seek and corrects only the latest title',
    () async {
      update(state('dQw4w9WgXcQ', 1));
      await pumpEventQueue();
      player.calls.clear();
      final seeking = player.seeking = Completer<void>();
      update(state('dQw4w9WgXcQ', 2, playing: true));
      await pumpEventQueue();
      expect(player.calls, ['seek']);
      client.connectAs(ConnectionStatus.reconnecting);
      client.connectAs(ConnectionStatus.connected);
      client.incoming.add(rejoinWelcome);
      update(state('aqz-KE-bpKQ', 3));
      await pumpEventQueue();
      pong();
      await pumpEventQueue();
      expect(player.calls, ['seek']);
      seeking.complete();
      await pumpEventQueue();
      expect(player.calls, ['seek', 'cue:aqz-KE-bpKQ']);
      expect(client.sent, isEmpty);
    },
  );

  test(
    'an empty welcome never blocks the first title on an idle renderer',
    () async {
      client.connectAs(ConnectionStatus.reconnecting);
      client.connectAs(ConnectionStatus.connected);
      client.incoming.add(
        const Welcome(
          you: Member(id: 'guest', name: 'Guest'),
          host: 'host',
          state: PlaybackState.empty,
          members: [],
          serverNow: 0,
        ),
      );
      await pumpEventQueue();
      pong();
      await pumpEventQueue();
      expect(player.reads, 0);
      update(state('dQw4w9WgXcQ', 1));
      await pumpEventQueue();
      expect(player.calls, ['cue:dQw4w9WgXcQ']);
    },
  );

  test('a renderer attached after welcome reacts to its first clock', () async {
    sync.dispose();
    client.connectAs(ConnectionStatus.reconnecting);
    client.connectAs(ConnectionStatus.connected);
    client.incoming.add(rejoinWelcome);
    await pumpEventQueue();
    sync = PlayerSync(session, player);
    expect(player.reads, 0);
    pong();
    await pumpEventQueue();
    expect(player.calls, ['cue:dQw4w9WgXcQ']);
    expect(player.targets.single, ('dQw4w9WgXcQ', 100.0));
    expect(client.sent, isEmpty);
  });

  testWidgets('buffering during the rejoin read preserves the pending seek', (
    tester,
  ) async {
    final reading = Completer<double>();
    try {
      await readyHost(tester);
      player.calls.clear();
      player.reading = reading;
      client.connectAs(ConnectionStatus.reconnecting);
      client.connectAs(ConnectionStatus.connected);
      pong();
      client.incoming.add(rejoinWelcome);
      await tester.runAsync(() => pumpEventQueue());
      await tester.pump();
      player.value = YoutubePlayerValue(playerState: PlayerState.buffering);
      player.reading = null;
      reading.complete(0);
      await tester.pump();
      expect(player.calls, isEmpty);
      player.value = YoutubePlayerValue(playerState: PlayerState.paused);
      await tester.pump(const Duration(seconds: 1));
      expect(player.calls, ['seek']);
      expect(client.sent, isEmpty);
    } finally {
      sync.dispose();
      if (!reading.isCompleted) reading.complete(0);
    }
  });

  testWidgets('a buffering rejoin waits before correcting a paused host', (
    tester,
  ) async {
    try {
      await readyHost(tester);
      player.calls.clear();
      player.value = YoutubePlayerValue(playerState: PlayerState.buffering);
      client.connectAs(ConnectionStatus.reconnecting);
      client.connectAs(ConnectionStatus.connected);
      client.incoming.add(rejoinWelcome);
      pong();
      await tester.pump(const Duration(seconds: 2));
      expect(player.calls, isEmpty);
      player.value = YoutubePlayerValue(playerState: PlayerState.paused);
      await tester.pump(const Duration(seconds: 1));
      expect(player.calls, ['seek']);
      expect(player.targets.last, ('seek', 100.0));
      expect(client.sent, isEmpty);
    } finally {
      sync.dispose();
    }
  });

  testWidgets('rejoined host catches up after the new clock before reporting', (
    tester,
  ) async {
    try {
      await readyHost(tester);
      player.calls.clear();
      client.connectAs(ConnectionStatus.reconnecting);
      client.connectAs(ConnectionStatus.connected);
      client.incoming.add(rejoinWelcome);
      await tester.pump();
      expect(player.calls, isEmpty);
      client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
      player.changes.add(YoutubePlayerValue(playerState: PlayerState.playing));
      await tester.pump();
      expect(client.sent, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(player.calls, ['seek']);
      expect(client.sent, isEmpty);
    } finally {
      sync.dispose();
    }
  });

  for (final source in ['tick', 'playback event']) {
    testWidgets('an overdue rejoin correction blocks host $source reports', (
      tester,
    ) async {
      final delayed = Completer<double>();
      try {
        await readyHost(tester);
        client.connectAs(ConnectionStatus.reconnecting);
        client.connectAs(ConnectionStatus.connected);
        client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
        player.reading = delayed;
        final before = player.reads;
        client.incoming.add(rejoinWelcome);
        await tester.pump(const Duration(seconds: 1));
        expect(player.reads, before + 1);
        // Leave the correction pending while later player reads respond.
        player.reading = null;
        if (source == 'tick') {
          await tester.pump(const Duration(seconds: 2));
        } else {
          player.changes.add(
            YoutubePlayerValue(playerState: PlayerState.playing),
          );
          await tester.pump();
        }
        expect(client.sent, isEmpty);
        delayed.complete(100);
        await tester.pump();
        player.changes.add(
          YoutubePlayerValue(playerState: PlayerState.playing),
        );
        await tester.pump();
        expect(client.sent.single['op'], 'play');
      } finally {
        sync.dispose();
        if (!delayed.isCompleted) delayed.complete(100);
      }
    });
  }

  for (final playing in [true, false]) {
    testWidgets('a ready host can still ${playing ? 'play' : 'pause'}', (
      tester,
    ) async {
      try {
        await readyHost(tester, playing: !playing);
        final before = player.reads;
        player.changes.add(
          YoutubePlayerValue(
            playerState: playing ? PlayerState.playing : PlayerState.paused,
          ),
        );
        expect(player.reads, before + 1);
        await tester.pump();
        expect(client.sent.single['op'], playing ? 'play' : 'pause');
      } finally {
        sync.dispose();
      }
    });
  }

  test(
    'a companion welcome stops YouTube before the new clock is ready',
    () async {
      update(state('dQw4w9WgXcQ', 1, playing: true));
      await pumpEventQueue();
      expect(player.calls, ['load:dQw4w9WgXcQ']);
      player.calls.clear();
      client.connectAs(ConnectionStatus.reconnecting);
      client.connectAs(ConnectionStatus.connected);
      client.incoming.add(
        Welcome(
          you: const Member(id: 'guest', name: 'Guest'),
          host: 'host',
          state: state('nf:80100172', 2, playing: true),
          members: const [],
          serverNow: 0,
        ),
      );
      await pumpEventQueue();
      expect(session.clockReady, isFalse);
      expect(player.calls, ['pause']);
    },
  );

  test('disposing cancels a pending player correction', () async {
    player.reading = Completer<double>();
    update(state('dQw4w9WgXcQ', 1, playing: true));
    await pumpEventQueue();
    sync.dispose();
    player.reading!.complete(0);
    await pumpEventQueue();
    expect(player.calls, isEmpty);
  });
}
