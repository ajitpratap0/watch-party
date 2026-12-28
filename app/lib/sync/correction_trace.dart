/// Numeric, session-local observations. Nothing here controls the player.
enum TraceExclusion {
  buffering,
  seekRace,
  staleClock,
  mediaChanged,
  handover,
  failed,
  interrupted,
}

typedef LeadPrediction = ({int fixedMs, int medianMs, int regressionMs});
typedef ErrorSummary = ({double medianMs, int p95Ms});

class CorrectionRow {
  CorrectionRow._(
    this.commandMs,
    this.appliedLeadMs,
    this.rttMs,
    this.prediction,
  );

  final int commandMs;
  final int appliedLeadMs;
  final int rttMs;
  final LeadPrediction prediction;
  int? _readMs, _roomMs, _localMs;
  TraceExclusion? _exclusion;
  int? get readMs => _readMs;
  int? get roomMs => _roomMs;
  int? get localMs => _localMs;
  TraceExclusion? get exclusion => _exclusion;
  int? get errorMs => _localMs == null ? null : _localMs! - _roomMs!;
  int? get targetMs => errorMs == null ? null : appliedLeadMs - errorMs!;
}

double _median(List<int> sorted) =>
    (sorted[(sorted.length - 1) ~/ 2] + sorted[sorted.length ~/ 2]) / 2;

/// One pending seek and a rolling history of finalized outcomes.
class CorrectionTrace {
  static const capacity = 64;
  static const _maxLandingMs = 5000;
  final _rows = <CorrectionRow>[];
  CorrectionRow? _pending;
  bool get pending => _pending != null;
  List<CorrectionRow> get rows => List.unmodifiable(_rows);

  void begin({
    required int commandMs,
    required int appliedLeadMs,
    required int rttMs,
  }) {
    exclude(TraceExclusion.seekRace);
    _pending = CorrectionRow._(
      commandMs,
      appliedLeadMs,
      rttMs,
      _predict(rttMs),
    );
  }

  // A player command may legitimately outlive the study window. Expire
  // the observation only, leaving the native command serialized.
  void expire(int atMs) {
    final row = _pending;
    if (row != null && atMs - row.commandMs > _maxLandingMs) {
      exclude(TraceExclusion.interrupted);
    }
  }

  void land({required int readMs, required int roomMs, required int localMs}) {
    final row = _pending;
    if (row == null) return;
    if (readMs <= row.commandMs || readMs - row.commandMs > _maxLandingMs) {
      exclude(TraceExclusion.interrupted);
      return;
    }
    row._readMs = readMs;
    row._roomMs = roomMs;
    row._localMs = localMs;
    _finish(row);
  }

  void exclude(TraceExclusion reason) {
    final row = _pending;
    if (row == null) return;
    row._exclusion = reason;
    _finish(row);
  }

  void _finish(CorrectionRow row) {
    _pending = null;
    if (_rows.length == capacity) _rows.removeAt(0);
    _rows.add(row);
  }

  // Freeze predictions before issuing the command. Only previous completed,
  // usable labels can contribute, even if this seek lands very late.
  LeadPrediction _predict(int rttMs) {
    final history = _rows.reversed
        .where((r) => r.targetMs != null)
        .take(16)
        .toList();
    const cold = (fixedMs: 100, medianMs: 100, regressionMs: 100);
    final n = history.length;
    if (n < 6) return cold;
    final targets = history.map((r) => r.targetMs!).toList()..sort();
    final median = _median(targets).clamp(0, 250).round();
    final x = history.fold(0.0, (sum, r) => sum + r.rttMs) / n;
    final y = targets.fold(0.0, (sum, v) => sum + v) / n;
    double variance = 0, covariance = 0;
    for (final row in history) {
      final dx = row.rttMs - x;
      variance += dx * dx;
      covariance += dx * (row.targetMs! - y);
    }
    final fitted = variance == 0
        ? 100
        : (y + (rttMs - x) * covariance / variance).clamp(0, 250).round();
    return (fixedMs: 100, medianMs: median, regressionMs: fitted);
  }

  ({
    int total,
    int valid,
    ErrorSummary? fixed,
    ErrorSummary? median,
    ErrorSummary? regression,
  })
  get summary {
    final valid = _rows.where((r) => r.targetMs != null).toList();
    ErrorSummary? score(int Function(LeadPrediction) lead) {
      if (valid.isEmpty) return null;
      final errors =
          valid.map((r) => (lead(r.prediction) - r.targetMs!).abs()).toList()
            ..sort();
      return (
        medianMs: _median(errors),
        p95Ms: errors[(errors.length * .95).ceil() - 1],
      );
    }

    return (
      total: _rows.length,
      valid: valid.length,
      fixed: score((p) => p.fixedMs),
      median: score((p) => p.medianMs),
      regression: score((p) => p.regressionMs),
    );
  }
}
