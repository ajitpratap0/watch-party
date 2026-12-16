import 'drift_stats.dart';

/// One immutable view of the phone's retained steady-playback measurements.
/// Its summaries and CSV describe the same capture, even after a stats reset.
class SyncReport {
  static const targetSeconds = 0.25;

  SyncReport._({
    required this.currentDrift,
    required this.median,
    required this.p95,
    required this.worst,
    required this.underGate,
    required this.sampleCount,
    required this.corrections,
    required this.firstSampleAtMs,
    required this.lastSampleAtMs,
    required this.longestGapMs,
    required this.role,
    required this.voice,
    required this.connection,
    required this.clockOffsetMs,
    required this.bestRttMs,
    required this._capacity,
    required this._samples,
  });

  factory SyncReport.capture({
    required DriftStats stats,
    required int nowMs,
    required bool playing,
    required String role,
    required String voice,
    String? connection,
    int? clockOffsetMs,
    int? bestRttMs,
  }) {
    final samples = stats.samples;
    final latest = samples.isEmpty ? null : samples.last;
    final age = latest == null ? null : nowMs - latest.at;
    final times = samples.map((s) => s.at).toList()..sort();
    final absoluteDrift = samples.map((s) => s.drift.abs()).toList()..sort();
    int? longestGap;
    for (var i = 1; i < times.length; i++) {
      final gap = times[i] - times[i - 1];
      if (longestGap == null || gap > longestGap) longestGap = gap;
    }
    return SyncReport._(
      currentDrift: playing && age != null && age >= 0 && age <= 2500
          ? latest!.drift
          : null,
      median: DriftStats.percentileOfSorted(absoluteDrift, 0.5),
      p95: DriftStats.percentileOfSorted(absoluteDrift, 0.95),
      worst: DriftStats.percentileOfSorted(absoluteDrift, 1),
      underGate: samples.isEmpty
          ? null
          : samples.where((s) => s.drift.abs() < targetSeconds).length /
                samples.length,
      sampleCount: samples.length,
      corrections: stats.corrections,
      firstSampleAtMs: times.isEmpty ? null : times.first,
      lastSampleAtMs: times.isEmpty ? null : times.last,
      longestGapMs: longestGap,
      role: role,
      voice: voice,
      connection: connection,
      clockOffsetMs: clockOffsetMs,
      bestRttMs: bestRttMs,
      capacity: stats.capacity,
      samples: samples,
    );
  }

  /// Signed local-minus-room drift, absent when paused, stale or future-dated.
  final double? currentDrift;
  final double? median;
  final double? p95;
  // Compare before rounding to milliseconds. This describes the sample set,
  // independent of whether the full phone test has been run.
  bool? get p95UnderTarget => p95 == null ? null : p95! < targetSeconds;
  final double? worst;

  /// Share with absolute drift strictly below 0.25 seconds.
  final double? underGate;
  final int sampleCount;
  final int corrections;
  final int? firstSampleAtMs;
  final int? lastSampleAtMs;

  /// Largest interval between retained timestamps. Absent below two samples.
  /// Times are sorted because the device's wall clock can move backward.
  final int? longestGapMs;

  /// Callers supply status summaries without room, user or peer identifiers.
  final String role;
  final String voice;
  final String? connection;
  final int? clockOffsetMs;
  final int? bestRttMs;
  final int _capacity;
  final List<DriftSample> _samples;

  int? get sampleSpanMs =>
      firstSampleAtMs == null ? null : lastSampleAtMs! - firstSampleAtMs!;

  /// Comments precede the unchanged CSV schema used by the phone checklist.
  /// Sample count and gaps support manual review of incomplete observations.
  String toText() {
    String decimal(double? value) => value?.toStringAsFixed(3) ?? 'unknown';
    return [
      '# SyncRoom sync report',
      '# role $role',
      if (connection != null) '# connection $connection',
      '# measurement steady YouTube playback',
      '# retention latest $_capacity samples',
      '# current_drift_s ${decimal(currentDrift)}',
      '# median_abs_drift_s ${decimal(median)}',
      '# p95_abs_drift_s ${decimal(p95)}',
      '# p95_under_250_ms ${p95UnderTarget ?? 'unknown'}',
      '# worst_abs_drift_s ${decimal(worst)}',
      '# share_abs_drift_under_0.25_s ${decimal(underGate)}',
      '# samples $sampleCount, corrections $corrections',
      '# first_sample_at_ms ${firstSampleAtMs ?? 'unknown'}, '
          'last_sample_at_ms ${lastSampleAtMs ?? 'unknown'}',
      '# sample_span_ms ${sampleSpanMs ?? 'unknown'}, '
          'longest_gap_ms ${longestGapMs ?? 'unknown'}',
      '# clock_offset_ms ${clockOffsetMs ?? 'unknown'}, '
          'best_rtt_ms ${bestRttMs ?? 'unknown'}',
      '# voice $voice',
      DriftStats.samplesToCsv(_samples),
    ].join('\n');
  }
}
