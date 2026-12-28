import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/sync/correction_trace.dart';
import 'package:watch_party/sync/drift_stats.dart';

DriftSample s(double drift, {bool corrected = false, int? rtt}) =>
    DriftSample(at: 1000, drift: drift, corrected: corrected, rttMs: rtt);

void main() {
  test('excluded corrections evict only trace rows and never train', () {
    final trace = CorrectionTrace();
    for (var i = 0; i <= CorrectionTrace.capacity; i++) {
      trace.begin(commandMs: i, appliedLeadMs: 100, rttMs: i);
      trace.exclude(TraceExclusion.seekRace);
    }
    expect(trace.rows, hasLength(CorrectionTrace.capacity));
    expect(trace.rows.first.commandMs, 1);
    expect(trace.rows.last.prediction.regressionMs, 100);
    expect(trace.summary.valid, 0);
    expect(trace.summary.fixed, isNull);
  });

  test('summarises absolute drift and corrections', () {
    final stats = DriftStats();
    for (final d in [0.1, -0.2, 0.05, -0.4, 0.3]) {
      stats.add(s(d, corrected: d.abs() > 0.25));
    }
    expect(stats.corrections, 2);
    expect(stats.percentile(0.5), 0.2);
    expect(stats.percentile(1), 0.4);
    expect(stats.withinGate(), 0.6);
    expect(stats.latest!.drift, 0.3);
  });

  test('keeps only the newest samples, and their corrections', () {
    final stats = DriftStats(capacity: 3);
    for (var i = 0; i < 5; i++) {
      stats.add(s(i / 10, corrected: i < 2));
    }
    expect(stats.samples.map((e) => e.drift), [0.2, 0.3, 0.4]);
    expect(stats.corrections, 0);
  });

  test('exports CSV and reports nothing when empty', () {
    final stats = DriftStats();
    expect(stats.percentile(0.5), isNull);
    expect(stats.withinGate(), isNull);
    stats.add(s(-0.1234, corrected: true, rtt: 42));
    stats.add(s(0.2));
    expect(
      stats.toCsv(),
      'at_ms,drift_s,corrected,rtt_ms\n1000,-0.123,1,42\n1000,0.200,0,',
    );
    stats.clear();
    expect(stats.samples, isEmpty);
    expect(stats.corrections, 0);
  });
}
