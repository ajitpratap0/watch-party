import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter/widgets.dart' show AppLifecycleListener;

import '../party/party_session.dart';
import 'file_player.dart';

/// Keeps this phone's copy in step with the room.
///
/// The room's clock always leads, for the host too: the host's buttons change
/// the room, and every phone follows it. Small gaps are closed by playing
/// slightly faster or slower, which nobody notices; only big ones jump.
class FileSync extends ChangeNotifier {
  FileSync(this.session, this.player, {this.now = DateTime.now})
    : mediaId = session.state.mediaId {
    session.addListener(_onSession);
    player.changes.addListener(_onPlayer);
    _lifecycle = AppLifecycleListener(
      onHide: () => _setForeground(false),
      onShow: () => _setForeground(true),
    );
    _tick = Timer.periodic(tick, (_) => unawaited(correct()));
    unawaited(correct());
  }

  static const tick = Duration(milliseconds: 500);

  /// A gap (s) this big is closed by jumping.
  static const jumpAt = 0.7;

  /// Gaps below this are left alone; a correction runs until [settledAt].
  static const nudgeAt = 0.06;
  static const settledAt = 0.02;
  static const maxNudge = 0.05;

  /// While paused, being this close counts as the same frame.
  static const pausedTolerance = 0.25;

  final PartySession session;
  final FilePlayer player;
  final DateTime Function() now;
  final String? mediaId;

  late final AppLifecycleListener _lifecycle;
  late final Timer _tick;
  bool _foreground = true;
  bool _busy = false;
  bool _again = false;
  bool _disposed = false;
  double _speed = 1;
  bool _nudging = false;

  /// How far ahead to aim a jump, learned from where the last one landed.
  double _lead = 0.15;
  bool _landing = false;
  int _jumps = 0;
  int? _version;
  int? _endedVersion;
  DateTime _settleUntil = DateTime.fromMillisecondsSinceEpoch(0);

  /// The host's tap shows here at once; don't undo it before the room answers.
  int? _tappedVersion;
  DateTime _tappedUntil = DateTime.fromMillisecondsSinceEpoch(0);

  /// How far this phone is from the room (s, positive = ahead) at the last
  /// steady reading; null while it says nothing.
  double? drift;
  bool _failed = false;
  bool _buffering = false;

  double get length => player.length.inMicroseconds / 1e6;

  /// Where the room is, within this copy.
  double get roomPosition =>
      session.state.expectedPosition(session.serverNow()).clamp(0, length);

  bool get _tapPending =>
      _tappedVersion == session.state.version && now().isBefore(_tappedUntil);

  void _onSession() {
    if (session.state.mediaId != mediaId) return;
    unawaited(correct());
  }

  void _onPlayer() {
    if (_disposed) return;
    if (player.failed == _failed && player.buffering == _buffering) return;
    _failed = player.failed;
    _buffering = player.buffering;
    notifyListeners();
  }

  void _setForeground(bool value) {
    if (_foreground == value) return;
    _foreground = value;
    _settleUntil = DateTime.fromMillisecondsSinceEpoch(0);
    unawaited(correct());
  }

  // --- host controls ---------------------------------------------------------

  void _tapped() {
    _tappedVersion = session.state.version;
    _tappedUntil = now().add(const Duration(seconds: 2));
  }

  /// Play or pause for everyone. This phone answers the tap straight away.
  Future<void> toggle() async {
    if (_disposed || !session.ready || !session.isHost) return;
    final at = roomPosition;
    if (session.state.playing) {
      _tapped();
      session.pause(at);
      if (!_busy) await _run(player.pause);
      return;
    }
    // Pressing play at the end starts again.
    session.play(at >= length - 0.5 ? 0 : at);
  }

  void seek(double seconds) {
    if (_disposed || !session.ready || !session.isHost) return;
    session.seek(seconds.clamp(0, math.max(0, length - 0.5)).toDouble());
  }

  // --- following the room ----------------------------------------------------

