import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/party/sync_health.dart';

void main() {
  final t0 = DateTime(2026, 12, 10, 12);
  DateTime at(int s) => t0.add(Duration(seconds: s));

  test('in tolerance or no sample is synced', () {
    final t = SyncHealthTracker(tolerance: 1);
    expect(t.update(now: at(0)).phase, SyncPhase.synced);
    expect(
      t.update(now: at(1), drift: 0.4, sampledAt: at(1)).phase,
      SyncPhase.synced,
    );
  });

  test('off by more than tolerance is syncing, then stuck', () {
    final t = SyncHealthTracker(tolerance: 1);
    final h = t.update(now: at(0), drift: -2.2, sampledAt: at(0));
    expect(h.phase, SyncPhase.syncing);
    expect(h.secondsBehind, 2);
    expect(h.ahead, isFalse);
    expect(
      t.update(now: at(5), drift: -2, sampledAt: at(5)).phase,
      SyncPhase.syncing,
    );
    expect(
      t.update(now: at(6), drift: -2, sampledAt: at(6)).phase,
      SyncPhase.stuck,
    );
  });

  test('catching up shows back in sync briefly', () {
    final t = SyncHealthTracker(tolerance: 1);
    t.update(now: at(0), drift: -3, sampledAt: at(0));
    expect(
      t.update(now: at(1), drift: 0.1, sampledAt: at(1)).phase,
      SyncPhase.recovered,
    );
    expect(
      t.update(now: at(3), drift: 0.1, sampledAt: at(3)).phase,
      SyncPhase.recovered,
    );
    expect(
      t.update(now: at(4), drift: 0.1, sampledAt: at(4)).phase,
      SyncPhase.synced,
    );
  });

  test('a stale sample (playback stopped) is not a recovery', () {
    final t = SyncHealthTracker(tolerance: 1);
    t.update(now: at(0), drift: -3, sampledAt: at(0));
    expect(
      t.update(now: at(5), drift: -3, sampledAt: at(0)).phase,
      SyncPhase.synced,
    );
  });

  test('reset clears the stuck timer', () {
    final t = SyncHealthTracker(tolerance: 1);
    t.update(now: at(0), drift: -3, sampledAt: at(0));
    t.reset();
    expect(
      t.update(now: at(7), drift: -3, sampledAt: at(7)).phase,
      SyncPhase.syncing,
    );
  });
}
