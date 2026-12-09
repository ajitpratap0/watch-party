/// One measurement of how far this phone's player was from the room.
class DriftSample {
  const DriftSample({
    required this.at,
    required this.drift,
    required this.corrected,
    this.rttMs,
  });

  /// Local wall-clock time of the sample, ms since epoch.
  final int at;

  /// Local player position minus room position, in seconds.
  final double drift;

  /// Whether this check made the player seek or change play state.
  final bool corrected;

  /// Best ping round trip at the time, if known.
  final int? rttMs;
}

/// Rolling record of drift samples for the real-device drift test.
/// The gate from the plan: drift under 0.25 s.
class DriftStats {
  DriftStats({this.capacity = 600});

  /// Samples kept (600 is 10 minutes at one a second).
  final int capacity;
  final _samples = <DriftSample>[];
  int _corrections = 0;

  List<DriftSample> get samples => List.unmodifiable(_samples);
  int get corrections => _corrections;
  DriftSample? get latest => _samples.isEmpty ? null : _samples.last;

  void add(DriftSample s) {
    _samples.add(s);
    if (s.corrected) _corrections++;
    if (_samples.length > capacity) {
      if (_samples.removeAt(0).corrected) _corrections--;
    }
  }

  void clear() {
    _samples.clear();
    _corrections = 0;
  }

  /// The [p]th percentile (0 to 1) of absolute drift, in seconds.
  double? percentile(double p) {
    if (_samples.isEmpty) return null;
    final sorted = _samples.map((s) => s.drift.abs()).toList()..sort();
    final i = ((sorted.length - 1) * p.clamp(0, 1)).round();
    return sorted[i];
  }

  /// Share of samples within [gate] seconds of the room.
  double? withinGate([double gate = 0.25]) {
    if (_samples.isEmpty) return null;
    final ok = _samples.where((s) => s.drift.abs() <= gate).length;
    return ok / _samples.length;
  }

  /// CSV for pasting into a sheet: one row per sample.
  String toCsv() {
    final rows = ['at_ms,drift_s,corrected,rtt_ms'];
    for (final s in _samples) {
      rows.add(
        '${s.at},${s.drift.toStringAsFixed(3)},'
        '${s.corrected ? 1 : 0},${s.rttMs ?? ''}',
      );
    }
    return rows.join('\n');
  }
}
