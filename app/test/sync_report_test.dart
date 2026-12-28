import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/sync/correction_trace.dart';
import 'package:watch_party/sync/drift_stats.dart';
import 'package:watch_party/sync/sync_report.dart';

DriftSample sample(int at, double drift, {bool corrected = false}) =>
    DriftSample(at: at, drift: drift, corrected: corrected, rttMs: 42);

SyncReport report(DriftStats stats, {int now = 10000, bool playing = true}) =>
    SyncReport.capture(
      stats: stats,
      nowMs: now,
      playing: playing,
      role: 'guest',
      voice: 'failed, 0 on mic',
    );

void main() {
  test('paired errors and coverage stay separate from release reports', () {
    final stats = DriftStats()..add(sample(1000, 0.01));
    final before = report(stats).toText();
    final trace = CorrectionTrace();
    for (var i = 0; i < 2; i++) {
      trace.begin(commandMs: i * 3000, appliedLeadMs: 100, rttMs: 20);
      trace.land(readMs: i * 3000 + 2000, roomMs: 5000, localMs: 5010 + i * 20);
    }
    trace.begin(commandMs: 6000, appliedLeadMs: 100, rttMs: 20);
    trace.exclude(TraceExclusion.staleClock);
    expect(trace.summary.valid, 2);
    expect(trace.summary.total, 3);
    expect(trace.summary.fixed, (medianMs: 20.0, p95Ms: 30));
    expect(report(stats).toText(), before);
  });

  test('voice-only reports explicitly show unavailable drift and clock', () {
    final snapshot = report(DriftStats());
    expect(snapshot.sampleCount, 0);
    expect(snapshot.corrections, 0);
    expect(snapshot.currentDrift, isNull);
    expect(snapshot.median, isNull);
    expect(snapshot.p95, isNull);
    expect(snapshot.worst, isNull);
    expect(snapshot.underGate, isNull);
    expect(snapshot.sampleSpanMs, isNull);
    expect(snapshot.longestGapMs, isNull);
    expect(snapshot.firstSampleAtMs, isNull);
    expect(snapshot.lastSampleAtMs, isNull);
    final text = snapshot.toText();
    expect(text, contains('# samples 0, corrections 0'));
    expect(text, contains('# current_drift_s unknown'));
    expect(text, contains('# clock_offset_ms unknown, best_rtt_ms unknown'));
    expect(text, contains('# role guest'));
    expect(text, contains('# voice failed, 0 on mic'));
    expect(text, endsWith('at_ms,drift_s,corrected,rtt_ms'));
  });

  test('exports the displayed summaries using absolute drift', () {
    final stats = DriftStats();
    for (final drift in [0.1, -0.2, 0.05, -0.4, 0.3]) {
      stats.add(sample(10000, drift, corrected: drift.abs() > 0.25));
    }
    final snapshot = SyncReport.capture(
      stats: stats,
      nowMs: 10000,
      playing: true,
      role: 'host',
      voice: 'live, 2 on mic, 1 unmuted',
      connection: 'connected',
      clockOffsetMs: -12,
      bestRttMs: 42,
    );
    expect(snapshot.currentDrift, 0.3);
    expect(snapshot.median, stats.percentile(0.5));
    expect(snapshot.p95, stats.percentile(0.95));
    expect(snapshot.worst, 0.4);
    expect(snapshot.underGate, 0.6);
    expect(snapshot.corrections, 2);
    expect(snapshot.role, 'host');
    expect(snapshot.voice, 'live, 2 on mic, 1 unmuted');
    expect(snapshot.connection, 'connected');
    expect(snapshot.clockOffsetMs, -12);
    expect(snapshot.bestRttMs, 42);
    expect(snapshot.toText(), contains('# connection connected'));
    expect(snapshot.toText(), contains('# median_abs_drift_s 0.200'));
    expect(snapshot.toText(), contains('# p95_abs_drift_s 0.400'));
    expect(snapshot.toText(), contains('# worst_abs_drift_s 0.400'));
    expect(snapshot.toText(), contains('# share_abs_drift_under_0.25_s 0.600'));
    expect(
      snapshot.toText(),
      contains('# clock_offset_ms -12, best_rtt_ms 42'),
    );
    expect(snapshot.toText(), endsWith(stats.toCsv()));
  });

  test('the documented threshold excludes samples exactly at 0.25 seconds', () {
    final stats = DriftStats()
      ..add(sample(10000, 0.249))
      ..add(sample(10000, 0.25))
      ..add(sample(10000, -0.25))
      ..add(sample(10000, -0.249));
    expect(report(stats).underGate, 0.5);
    expect(stats.withinGate(), 1);
  });

  test('p95 comparison uses the unrounded reading at the 250 ms boundary', () {
    for (final drift in [0.2499, 0.25, 0.2501]) {
      final snapshot = report(DriftStats()..add(sample(10000, -drift)));
      expect(snapshot.toText(), contains('# p95_under_250_ms ${drift < 0.25}'));
    }
    expect(
      report(DriftStats()).toText(),
      contains('# p95_under_250_ms unknown'),
    );
  });

  for (final belowCount in [570, 569]) {
    test('default retention with $belowCount readings strictly under gate', () {
      final stats = DriftStats()..add(sample(0, -99, corrected: true));
      expect(stats.capacity, 600);
      for (var i = 1; i <= 600; i++) {
        final magnitude = i <= belowCount ? 0.2499 : 0.25;
        stats.add(
          sample(
            i * 1000 + (i >= 300 ? 20000 : 0),
            i.isOdd ? -magnitude : magnitude,
            corrected: i == 300,
          ),
        );
      }

      final snapshot = report(stats, now: 620000);
      expect(stats.samples, hasLength(600));
      expect(stats.corrections, 1);
      expect(snapshot.sampleCount, 600);
      expect(snapshot.corrections, 1);
      expect(snapshot.p95, belowCount == 570 ? 0.2499 : 0.25);
      expect(snapshot.p95UnderTarget, belowCount == 570);
      expect(snapshot.underGate, belowCount / 600);
      expect(snapshot.worst, 0.25);
      expect(snapshot.firstSampleAtMs, 1000);
      expect(snapshot.lastSampleAtMs, 620000);
      expect(snapshot.sampleSpanMs, 619000);
      expect(snapshot.longestGapMs, 21000);

      final text = snapshot.toText();
      final csv = text.substring(
        text.indexOf('at_ms,drift_s,corrected,rtt_ms'),
      );
      expect(csv, stats.toCsv());
      expect(csv.split('\n'), hasLength(601));
      expect(csv, isNot(contains('0,-99.000,1,42')));
      expect(csv, contains('320000,0.250,1,42'));
      expect(text, contains('# retention latest 600 samples'));
      expect(text, contains('# p95_abs_drift_s 0.250'));
      expect(text, contains('# p95_under_250_ms ${belowCount == 570}'));
      expect(text, isNot(contains('passed')));
      expect(text, isNot(contains('# room')));
      stats.clear();
      expect(snapshot.toText(), text);
      expect(report(stats).sampleCount, 0);
    });
  }

  for (final age in [-1, 0, 2500, 2501]) {
    test('current drift uses a non-future sample at age $age ms', () {
      final stats = DriftStats()..add(sample(10000, -0.123));
      final snapshot = report(stats, now: 10000 + age);
      expect(snapshot.currentDrift, age >= 0 && age <= 2500 ? -0.123 : null);
      expect(snapshot.p95, 0.123);
    });
  }

  test(
    'paused playback retains historical summaries without a current value',
    () {
      final stats = DriftStats()..add(sample(10000, -0.123));
      expect(report(stats, playing: false).currentDrift, isNull);
      expect(report(stats, playing: false).median, 0.123);
      expect(report(stats).currentDrift, -0.123);
    },
  );

  test('the retained interval and largest gap expose sparse sampling', () {
    final stats = DriftStats(capacity: 3)
      ..add(sample(1000, 0.1, corrected: true))
      ..add(sample(2000, 0.1))
      ..add(sample(4000, 0.1))
      ..add(sample(15000, 0.1));
    final snapshot = report(stats, now: 15000);
    expect(snapshot.sampleCount, 3);
    expect(snapshot.firstSampleAtMs, 2000);
    expect(snapshot.lastSampleAtMs, 15000);
    expect(snapshot.sampleSpanMs, 13000);
    expect(snapshot.longestGapMs, 11000);
    expect(snapshot.corrections, 0);
    expect(
      snapshot.toText(),
      contains('# sample_span_ms 13000, longest_gap_ms 11000'),
    );
    expect(snapshot.toText(), contains('# retention latest 3 samples'));
  });

  test('one sample gives zero span without inventing a sampling gap', () {
    final snapshot = report(DriftStats()..add(sample(10000, 0.1)));
    expect(snapshot.sampleSpanMs, 0);
    expect(snapshot.longestGapMs, isNull);
  });

  test('wall-clock adjustments do not create negative intervals', () {
    final stats = DriftStats()
      ..add(sample(12000, 0.1))
      ..add(sample(10000, 0.1))
      ..add(sample(11000, 0.1));
    final snapshot = report(stats, now: 11000);
    expect(snapshot.firstSampleAtMs, 10000);
    expect(snapshot.lastSampleAtMs, 12000);
    expect(snapshot.sampleSpanMs, 2000);
    expect(snapshot.longestGapMs, 1000);
    expect(snapshot.currentDrift, 0.1);
  });

  test('captured evidence remains immutable after new samples and reset', () {
    final stats = DriftStats()..add(sample(10000, -0.1234, corrected: true));
    final snapshot = report(stats);
    final text = snapshot.toText();
    stats.add(sample(11000, 5));
    stats.clear();
    expect(snapshot.toText(), text);
    expect(snapshot.sampleCount, 1);
    expect(snapshot.currentDrift, -0.1234);
    expect(snapshot.corrections, 1);
    expect(text, endsWith('10000,-0.123,1,42'));
    expect(report(stats).sampleCount, 0);
    expect(report(stats).p95, isNull);
    expect(text, isNot(contains('passed')));
    expect(text, isNot(contains('# room')));
  });
}