  /// Bring the player to where the room is. Runs on every room change and
  /// twice a second; overlapping calls fold into one.
  Future<void> correct() async {
    if (_disposed || player.failed) return;
    if (_busy) {
      _again = true;
      return;
    }
    await _run(_follow);
    if (_again && !_disposed) {
      _again = false;
      unawaited(correct());
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    _busy = true;
    try {
      await action();
    } on PlatformException {
      // The next tick tries again.
    } finally {
      _busy = false;
    }
  }

  Future<void> _follow() async {
    final state = session.state;
    if (state.mediaId != mediaId) return;
    if (!_foreground) {
      _reading(null);
      if (player.playing) await player.pause();
      return;
    }
    // Keep going through a short disconnect: the last room clock still holds.
    if (!session.clockReady || _tapPending) return;

    if (_version != state.version) {
      // A new instruction from the room doesn't wait for the last one.
      _version = state.version;
      _settleUntil = DateTime.fromMillisecondsSinceEpoch(0);
      _landing = false;
      _jumps = 0;
    }
    final room = state.expectedPosition(session.serverNow());
    final started = state.countdownRemaining(session.serverNow()) == 0;
    if (!state.playing || !started || room >= length) {
      _reading(null);
      // The film is over: stop the room's clock, once.
      if (state.playing &&
          started &&
          session.ready &&
          session.isHost &&
          _endedVersion != state.version) {
        _endedVersion = state.version;
        session.pause(length);
      }
      if (player.playing) await player.pause();
      final want = math.min(room, length);
      final at = await player.position();
      if (_stale(state.version) || at == null) return;
      if ((at - want).abs() > pausedTolerance) await player.seek(want);
      return;
    }

    if (!player.playing) {
      final at = await player.position();
      if (_stale(state.version) || at == null) return;
      final target = _roomNow();
      if ((at - target).abs() > nudgeAt * 4) await _jump();
      await _setSpeed(state.rate);
      if (_stale(state.version)) return;
      await player.play();
      _settle(800);
      return;
    }
    if (player.buffering || now().isBefore(_settleUntil)) return;

    final at = await player.position();
    // Read the room right after the player, so both describe one moment.
    if (_stale(state.version) || at == null) return;
    final gap = at - _roomNow();
    if (_landing) {
      _landing = false;
      if (gap.abs() < 3) _lead = (_lead - gap).clamp(0, 3);
    }
    if (gap.abs() > jumpAt) {
      _reading(gap);
      _jumps++;
      await _setSpeed(state.rate);
      if (_stale(state.version)) return;
      await _jump();
      return;
    }
    _jumps = 0;
    _reading(gap);
    _nudging = gap.abs() > (_nudging ? settledAt : nudgeAt);
    final nudge = _nudging ? (-gap / 3).clamp(-maxNudge, maxNudge) : 0.0;
    await _setSpeed(state.rate * (1 + nudge));
  }

  double _roomNow() => session.state.expectedPosition(session.serverNow());

  bool _stale(int version) => _disposed || session.state.version != version;

  Future<void> _jump() async {
    _landing = true;
    // A phone that keeps missing gets longer to land, not more jumps.
    _settle(1000 + 1000 * math.min(_jumps, 6));
    await player.seek(math.min(_roomNow() + _lead, length));
  }

  void _settle(int ms) {
    final until = now().add(Duration(milliseconds: ms));
    if (until.isAfter(_settleUntil)) _settleUntil = until;
  }

  Future<void> _setSpeed(double speed) async {
    if ((speed - _speed).abs() < 0.004 && speed != session.state.rate) return;
    if (speed == _speed) return;
    _speed = speed;
    await player.setSpeed(speed);
  }

  void _reading(double? value) {
    if (_disposed || value == drift) return;
    drift = value;
    notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _tick.cancel();
    _lifecycle.dispose();
    session.removeListener(_onSession);
    player.changes.removeListener(_onPlayer);
    super.dispose();
  }
}
