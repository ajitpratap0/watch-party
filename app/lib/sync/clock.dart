/// NTP-style clock offset estimation over the party WebSocket.
///
/// Each ping/pong gives one sample: offset = serverTime - (sent + rtt / 2).
/// Samples with the lowest round trip are the most trustworthy, so we keep a
/// short window and use the offset of the fastest one.
class ClockSync {
  ClockSync({this.window = 8});

  final int window;
  final List<_Sample> _samples = [];

  int? _lastReceivedMs;
  int _generation = 0;
  int get generation => _generation;
  int? get lastReceivedMs => _lastReceivedMs;

  bool get hasEstimate => _samples.isNotEmpty;

  /// Best estimate of (server clock - local clock), in ms.
  int get offsetMs {
    if (_samples.isEmpty) return 0;
    final best = _samples.reduce((a, b) => a.rtt <= b.rtt ? a : b);
    return best.offset;
  }

  /// Round trip of the best sample, in ms (useful for diagnostics).
  int? get bestRttMs => _samples.isEmpty
      ? null
      : _samples.map((s) => s.rtt).reduce((a, b) => a < b ? a : b);

  void addSample({
    required int sentMs,
    required int serverMs,
    required int receivedMs,
  }) {
    final rtt = receivedMs - sentMs;
    if (rtt < 0) return;
    _lastReceivedMs = receivedMs;
    final offset = serverMs - (sentMs + rtt ~/ 2);
    _samples.add(_Sample(offset, rtt));
    if (_samples.length > window) _samples.removeAt(0);
  }

  int serverNow(int localNowMs) => localNowMs + offsetMs;

  void reset() {
    _generation++;
    _lastReceivedMs = null;
    _samples.clear();
  }
}

class _Sample {
  const _Sample(this.offset, this.rtt);
  final int offset;
  final int rtt;
}
