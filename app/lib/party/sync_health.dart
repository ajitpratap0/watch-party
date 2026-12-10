/// What the room's sync card shows (Figma "Live room" states).
enum SyncPhase {
  /// Within tolerance, or nothing to compare (paused, no video).
  synced,

  /// Behind or ahead; the automatic correction is catching up.
  syncing,

  /// Still off after [SyncHealthTracker.stuckAfter]: offer "Resync now".
  stuck,

  /// Just caught up after being off; shown briefly.
  recovered,
}

class SyncHealth {
  const SyncHealth(this.phase, {this.drift});
  final SyncPhase phase;

  /// Local minus room position in seconds, when known.
  final double? drift;

  /// Whole seconds behind (positive) for the "2s behind" label.
  int get secondsBehind => drift == null ? 0 : (-drift!).round().abs();
  bool get ahead => (drift ?? 0) > 0;

  static const ok = SyncHealth(SyncPhase.synced);
}

/// Turns the player's drift readings into the sync card's state. Pure, so
/// the screen only has to feed it the latest sample once a second.
class SyncHealthTracker {
  SyncHealthTracker({
    required this.tolerance,
    this.stuckAfter = const Duration(seconds: 6),
    this.recoveredFor = const Duration(seconds: 3),
    this.staleAfter = const Duration(milliseconds: 2500),
  });

  /// Drift (s) the player tolerates before correcting.
  final double tolerance;
  final Duration stuckAfter;
  final Duration recoveredFor;

  /// A sample older than this means we're not both playing any more.
  final Duration staleAfter;

  DateTime? _offSince;
  DateTime? _recoveredAt;

  /// [drift]: the latest sample's drift and when it was taken (null if none).
  SyncHealth update({
    required DateTime now,
    double? drift,
    DateTime? sampledAt,
  }) {
    final fresh =
        drift != null &&
        sampledAt != null &&
        now.difference(sampledAt) <= staleAfter;
    if (fresh && drift.abs() > tolerance) {
      _recoveredAt = null;
      final since = _offSince ??= now;
      final phase = now.difference(since) >= stuckAfter
          ? SyncPhase.stuck
          : SyncPhase.syncing;
      return SyncHealth(phase, drift: drift);
    }
    if (_offSince != null) {
      _offSince = null;
      // Only a real catch-up counts, not playback stopping.
      if (fresh) _recoveredAt = now;
    }
    final r = _recoveredAt;
    if (r != null && now.difference(r) < recoveredFor) {
      return SyncHealth(SyncPhase.recovered, drift: drift);
    }
    _recoveredAt = null;
    return SyncHealth(SyncPhase.synced, drift: fresh ? drift : null);
  }

  /// After a manual resync, start the clock again.
  void reset() {
    _offSince = null;
    _recoveredAt = null;
  }
}
