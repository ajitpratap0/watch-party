// Run against the local Worker and Auth emulator; see party_e2e_test.dart.
@Tags(['e2e'])
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/party/party_session.dart';
import 'package:watch_party/party/player_sync.dart';
import 'package:watch_party/sync/party_client.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import 'party_e2e_test.dart' show emulatorGuest, until;
import 'silent_path.dart';

/// Only the native renderer is simulated. Reads and seeks can complete late,
/// while playback advances in real time alongside the real room clock.
class _NativePlayer implements YoutubePlayerController {
  final changes = StreamController<YoutubePlayerValue>.broadcast(sync: true);
  final commands = <(String, String?, double?)>[];
  Completer<double>? nextRead;
  Completer<void>? nextSeek;
  int reads = 0;
  double _position = 0;
  DateTime? _playingSince;

  @override
  YoutubePlayerValue value = YoutubePlayerValue(
    playerState: PlayerState.paused,
  );

  @override
  Stream<YoutubePlayerValue> get stream => changes.stream;

  double get position =>
      _position +
      (_playingSince == null
          ? 0
          : DateTime.now().difference(_playingSince!).inMicroseconds / 1e6);

  void _settle(double position, PlayerState state) {
    _position = position;
    _playingSince = state == PlayerState.playing ? DateTime.now() : null;
    value = YoutubePlayerValue(playerState: state);
    if (!changes.isClosed) changes.add(value);
  }

  @override
  Future<double> get currentTime {
    reads++;
    final pending = nextRead;
    nextRead = null;
    return pending?.future ?? Future.value(position);
  }

  @override
  Future<void> cueVideoById({
    required String videoId,
    double? startSeconds,
    double? endSeconds,
  }) async {
    commands.add(('cue', videoId, startSeconds));
    _settle(startSeconds ?? 0, PlayerState.cued);
  }

  @override
  Future<void> loadVideoById({
    required String videoId,
    double? startSeconds,
    double? endSeconds,
  }) async {
    commands.add(('load', videoId, startSeconds));
    _settle(startSeconds ?? 0, PlayerState.playing);
  }

  @override
  Future<void> seekTo({
    required double seconds,
    bool allowSeekAhead = false,
  }) async {
    commands.add(('seek', null, seconds));
    final pending = nextSeek;
    nextSeek = null;
    if (pending != null) await pending.future;
    _settle(seconds, value.playerState);
  }

  @override
  Future<void> playVideo() async {
    commands.add(('play', null, null));
    _settle(position, PlayerState.playing);
  }

