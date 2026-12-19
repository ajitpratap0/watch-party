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
  @override
  Stream<ServerMessage> get messages => incoming.stream;
  @override
  ConnectionStatus get currentStatus => ConnectionStatus.connected;
  @override
  void start() {}
}

class _Room extends PartySession {
  _Room(_Client client) : super('ABCDEFGH', client);
  final controls = <String>[];
  @override
  int serverNow() => 0;
  @override
  void pause(double pos) => controls.add('pause $pos');
  @override
  void play(double pos) => controls.add('play $pos');
  @override
  void seek(double pos) => controls.add('seek $pos');
}

class _Video implements YoutubePlayerController {
  final changes = StreamController<YoutubePlayerValue>.broadcast(sync: true);
  Completer<double>? delayedRead;
  double position = 635;
  int restarts = 0;
  @override
  YoutubePlayerValue value = YoutubePlayerValue(
    playerState: PlayerState.playing,
  );
  @override
  Stream<YoutubePlayerValue> get stream => changes.stream;
  @override
  Future<double> get currentTime =>
      delayedRead?.future ?? Future.value(position);
  @override
  Future<void> loadVideoById({
    required String videoId,
    double? startSeconds,
    double? endSeconds,
  }) async {}
  @override
  Future<void> playVideo() async => restarts++;
  @override
  Future<void> seekTo({
    required double seconds,
    bool allowSeekAhead = false,
  }) async => restarts++;
  void emit(PlayerState state) {
    value = YoutubePlayerValue(playerState: state);
    changes.add(value);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Client client;
  late _Room room;
  late _Video video;
  late PlayerSync sync;
  Future<void> mount(WidgetTester tester, {bool settled = true}) async {
    const me = Member(id: 'host', name: 'Host');
    client = _Client();
    room = _Room(client)..status = ConnectionStatus.connected;
    room.client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
    client.incoming.add(
      const Welcome(
        members: [me],
        you: me,
        serverNow: 0,
        host: 'host',
        state: PlaybackState(
          mediaId: 'aqz-KE-bpKQ',
          playing: true,
          position: 635,
          refTime: 0,
          rate: 1,
          version: 1,
        ),
      ),
    );
    video = _Video();
    sync = PlayerSync(room, video, now: tester.binding.clock.now);
    addTearDown(() async {
      sync.dispose();
      room.dispose();
      await client.incoming.close();
      await video.changes.close();
    });
    await tester.pump(const Duration(seconds: 1));
    if (settled) await tester.pump(const Duration(seconds: 4));
  }

  testWidgets(
    'host ends the room clock immediately and replay starts at zero',
    (tester) async {
      await mount(tester);
      video.emit(PlayerState.ended);
      await tester.pump();
      expect(room.controls, ['pause 635.0']);
      client.incoming.add(
        const StateUpdate(
          PlaybackState(
            mediaId: 'aqz-KE-bpKQ',
            playing: false,
            position: 635,
            refTime: 0,
            rate: 1,
            version: 2,
          ),
          by: 'host',
        ),
      );
      await tester.pump();
      expect(video.restarts, 0);
      video.position = 0;
      video.emit(PlayerState.playing);
      await tester.pump();
      expect(room.controls, ['pause 635.0', 'play 0.0']);
    },
  );

  testWidgets('a viewer finishing cannot pause the room', (tester) async {
    await mount(tester);
    room.hostId = 'another-host';
    video.emit(PlayerState.ended);
    await tester.pump(const Duration(seconds: 1));
    expect(room.controls, isEmpty);
  });

  testWidgets('finishing just after a seek must not restart the player', (
    tester,
  ) async {
    await mount(tester, settled: false);
    video.emit(PlayerState.ended);
    await tester.pump(const Duration(seconds: 1));
    expect(video.restarts, 0);
    await tester.pump(const Duration(seconds: 2));
    expect(room.controls, contains('pause 635.0'));
  });

  for (final change in ['replay', 'handoff', 'disconnect']) {
    testWidgets('a delayed end position is discarded after $change', (
      tester,
    ) async {
      await mount(tester);
      video.delayedRead = Completer<double>();
      video.emit(PlayerState.ended);
      switch (change) {
        case 'replay':
          video.emit(PlayerState.playing);
        case 'handoff':
          room.hostId = 'guest';
        case 'disconnect':
          room.status = ConnectionStatus.reconnecting;
      }
      video.delayedRead!.complete(635);
      await tester.pump();
      expect(room.controls, isEmpty);
    });
  }
}
