import '../sync/protocol.dart';

/// What to change so we hear exactly the other people who are publishing.
class PullPlan {
  const PullPlan({required this.pull, required this.close});

  /// Peers to start pulling.
  final List<VoicePeer> pull;

  /// Keys ("session/track") of pulls to stop.
  final List<String> close;

  bool get isEmpty => pull.isEmpty && close.isEmpty;
}

/// Compare who is publishing with what we already pull. Never pull our own
/// session (that would play our own voice back to us).
PullPlan planPulls({
  required Iterable<String> pulling,
  required List<VoicePeer> peers,
  required String? mySessionId,
}) {
  final wanted = {
    for (final p in peers)
      if (p.sessionId != mySessionId) p.key: p,
  };
  final have = pulling.toSet();
  return PullPlan(
    pull: [
      for (final e in wanted.entries)
        if (!have.contains(e.key)) e.value,
    ],
    close: [
      for (final k in have)
        if (!wanted.containsKey(k)) k,
    ],
  );
}