  @override
  Future<void> pauseVideo() async {
    commands.add(('pause', null, null));
    _settle(position, PlayerState.paused);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final base = Platform.environment['WP_API'];
  final emulator = Platform.environment['WP_AUTH_EMULATOR'] ?? '127.0.0.1:9099';

  Future<
    ({
      PartySession host,
      PartySession guest,
      ApiClient viewer,
      _NativePlayer player,
      PlayerSync sync,
      Completer<void> firstPlaySeek,
    })
  >
  restoreGuest({bool silent = false}) async {
    final owner = ApiClient(
      base: Uri.parse(base!),
      token: await emulatorGuest(emulator),
    );
    final viewer = ApiClient(
      base: Uri.parse(base),
      token: await emulatorGuest(emulator),
    );
    final party = await owner.createParty(title: 'Guest playback recovery');
    final host = PartySession(
      party.id,
      PartyClient(uri: () => owner.partySocketUri(party.id)),
    );
    addTearDown(() async {
      host.dispose();
      await host.client.close();
    });
    await until(() => host.ready && host.isHost, what: 'host welcomed');

    // Hold the replacement ticket lookup, leaving the real initial socket
    // and its disconnect/retry lifecycle entirely under PartyClient.
    final reconnectEntered = Completer<void>();
    final releaseReconnect = Completer<void>();
    final path = SilentPath();
    var attempts = 0;
    final guest = PartySession(
      party.id,
      PartyClient(
        connect: silent ? path.connect : null,
        uri: () async {
          if (++attempts > 1) {
            if (!reconnectEntered.isCompleted) reconnectEntered.complete();
            await releaseReconnect.future;
          }
          return viewer.partySocketUri(party.id);
        },
      ),
    );
    addTearDown(() async {
      guest.dispose();
      if (!releaseReconnect.isCompleted) releaseReconnect.complete();
      await guest.client.close();
    });
    final player = _NativePlayer();
    final sync = PlayerSync(guest, player);
    final staleRead = Completer<double>();
    final firstPlaySeek = Completer<void>();
    addTearDown(() async {
      sync.dispose();
      if (!staleRead.isCompleted) staleRead.complete(999);
      if (!firstPlaySeek.isCompleted) firstPlaySeek.complete();
      await player.changes.close();
    });
    await until(
      () => guest.ready && guest.clockReady && host.members.length == 2,
      what: 'guest welcomed with a measured clock',
    );
    final guestId = guest.me!.id;
    host.load('aqz-KE-bpKQ');
    await until(
      () => player.commands.any((c) => c.$1 == 'cue'),
      what: 'initial title cued',
    );
    host.play(15);
    await until(
      () => player.value.playerState == PlayerState.playing,
      what: 'guest follows initial Play',
    );

    // Leave an old title's native position read unanswered across the drop.
    final reads = player.reads;
    player.nextRead = staleRead;
    await until(() => player.reads > reads, what: 'old title read started');
    final beforeDrop = List.of(player.commands);
    if (silent) {
      path.silence();
      guest.client.probeConnection();
      await path.droppedPong.future.timeout(const Duration(seconds: 2));
    } else {
      await guest.client.debugDropConnection();
    }
    await reconnectEntered.future.timeout(const Duration(seconds: 5));
    expect(guest.ready, isFalse);
    expect(guest.clockReady, isFalse);
    expect(guest.client.currentStatus, ConnectionStatus.reconnecting);
    await until(
      () => host.members.length == 1,
      what: 'Worker removed the disconnected guest',
    );

    host.load('dQw4w9WgXcQ', title: 'Replacement title');
    await until(() => host.state.mediaId == 'dQw4w9WgXcQ');
    host.seek(73);
    await until(() => host.state.position == 73);
    expect(host.state.playing, isFalse);
    expect(guest.state.mediaId, 'aqz-KE-bpKQ');
    expect(player.commands, beforeDrop);

    releaseReconnect.complete();
    await until(
      () =>
          guest.ready &&
          guest.clockReady &&
          guest.state.mediaId == 'dQw4w9WgXcQ',
      what: 'replacement welcome restored playback and clock',
    );
    expect(guest.me!.id, guestId);
    expect(guest.isHost, isFalse);
    expect(guest.state.mediaTitle, 'Replacement title');
    expect(guest.state.position, 73);
    expect(guest.state.playing, isFalse);

    // On a slow reconnect the old read may have expired and the new title
    // may already be cued. Its late result must never add a second command.
    staleRead.complete(999);
    await until(
      () => player.commands.length > beforeDrop.length,
      what: 'restored title cued',
    );
    expect(player.commands.skip(beforeDrop.length), [
      ('cue', 'dQw4w9WgXcQ', 73.0),
    ]);
    expect(player.position, 73);
    expect(player.value.playerState, PlayerState.cued);

    return (
      host: host,
      guest: guest,
      viewer: viewer,
      player: player,
      sync: sync,
      firstPlaySeek: firstPlaySeek,
    );
  }

  test(
    'a reconnected guest renders the restored title before its first Play',
    () async {
      final (:host, :guest, :player, :sync, :firstPlaySeek, viewer: _) =
          await restoreGuest();
      // The first Play must seek to the restored target before playing.
      // A delayed native seek makes command ordering observable.
      final restored = player.commands.length;
      player.nextSeek = firstPlaySeek;
      host.play(host.state.position);
      await until(
        () => guest.state.playing && player.commands.length > restored,
        what: 'first Play is waiting for the native seek',
      );
      expect(player.commands.skip(restored).map((c) => c.$1), ['seek']);
      expect(player.commands.last.$3, closeTo(73, 1));
      expect(sync.commandPending.value, isTrue);
      expect(player.value.playerState, PlayerState.cued);

      firstPlaySeek.complete();
      await until(
        () => player.value.playerState == PlayerState.playing,
        what: 'first Play follows the completed seek',
      );
      expect(player.commands.skip(restored).map((c) => c.$1), ['seek', 'play']);
      expect(player.position, closeTo(73, 1));

      host.pause(91);
      await until(
        () =>
            !host.state.playing &&
            host.state.position == 91 &&
            !guest.state.playing &&
            player.value.playerState == PlayerState.paused,
        what: 'the recovered guest still follows host Pause',
      );
      expect(player.commands.skip(restored).map((c) => c.$1), [
        'seek',
        'play',
        'seek',
        'pause',
      ]);
      expect(player.commands[player.commands.length - 2].$3, 91);
      expect(player.position, closeTo(91, 0.1));
      expect(player.commands.where((c) => c.$2 == 'dQw4w9WgXcQ'), hasLength(1));
      expect(guest.state.version, host.state.version);
      expect(guest.lastChangeBy, host.me!.id);
      expect(guest.lastError, isNull);
    },
    skip: base == null ? 'set WP_API to run against a server' : false,
  );

  test('a silent guest recovers and resumes after promotion mid-seek', () async {
    final (:host, :guest, :viewer, :player, :sync, :firstPlaySeek) =
        await restoreGuest(silent: true);
    final other = PartySession(
      guest.code,
      PartyClient(uri: () => viewer.partySocketUri(guest.code)),
    );
    addTearDown(() async {
      other.dispose();
      await other.client.close();
    });
    final devices = [guest, other];
    final guestId = guest.me!.id;
    final hostId = host.me!.id;
    await until(
      () => devices.every(
        (s) => s.ready && s.clockReady && s.members.length == 2,
      ),
      what: 'both guest devices welcomed on one account seat',
    );
    expect(other.me!.id, guestId);
    expect(devices.every((s) => s.hostId == hostId), isTrue);

    final restored = player.commands.length;
    player.nextSeek = firstPlaySeek;
    host.play(host.state.position);
    await until(
      () =>
          player.nextSeek == null &&
          sync.commandPending.value &&
          devices.every((s) => s.state.playing && s.lastChangeBy == hostId),
      what:
          'both devices received Play while the returning renderer is seeking',
    );
    final timeline = guest.state;
    void expectUnchangedPlayback() {
      for (final device in devices) {
        final state = device.state;
        expect(state.mediaId, 'dQw4w9WgXcQ');
        expect(state.playing, isTrue);
        expect(state.version, timeline.version);
        expect(state.position, timeline.position);
        expect(state.refTime, timeline.refTime);
        expect(state.rate, timeline.rate);
        expect(device.lastChangeBy, hostId);
      }
    }

    expectUnchangedPlayback();

    // A deliberate departure changes membership without another playback
    // update. Both sockets must inherit control before the host grace period.
    host.dispose();
    await until(
      () => devices.every((s) => s.ready && s.isHost && s.members.length == 1),
      timeout: const Duration(seconds: 3),
      what: 'both devices promoted when the last host socket left',
    );
    for (final device in devices) {
      expect(device.members.single.id, guestId);
    }
    expectUnchangedPlayback();

    // Hold the first post-promotion read. Finishing the old seek must
    // not start playback before this fresh correction has a position.
    final freshRead = Completer<double>();
    addTearDown(() {
      if (!freshRead.isCompleted) freshRead.complete(player.position);
    });
    player.nextRead = freshRead;
    firstPlaySeek.complete();
    await until(
      () =>
          player.nextRead == null ||
          player.value.playerState == PlayerState.playing,
      what: 'the promoted renderer rechecks its position',
    );
    expect(player.value.playerState, PlayerState.cued);
    expect(
      player.commands.skip(restored).map((c) => c.$1),
      isNot(contains('play')),
    );
    freshRead.complete(player.position);
    await until(
      () =>
          player.value.playerState == PlayerState.playing &&
          !sync.commandPending.value,
      what: 'the promoted renderer resumed without another room command',
    );
    final resumed = player.position;
    expect(resumed, closeTo(timeline.expectedPosition(guest.serverNow()), 1));
    await until(
      () => player.position > resumed,
      what: 'restored playback advances',
    );
    expectUnchangedPlayback();
    expect(player.commands.skip(restored).where((c) => c.$2 != null), isEmpty);

    // Exercise the new role from each socket, with the other as witness.
    other.pause(91);
    await until(
      () =>
          devices.every((s) => !s.state.playing && s.state.position == 91) &&
          player.value.playerState == PlayerState.paused,
      what: 'the second device paused both at 91',
    );
    expect(player.position, closeTo(91, 0.1));
    for (final device in devices) {
      expect(device.state.version, timeline.version + 1);
      expect(device.lastChangeBy, guestId);
    }
    guest.seek(107);
    await until(
      () =>
          devices.every((s) => !s.state.playing && s.state.position == 107) &&
          player.position == 107,
      what: 'the returning device sought both while paused',
    );
    for (final device in devices) {
      expect(device.state.version, timeline.version + 2);
      expect(device.lastChangeBy, guestId);
      expect(device.lastError, isNull);
    }
  }, skip: base == null ? 'set WP_API to run against a server' : false);
}
