import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../sync/drift.dart';
import 'party_session.dart';

/// Measured sync quality over the last minute, for the phone test.
class SyncStats {
  const SyncStats({this.lastMs, this.p50Ms, this.p95Ms, this.samples = 0});

  /// This phone minus the room, in ms (positive = ahead).
  final int? lastMs;
  final int? p50Ms;
  final int? p95Ms;
  final int samples;

  static SyncStats from(List<int> window) {
    if (window.isEmpty) return const SyncStats();
    final abs = window.map((d) => d.abs()).toList()..sort();
    int pct(double p) => abs[((abs.length - 1) * p).round()];
    return SyncStats(
      lastMs: window.last,
      p50Ms: pct(0.5),
      p95Ms: pct(0.95),
      samples: window.length,
    );
  }
}

/// Keeps a [YoutubePlayerController] in step with a [PartySession].
///
/// Everyone follows the room. The host's own play/pause/seek actions on the
/// YouTube controls are detected and sent to the room. Changes we make to
/// the player ourselves are briefly "suppressed" so they don't echo back.
class PlayerSync {
  PlayerSync(this.session, this.player, {this.policy = const DriftPolicy()}) {
    _subs.add(session.stateChanges.listen((_) => _correct()));
    _subs.add(player.stream.listen(_onPlayerValue));
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => _onTick());
  }

  final PartySession session;
  final YoutubePlayerController player;
  final DriftPolicy policy;

  /// Host seeks larger than this (s) are treated as intentional.
  static const hostSeekThreshold = 1.0;
  static const heartbeatEvery = Duration(seconds: 30);

  final _subs = <StreamSubscription<dynamic>>[];
  late final Timer _tick;

  /// Drift readout, updated every second while playing.
  final stats = ValueNotifier(const SyncStats());
  final _window = <int>[];
  DateTime _suppressUntil = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastHeartbeat = DateTime.fromMillisecondsSinceEpoch(0);
  String? _localMediaId;
  bool _busy = false;

  bool get _suppressed => DateTime.now().isBefore(_suppressUntil);
  void _suppress([Duration d = const Duration(milliseconds: 1500)]) =>
      _suppressUntil = DateTime.now().add(d);

  double get _roomPosition =>
      session.state.expectedPosition(session.serverNow());

  bool get _localPlaying => player.value.playerState == PlayerState.playing;
  bool get _localBuffering => player.value.playerState == PlayerState.buffering;

  /// Host pressed play/pause on the YouTube controls.
  void _onPlayerValue(YoutubePlayerValue v) async {
    if (!session.isHost || _suppressed || session.state.mediaId == null) return;
    final s = v.playerState;
    if (s == PlayerState.playing && !session.state.playing) {
      session.play(await player.currentTime);
    } else if (s == PlayerState.paused && session.state.playing) {
      session.pause(await player.currentTime);
    }
  }

  Future<void> _measure() async {
    if (!session.state.playing || !_localPlaying || _suppressed) return;
    final local = await player.currentTime;
    _window.add(((local - _roomPosition) * 1000).round());
    if (_window.length > 60) _window.removeAt(0);
    stats.value = SyncStats.from(_window);
  }

  Future<void> _onTick() async {
    if (session.state.mediaId == null) return;
    await _measure();
    if (session.isHost && !_suppressed && !_localBuffering) {
      final local = await player.currentTime;
      // Host scrubbed the timeline: tell the room.
      if ((local - _roomPosition).abs() > hostSeekThreshold) {
        session.seek(local);
        return;
      }
      if (DateTime.now().difference(_lastHeartbeat) > heartbeatEvery) {
        _lastHeartbeat = DateTime.now();
        session.heartbeat(local, _localPlaying);
      }
      return;
    }
    await _correct();
  }

  Future<void> _correct() async {
    if (_busy) return;
    _busy = true;
    try {
      final s = session.state;
      final c = policy.decide(
        roomMediaId: s.mediaId,
        roomPlaying: s.playing,
        roomPosition: _roomPosition,
        localMediaId: _localMediaId,
        localPlaying: _localPlaying,
        localPosition: await player.currentTime,
        localBuffering: _localBuffering,
      );
      switch (c) {
        case NoCorrection():
          return;
        case LoadMedia(:final mediaId, :final position, :final playing):
          _suppress(const Duration(seconds: 3));
          _localMediaId = mediaId;
          if (playing) {
            await player.loadVideoById(
              videoId: mediaId,
              startSeconds: position,
            );
          } else {
            await player.cueVideoById(videoId: mediaId, startSeconds: position);
          }
        case SetPlaying(:final playing, :final position):
          _suppress();
          if (position != null) {
            await player.seekTo(seconds: position, allowSeekAhead: true);
          }
          playing ? await player.playVideo() : await player.pauseVideo();
        case SeekTo(:final position):
          _suppress();
          await player.seekTo(seconds: position, allowSeekAhead: true);
      }
    } finally {
      _busy = false;
    }
  }

  void dispose() {
    _tick.cancel();
    stats.dispose();
    for (final s in _subs) {
      s.cancel();
    }
  }
}
