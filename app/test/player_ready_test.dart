import 'dart:async';

import 'package:flutter/services.dart';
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

class _Player implements YoutubePlayerController {
  Object? failure;
  int cues = 0;
  int pauses = 0;
  @override
  Future<void> pauseVideo() async {
    pauses++;
    if (pauses == 1) throw PlatformException(code: 'temporarily_unavailable');
  }

  @override
  YoutubePlayerValue get value =>
      YoutubePlayerValue(playerState: PlayerState.paused);
  @override
  Stream<YoutubePlayerValue> get stream => const Stream.empty();
  @override
  Future<double> get currentTime async => 0;
  @override
  Future<void> cueVideoById({
    required String videoId,
    double? startSeconds,
    double? endSeconds,
  }) async {
    cues++;
    final error = failure;
    failure = null;
    if (error != null) throw error;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

PartySession _readySession(_Client client) {
  client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
  final session = PartySession('ABCDEFGH', client)
    ..status = ConnectionStatus.connected;
  client.incoming.add(
    const Welcome(
      you: Member(id: 'guest', name: 'Guest'),
      host: 'host',
      members: [],
      state: PlaybackState.empty,
      serverNow: 0,
    ),
  );
  return session;
}

void main() {
  testWidgets(
    'a transient pause failure cannot leave hidden YouTube audio playing',
    (tester) async {
      final client = _Client();
      final session = _readySession(client);
      final player = _Player();
      final sync = PlayerSync(session, player, now: tester.binding.clock.now);
      try {
        for (final id in ['dQw4w9WgXcQ', 'nf:80100172']) {
          client.incoming.add(
            StateUpdate(
              PlaybackState(
                mediaId: id,
                playing: false,
                position: 0,
                refTime: 0,
                rate: 1,
                version: 1,
              ),
              by: 'host',
            ),
          );
          await tester.pump();
        }
        expect(player.cues, 1);
        expect(player.pauses, 1);
        await tester.pump(const Duration(seconds: 1));
        expect(player.pauses, 2);
        await tester.pump(const Duration(seconds: 2));
        expect(player.pauses, 2);
      } finally {
        sync.dispose();
        session.dispose();
        await client.incoming.close();
      }
    },
  );
  for (final failure in [
    PlatformException(
      code: 'FWFEvaluateJavaScriptError',
      message: 'Player not ready',
    ),
    TimeoutException('YouTube player failed to initialize'),
  ]) {
    testWidgets(
      'a failed cue does not mark media loaded after ${failure.runtimeType}',
      (tester) async {
        final client = _Client();
        final session = _readySession(client);
        final player = _Player()..failure = failure;
        final sync = PlayerSync(session, player, now: tester.binding.clock.now);
        try {
          client.incoming.add(
            const StateUpdate(
              PlaybackState(
                mediaId: 'dQw4w9WgXcQ',
                playing: false,
                position: 0,
                refTime: 0,
                rate: 1,
                version: 1,
              ),
              by: 'host',
            ),
          );
          await tester.pump();
          expect(player.cues, 1);
          expect(tester.takeException(), isNull);
          await tester.pump(const Duration(seconds: 1));
          expect(player.cues, 2);
          await tester.pump(const Duration(seconds: 3));
          expect(player.cues, 2);
          expect(tester.takeException(), isNull);
        } finally {
          sync.dispose();
          session.dispose();
          await client.incoming.close();
        }
      },
    );
  }
}
