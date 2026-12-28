import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/sync/drift.dart';

void main() {
  test('the default drift policy uses the shared threshold', () {
    expect(const DriftPolicy().seekThreshold, DriftPolicy.defaultSeekThreshold);
    expect(const DriftPolicy().seekAheadLead, 0.1);
    expect(DriftPolicy.defaultSeekThreshold, 0.25);
  });
}
