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
  final sent = <Map<String, Object?>>[];
  @override
  Stream<ServerMessage> get messages => incoming.stream;
  @override
  void start() {}
  @override
  void send(Map<String, Object?> message) => sent.add(message);
  @override
  Future<void> close() async {
    await incoming.close();
    await super.close();
  }
}

class _Player implements YoutubePlayerController {
  final changes = StreamController<YoutubePlayerValue>.broadcast(sync: true);
  final calls = <String>[];
  Completer<double>? reading;
  Completer<void>? seeking;
  @override
  YoutubePlayerValue value = YoutubePlayerValue(
    playerState: PlayerState.paused,
  );
  @override
  Stream<YoutubePlayerValue> get stream => changes.stream;
  @override
  Future<double> get currentTime => reading?.future ?? Future.value(0);
  @override
  Future<void> cueVideoById({
    required String videoId,
    double? startSeconds,
    double? endSeconds,
  }) async => calls.add('cue:$videoId');
  @override
  Future<void> loadVideoById({
    required String videoId,
    double? startSeconds,
    double? endSeconds,
  }) async => calls.add('load:$videoId');
  @override
  Future<void> pauseVideo() async => calls.add('pause');
  @override
  Future<void> playVideo() async => calls.add('play');
  @override
  Future<void> seekTo({
    required double seconds,
    bool allowSeekAhead = false,
  }) async {
    calls.add('seek');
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

  test(
    'a pending host playback read cannot send controls after handover',
    () async {
      session.me = const Member(id: 'me', name: 'Me');
      session.hostId = 'me';
      session.state = state('dQw4w9WgXcQ', 1);
      player.reading = Completer<double>();
      player.changes.add(YoutubePlayerValue(playerState: PlayerState.playing));
      session.hostId = 'other';
      player.reading!.complete(5);
      await pumpEventQueue();
      expect(client.sent, isEmpty);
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
