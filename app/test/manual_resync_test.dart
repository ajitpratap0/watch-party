import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/party/party_screen.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import 'support/harness.dart';

class _Player implements YoutubePlayerController {
  final seeking = Completer<void>();
  int seeks = 0;
  int plays = 0;
  @override
  Future<void> seekTo({
    required double seconds,
    bool allowSeekAhead = false,
  }) async {
    seeks++;
    await seeking.future;
  }

  @override
  Future<void> playVideo() async {
    plays++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const playing = PlaybackState(
    mediaId: 'dQw4w9WgXcQ',
    playing: true,
    position: 20,
    refTime: 0,
    rate: 1,
    version: 1,
  );
  for (final change in [
    'none',
    'pause',
    'companion',
    'handoff',
    'handoff back',
    'disconnect',
    'dispose',
  ]) {
    test('manual resync after $change', () async {
      final session = FakeSession();
      const me = Member(id: 'me', name: 'Tester');
      session.show(members: const [me], me: me, host: me.id, state: playing);
      session.client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
      final player = _Player();
      var active = true;
      final syncing = manualResyncPlayback(
        session,
        player,
        isActive: () => active,
      );
      switch (change) {
        case 'pause':
          session.state = const PlaybackState(
            mediaId: 'dQw4w9WgXcQ',
            playing: false,
            position: 20,
            refTime: 0,
            rate: 1,
            version: 2,
          );
        case 'companion':
          session.state = const PlaybackState(
            mediaId: 'nf:80100172',
            playing: true,
            position: 0,
            refTime: 0,
            rate: 1,
            version: 2,
          );
        case 'handoff':
          session.hostId = 'other';
        case 'handoff back':
          session.show(members: const [me], me: me, host: 'other');
          session.show(members: const [me], me: me, host: me.id);
        case 'disconnect':
          session.status = ConnectionStatus.reconnecting;
        case 'dispose':
          active = false;
      }
      player.seeking.complete();
      await syncing;
      expect(player.seeks, 1);
      expect(player.plays, change == 'none' ? 1 : 0);
      session.dispose();
    });
  }
  test('manual resync handles a transient player failure', () async {
    final session = FakeSession();
    const me = Member(id: 'me', name: 'Tester');
    session.show(members: const [me], me: me, host: me.id, state: playing);
    session.client.clock.addSample(sentMs: 0, serverMs: 0, receivedMs: 0);
    final player = _Player();
    final syncing = manualResyncPlayback(session, player, isActive: () => true);
    player.seeking.completeError(PlatformException(code: 'unavailable'));
    await syncing;
    expect(player.plays, 0);
    session.dispose();
  });
}
