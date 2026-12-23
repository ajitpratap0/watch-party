import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/party/player_sync.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

class _Client extends PartyClient {
  _Client() : super(uri: () async => Uri.parse('ws://test'));

  final incoming = StreamController<ServerMessage>.broadcast(sync: true);
  final statuses = StreamController<ConnectionStatus>.broadcast(sync: true);
  final sent = <Map<String, Object?>>[];

  @override
  Stream<ServerMessage> get messages => incoming.stream;
  @override
  Stream<ConnectionStatus> get status => statuses.stream;
  @override
  ConnectionStatus get currentStatus => ConnectionStatus.connected;
  @override
  int serverNow() => 0;
  @override
  void start() => statuses.add(ConnectionStatus.connected);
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
  Completer<void>? seeking;
  double position = 0;
  int reads = 0;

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

  void emit(PlayerState state) {
    value = YoutubePlayerValue(playerState: state);
    changes.add(value);
  }

  @override
  Future<void> cueVideoById({
    required String videoId,
    double? startSeconds,
    double? endSeconds,
  }) async {
    calls.add('cue');
    targets.add((videoId, startSeconds));
    position = startSeconds ?? 0;
  }

  @override
  Future<void> loadVideoById({
    required String videoId,
    double? startSeconds,
    double? endSeconds,
  }) async {
    calls.add('load');
    targets.add((videoId, startSeconds));
    position = startSeconds ?? 0;
    value = YoutubePlayerValue(playerState: PlayerState.playing);
  }

  @override
  Future<void> seekTo({
    required double seconds,
    bool allowSeekAhead = false,
  }) async {
    calls.add('seek');
    await seeking?.future;
    position = seconds;
  }

  @override
  Future<void> playVideo() async => calls.add('play');
  @override
  Future<void> pauseVideo() async => calls.add('pause');
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

PlaybackState _state(
  int version, {
  bool playing = false,
  double position = 245,
}) => PlaybackState(
  mediaId: 'aqz-KE-bpKQ',
  playing: playing,
  position: position,
  refTime: 0,
  rate: 1,
  version: version,
);

void main() {
  for (final host in [true, false]) {
    testWidgets(
      'replacement sync preserves the ${host ? 'host' : 'guest'} session while retired ${host ? 'read' : 'seek'} completes',
      (tester) async {
        final client = _Client();
        client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
        final session = PartySession('ABCDEFGH', client);
        final retired = _Player();
        final replacement = _Player();
        final pendingRead = Completer<double>();
        final pendingSeek = Completer<void>();
        final original = _state(1);
        client.incoming.add(
          Welcome(
            you: const Member(id: 'me', name: 'Me'),
            host: host ? 'me' : 'other',
            state: original,
            members: const [Member(id: 'me', name: 'Me')],
            serverNow: 0,
          ),
        );
        var sync = PlayerSync(session, retired, now: tester.binding.clock.now);
        try {
          await tester.pump(const Duration(seconds: 1));
          await tester.pump(const Duration(seconds: 4));
          expect(retired.calls, ['cue']);
          expect(retired.targets.single, ('aqz-KE-bpKQ', 245.0));
          expect(session.ready, isTrue);
          expect(session.isHost, host);
          client.sent.clear();

          if (host) {
            retired.reading = pendingRead;
            final before = retired.reads;
            retired.emit(PlayerState.playing);
            await tester.pump();
            expect(retired.reads, before + 1);
          } else {
            retired.seeking = pendingSeek;
            client.incoming.add(
              StateUpdate(_state(2, playing: true, position: 260), by: 'other'),
            );
            await tester.pump();
            expect(retired.calls, ['cue', 'seek']);
          }

          final retainedState = session.state;
          final retainedHost = session.hostId;
          final retiredCalls = List<String>.of(retired.calls);
          sync.dispose();
          sync = PlayerSync(
            session,
            replacement,
            now: tester.binding.clock.now,
          );
          // The new sync must recover without waiting for the old native call.
          await tester.pump(const Duration(seconds: 1));
          expect(replacement.calls, [host ? 'cue' : 'load']);
          expect(replacement.targets.single, (
            'aqz-KE-bpKQ',
            host ? 245.0 : 260.0,
          ));
          expect(identical(session.state, retainedState), isTrue);
          expect(session.hostId, retainedHost);
          expect(session.ready, isTrue);
          expect(client.sent, isEmpty);

          if (host) {
            pendingRead.complete(999);
          } else {
            pendingSeek.complete();
          }
          retired.emit(PlayerState.playing);
          await tester.pump();
          expect(retired.calls, retiredCalls);
          expect(client.sent, isEmpty);
          expect(identical(session.state, retainedState), isTrue);

          // Recovery leaves the replacement connected to subsequent controls.
          if (host) {
            await tester.pump(const Duration(seconds: 3));
            client.sent.clear();
            replacement.emit(PlayerState.playing);
            await tester.pump();
            expect(client.sent.single['op'], 'play');
            expect(client.sent.single['pos'], 245);
          } else {
            client.incoming.add(
              StateUpdate(_state(3, position: 270), by: 'other'),
            );
            await tester.pump();
            expect(replacement.calls, ['load', 'seek', 'pause']);
            expect(replacement.position, 270);
            expect(client.sent, isEmpty);
          }
          expect(retired.calls, retiredCalls);
          expect(tester.takeException(), isNull);
        } finally {
          sync.dispose();
          if (!pendingRead.isCompleted) pendingRead.complete(0);
          if (!pendingSeek.isCompleted) pendingSeek.complete();
          await tester.pump();
          session.dispose();
          await retired.changes.close();
          await replacement.changes.close();
        }
      },
    );
  }
}
