import 'dart:async';

import 'package:flutter/foundation.dart'
    show ValueListenable, ValueNotifier, kDebugMode;
import 'package:flutter/services.dart' show PlatformException;
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../apps/companion.dart';
import '../sync/correction_trace.dart';
import '../sync/drift.dart';
import '../sync/drift_stats.dart';
import '../sync/protocol.dart' show PlaybackState;
import 'party_session.dart';

/// Keeps a [YoutubePlayerController] in step with a [PartySession].
///
/// Everyone follows the room. The host's own play/pause/seek actions on the
/// YouTube controls are detected and sent to the room. Changes we make to
/// the player ourselves are briefly "suppressed" so they don't echo back.
class PlayerSync {
  PlayerSync(
    this.session,
    this.player, {
    this.policy = const DriftPolicy(),
    this.now = DateTime.now,
    bool traceEnabled = const bool.fromEnvironment('WP_SEEK_TRACE'),
  }) : trace = kDebugMode && traceEnabled ? CorrectionTrace() : null {
    if (session.ready && !session.clockReady && !_companion) {
      _waitingForClock = session.state;
    }
    _trackRun();
    session.addListener(_trackRun);
    _subs.add(
      session.stateChanges.listen((state) {
        if (identical(state, session.state)) unawaited(_correct());
      }),
    );
    _subs.add(player.stream.listen(_onPlayerValue));
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => _onTick());
  }

  final PartySession session;
  final YoutubePlayerController player;
  final DriftPolicy policy;
  final DateTime Function() now;

  /// How far this player has been from the room, for the drift test.
  final stats = DriftStats();

  final CorrectionTrace? trace;
  int _traceGeneration = 0;
  PlaybackState? _traceState;

  bool _freshClock(int atMs) {
    final received = session.client.clock.lastReceivedMs;
    return received != null && atMs >= received && atMs - received < 15000;
  }

  void _checkTrace() {
    if (trace?.pending != true) return;
    final nativeId = player.value.metaData.videoId;
    if (_traceState?.mediaId != session.state.mediaId ||
        (nativeId.isNotEmpty && nativeId != session.state.mediaId)) {
      trace!.exclude(TraceExclusion.mediaChanged);
    } else if (!identical(_traceState, session.state)) {
      trace!.exclude(TraceExclusion.seekRace);
    } else if (_traceGeneration != session.client.clock.generation ||
        !_freshClock(now().millisecondsSinceEpoch)) {
      trace!.exclude(TraceExclusion.staleClock);
    } else {
      trace!.expire(now().millisecondsSinceEpoch);
    }
  }

  void _observeLanding(double local, double room) {
    _checkTrace();
    if (trace?.pending != true) return;
    if (!_localPlaying || !local.isFinite || !room.isFinite) {
      trace!.exclude(
        _localBuffering ? TraceExclusion.buffering : TraceExclusion.interrupted,
      );
    } else if (!_suppressed) {
      trace!.land(
        readMs: now().millisecondsSinceEpoch,
        localMs: (local * 1000).round(),
        roomMs: (room * 1000).round(),
      );
    }
  }

  final _commandPending = ValueNotifier(false);
  final _correctionFailed = ValueNotifier(false);

  /// Whether a native playback command is still waiting for the renderer.
  /// Commands remain serialized; the UI can offer a renderer retry if needed.
  ValueListenable<bool> get commandPending => _commandPending;

  /// A current correction failed and has not yet succeeded. Fast renderer
  /// errors and bounded position reads must not reset the manual retry clock.
  ValueListenable<bool> get correctionFailed => _correctionFailed;

  (String?, bool)? _run;
  PlaybackState? _waitingForClock;
  // A role can pass away and back while a player read is pending. Keep
  // that invalidation separate from the drift run preserved on reconnect.
  (bool, String?, bool)? _membership;
  int _epoch = 0;

  // The guest drift target applies to one video. Preserve samples on
  // reconnect, but never mix host readings with a guest's measurements.
  void _trackRun() {
    final membership = (session.ready, session.hostId, session.isHost);
    if (_membership != membership) {
      trace?.exclude(
        session.ready ? TraceExclusion.handover : TraceExclusion.interrupted,
      );
      _membership = membership;
      _correctionFailed.value = false;
      _epoch++;
      _needsCorrect = true;
    }
    _checkTrace();
    final run = (session.state.mediaId, session.isHost);
    if (_run != run) {
      _run = run;
      _correctionFailed.value = false;
      stats.clear();
    }

    // The state stream handles a welcome if the clock is already ready.
    // Only resume a correction that actually had to wait for calibration.
    if (!session.ready) {
      _waitingForClock = null;
    } else if (session.clockReady &&
        identical(_waitingForClock, session.state)) {
      _waitingForClock = null;
      unawaited(_correct());
    }
  }

  /// Host seeks larger than this (s) are treated as intentional.
  static const hostSeekThreshold = 1.0;
  static const heartbeatEvery = Duration(seconds: 30);

  final _subs = <StreamSubscription<dynamic>>[];
  late final Timer _tick;
  DateTime _suppressUntil = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastHeartbeat = DateTime.fromMillisecondsSinceEpoch(0);
  String? _localMediaId;
  bool _busy = false;
  bool _hostTickReading = false;
  // Local playback can reverse before the server echoes a control. Only
  // playback transitions advance this generation; periodic reads cannot.
  PlayerState? _hostIntentState;
  int _hostIntent = 0;
  bool _pendingCorrect = false;
  bool _disposed = false;
  PlaybackState? _ending;
  ({PlaybackState state, double position})? _resume;

  /// The periodic tick retries a skipped correction before host reporting.
  bool _needsCorrect = true;

  bool get _suppressed => now().isBefore(_suppressUntil);
  void _suppress([Duration d = const Duration(milliseconds: 1500)]) =>
      _suppressUntil = now().add(d);

  double get _roomPosition =>
      session.state.expectedPosition(session.serverNow());

  /// Companion titles play in a streaming app; the YouTube player sits idle.
  bool get _companion => isCompanionId(session.state.mediaId);

  bool get _localPlaying => player.value.playerState == PlayerState.playing;
  bool get _localBuffering => player.value.playerState == PlayerState.buffering;
  bool get _hostPositionReady =>
      _localPlaying || player.value.playerState == PlayerState.paused;

  // Empty rooms keep their clock running. The iframe only exposes duration
  // after loading, and a start past the end can report position zero instead
  // of an ended event. Check the original resume target, never a later tick
  // of uninterrupted playback (where a live video's duration may grow).
  bool _handleExpiredResume(PlaybackState state) {
    final resume = _resume;
    if (resume == null ||
        !identical(resume.state, state) ||
        !state.playing ||
        _localMediaId != state.mediaId) {
      return false;
    }
    final metadata = player.value.metaData;
    final end = metadata.duration.inMilliseconds / 1000;
    if (metadata.videoId != state.mediaId ||
        end <= 0 ||
        resume.position <= end) {
      return false;
    }
    if (session.isHost && !_suppressed) {
      // Avoid sending a pause on every tick while waiting for its echo.
      _suppress();
      session.pause(end);
    }
    return true;
  }

  // A welcome replaces the playback state, even on a same-role reconnect.
  // Discard a read that crossed a reset, a playback change or a disconnect.
  (int, int, PlaybackState)? get _sampleContext =>
      session.ready && session.clockReady
      ? (_epoch, stats.generation, session.state)
      : null;

  /// An awaited operation still belongs to this connection and playback.
  bool _current(PlaybackState state, int epoch) =>
      !_disposed &&
      epoch == _epoch &&
      session.ready &&
      session.clockReady &&
      identical(state, session.state);

  bool _canControl(PlaybackState state, String? host, int epoch) =>
      _current(state, epoch) &&
      session.isHost &&
      session.hostId == host &&
      !_busy &&
      !_needsCorrect &&
      !_suppressed;

  // Reads have no player-side effects, so an abandoned answer can safely
  // expire. Keep commands ordered separately in _correct.
  Future<double?> _readHostPosition() async {
    try {
      return await player.currentTime.timeout(const Duration(seconds: 5));
    } on PlatformException {
      // A later host event or tick can retry when the WebView is available.
    } on TimeoutException {
      // Ignore late answers from an unavailable embedded player.
    }
    return null;
  }

  Future<void> _command(Future<void> Function() operation) async {
    _commandPending.value = true;
    try {
      // Keep awaiting the original command. Starting a second one on this
      // renderer could let a late load or seek override newer playback.
      await operation();
    } finally {
      if (!_disposed) _commandPending.value = false;
    }
  }

  /// Give a user-requested seek and its optional Play the same exclusive
  /// access as an automatic correction. Never queue a tap for a later title.
  Future<bool> tryManualResync(Future<void> Function() resync) async {
    if (_disposed || _busy) return false;
    trace?.exclude(TraceExclusion.seekRace);
    final state = session.state;
    _busy = true;
    try {
      await _command(resync);
      return true;
    } finally {
      _finishCorrection(state);
    }
  }

  /// Stop the room clock at the host's final frame. Treating this as a
  /// scrub keeps the room playing and can seek past the end on replay.
  Future<void> _finishPlayback() async {
    final state = session.state;
    final host = session.hostId;
    final epoch = _epoch;
    final intent = _hostIntent;
    bool current() =>
        _canControl(state, host, epoch) &&
        intent == _hostIntent &&
        state.playing &&
        state.mediaId == _localMediaId &&
        player.value.playerState == PlayerState.ended;
    if (identical(state, _ending) || !current()) return;
    _ending = state;
    try {
      final end = await _readHostPosition();
      if (end != null && current()) session.pause(end);
    } finally {
      if (identical(state, _ending)) _ending = null;
    }
  }

  /// Host pressed play/pause on the YouTube controls.
  void _onPlayerValue(YoutubePlayerValue v) async {
    final s = v.playerState;
    if (trace?.pending == true &&
        v.metaData.videoId.isNotEmpty &&
        v.metaData.videoId != session.state.mediaId) {
      trace!.exclude(TraceExclusion.mediaChanged);
    }
    if (s != PlayerState.playing) {
      trace?.exclude(
        s == PlayerState.buffering
            ? TraceExclusion.buffering
            : TraceExclusion.interrupted,
      );
    }
    // A reset or buffering interval can invalidate an in-flight position
    // read even when the player returns to the same play/pause state.
    if (s != _hostIntentState) {
      _hostIntentState = s;
      _hostIntent++;
    }
    if (_disposed ||
        _busy ||
        _needsCorrect ||
        !session.ready ||
        !session.clockReady ||
        !session.isHost ||
        _suppressed ||
        session.state.mediaId == null) {
      return;
    }
    if (_companion) return;
    final state = session.state;
    final host = session.hostId;
    final epoch = _epoch;
    final intent = _hostIntent;
    if (s == PlayerState.ended) {
      await _finishPlayback();
      return;
    }
    final play = s == PlayerState.playing && !state.playing;
    final pause = s == PlayerState.paused && state.playing;
    if (!play && !pause) return;
    final local = await _readHostPosition();
    if (local != null &&
        intent == _hostIntent &&
        _canControl(state, host, epoch)) {
      play ? session.play(local) : session.pause(local);
    }
  }

  Future<void> _onTick() async {
    _checkTrace();
    // Stopping the retained YouTube player needs no clock estimate.
    if (_companion) {
      if (!_busy && _localMediaId != null) await _correct();
      return;
    }
    // A correction may still be reading or seeking after the next tick.
    // Wait for it before interpreting the old player position as host input.
    // Until the clock is synced, the room position is a guess: comparing
    // against it would make guests jump and the host report a false seek.
    if (_disposed ||
        _busy ||
        !session.ready ||
        session.state.mediaId == null ||
        !session.clockReady) {
      return;
    }
    if (_needsCorrect) {
      // Catch up with the room first. A host who just rejoined must not
      // report a stale or empty player as a seek for everyone.
      await _correct();
      return;
    }
    if (_handleExpiredResume(session.state)) return;
    // A periodic seek during a host load would renew suppression forever
    // when the iframe has not yet reached the requested position.
    if (session.isHost &&
        _suppressed &&
        _localMediaId == session.state.mediaId) {
      return;
    }
    // The end event can arrive inside the suppression window after a seek.
    // Avoid trying to restart the finished player while that window expires.
    if (session.isHost &&
        _localMediaId == session.state.mediaId &&
        player.value.playerState == PlayerState.ended) {
      await _finishPlayback();
      return;
    }
    if (session.isHost &&
        !_suppressed &&
        _localMediaId == session.state.mediaId) {
      // A cued iframe can expose zero until the first play, even after
      // suppression ends. Never turn that placeholder into a room seek.
      // While buffering, a guest-style correction can race the host's
      // first play and immediately pause it again.
      if (_hostTickReading || !_hostPositionReady) return;
      _hostTickReading = true;
      try {
        final reading = _sampleContext;
        final state = session.state;
        final host = session.hostId;
        final epoch = _epoch;
        final intent = _hostIntent;
        final local = await _readHostPosition();
        if (local == null ||
            intent != _hostIntent ||
            !_canControl(state, host, epoch) ||
            !_hostPositionReady) {
          return;
        }
        final room = _roomPosition;
        // A bigger gap is the host scrubbing, not drift; it's reported below.
        if (reading != null &&
            reading == _sampleContext &&
            (local - room).abs() <= hostSeekThreshold) {
          _record(local, room, corrected: false);
        }
        // Host scrubbed the timeline: tell the room.
        if ((local - _roomPosition).abs() > hostSeekThreshold) {
          session.seek(local);
          return;
        }
        if (now().difference(_lastHeartbeat) > heartbeatEvery) {
          _lastHeartbeat = now();
          session.heartbeat(local, _localPlaying);
        }
      } finally {
        _hostTickReading = false;
      }
      return;
    }
    await _correct(sample: true);
  }

  /// [sample]: record drift (only the steady 1 s tick does, so the stats
  /// measure drift rather than the jump right after a host's seek).
  Future<void> _correct({bool sample = false}) async {
    // An idle iframe may never answer. Leave it free for the first title.
    if (_disposed || session.state.mediaId == null) return;
    if (_busy) {
      _pendingCorrect = true;
      return;
    }
    _busy = true;
    final s = session.state;
    final epoch = _epoch;
    try {
      if (!session.ready) {
        _needsCorrect = true;
        return;
      }
      if (_companion) {
        // Switched from a YouTube video to a companion title: stop the video.
        if (_localMediaId != null) {
          _suppress();
          await _command(player.pauseVideo);
          _localMediaId = null;
        }
        return;
      }
      if (!session.clockReady) {
        _waitingForClock = s;
        // Stopping YouTube for a companion title needs no position clock.
        _needsCorrect = true;
        return;
      }
      _waitingForClock = null;
      final catchingUp = _needsCorrect && s.mediaId == _localMediaId;
      if (catchingUp && _localBuffering) {
        // Preserve the pending catch-up until this renderer can seek. A
        // returning host must not report a stale position after buffering.
        return;
      }
      if (_needsCorrect || s.mediaId != _localMediaId) {
        _resume = (state: s, position: _roomPosition);
      }
      _needsCorrect = false;
      if (_handleExpiredResume(s)) return;
      final settled = trace?.pending == true && !_suppressed;
      final intent = _hostIntent;
      final clockGeneration = trace == null
          ? null
          : session.client.clock.generation;
      final reading = sample ? _sampleContext : null;
      // Read the player first, then the room, so both describe one moment.
      // An abandoned WebView read must release the correction lock. Bound
      // only this read: timing out commands could let stale loads or seeks
      // finish after a newer correction has already run.
      double? local;
      try {
        local = await player.currentTime.timeout(const Duration(seconds: 5));
      } on TimeoutException {
        // Loading a different title does not depend on the old position.
        // Keep same-title corrections waiting for a trustworthy reading.
        if (_localMediaId == null ||
            s.mediaId == null ||
            s.mediaId == _localMediaId) {
          rethrow;
        }
      }
      if (_disposed) return;
      if (!_current(s, epoch)) {
        _needsCorrect = true;
        _pendingCorrect = true;
        return;
      }
      // Buffering can start while the position read is outstanding.
      if (catchingUp && _localBuffering) {
        _needsCorrect = true;
        return;
      }
      final room = _roomPosition;
      final c = local == null
          ? LoadMedia(s.mediaId!, room, playing: s.playing)
          : policy.decide(
              roomMediaId: s.mediaId,
              roomPlaying: s.playing,
              roomPosition: room,
              localMediaId: _localMediaId,
              localPlaying: _localPlaying,
              localPosition: local,
              localBuffering: _localBuffering,
            );
      if (settled && local != null) _observeLanding(local, room);
      // Right after our own seek or load the player is still settling.
      if (local != null &&
          reading != null &&
          reading == _sampleContext &&
          !_suppressed) {
        _record(local, room, corrected: c is! NoCorrection);
      }
      switch (c) {
        case NoCorrection():
          _correctionFailed.value = false;
          return;
        case LoadMedia(:final mediaId, :final position, :final playing):
          if (playing) {
            await _command(
              () => player.loadVideoById(
                videoId: mediaId,
                startSeconds: position,
              ),
            );
          } else {
            await _command(
              () =>
                  player.cueVideoById(videoId: mediaId, startSeconds: position),
            );
          }
          // Give the iframe time to settle after the command completes.
          // A slow load must not consume the host input suppression window.
          _suppress(const Duration(seconds: 3));
          _localMediaId = mediaId;
        case SetPlaying(:final playing, :final position):
          if (position != null) {
            await _command(
              () => player.seekTo(seconds: position, allowSeekAhead: true),
            );
          }
          if (!_current(s, epoch)) {
            _needsCorrect = true;
            return;
          }
          await _command(playing ? player.playVideo : player.pauseVideo);
          _suppress();
        case SeekTo(:final position):
          if (trace != null &&
              !session.isHost &&
              s.playing &&
              _localPlaying &&
              s.mediaId == _localMediaId &&
              position.isFinite &&
              room.isFinite) {
            final clock = session.client.clock;
            final at = now().millisecondsSinceEpoch;
            _traceState = s;
            _traceGeneration = clock.generation;
            trace!.begin(
              commandMs: at,
              appliedLeadMs: ((position - room) * 1000).round(),
              rttMs: clock.bestRttMs ?? 0,
            );
            _checkTrace();
            if (clockGeneration != clock.generation) {
              trace!.exclude(TraceExclusion.staleClock);
            } else if (_suppressed || intent != _hostIntent) {
              trace!.exclude(TraceExclusion.seekRace);
            }
          }
          await _command(
            () => player.seekTo(seconds: position, allowSeekAhead: true),
          );
          _suppress();
      }
      if (_current(s, epoch)) _correctionFailed.value = false;
    } on PlatformException {
      // A WebView can briefly reject calls while initializing. Keep the
      // existing tick able to load the media after the player becomes ready.
      trace?.exclude(TraceExclusion.failed);
      if (_current(s, epoch)) _correctionFailed.value = true;
      _needsCorrect = true;
    } on TimeoutException {
      trace?.exclude(TraceExclusion.failed);
      if (_current(s, epoch)) _correctionFailed.value = true;
      _needsCorrect = true;
    } finally {
      _finishCorrection(s);
    }
  }

  void _finishCorrection(PlaybackState previous) {
    _busy = false;
    if (!_disposed &&
        (_pendingCorrect || !identical(previous, session.state))) {
      _pendingCorrect = false;
      unawaited(_correct());
    }
  }

  /// Log a drift sample while both the room and this player are playing
  /// the same media (other states say nothing about sync quality).
  void _record(double local, double room, {required bool corrected}) {
    final s = session.state;
    if (s.mediaId == null ||
        s.mediaId != _localMediaId ||
        !s.playing ||
        !_localPlaying) {
      return;
    }
    stats.add(
      DriftSample(
        at: now().millisecondsSinceEpoch,
        drift: local - room,
        corrected: corrected,
        rttMs: session.client.clock.bestRttMs,
      ),
    );
  }

  void dispose() {
    if (_disposed) return;
    trace?.exclude(TraceExclusion.interrupted);
    _disposed = true;
    _commandPending.dispose();
    _correctionFailed.dispose();
    _tick.cancel();
    session.removeListener(_trackRun);
    for (final s in _subs) {
      s.cancel();
    }
  }
}
