/// What the local player should do to match the room.
sealed class Correction {
  const Correction();
}

class NoCorrection extends Correction {
  const NoCorrection();
}

class SeekTo extends Correction {
  const SeekTo(this.position);
  final double position;
}

class SetPlaying extends Correction {
  const SetPlaying(this.playing, {this.position});
  final bool playing;
  final double? position;
}

class LoadMedia extends Correction {
  const LoadMedia(this.mediaId, this.position, {required this.playing});
  final String mediaId;
  final double position;
  final bool playing;
}

/// Pure decision logic for keeping one player in step with the room.
/// Run it on every room update and once a second.
class DriftPolicy {
  const DriftPolicy({
    this.seekThreshold = defaultSeekThreshold,
    this.seekAheadLead = 0.1,
  });

  /// Drift (seconds) that triggers a seek unless a policy says otherwise.
  static const defaultSeekThreshold = 0.25;

  /// Drift (seconds) above which we seek. Below it, people can't notice.
  final double seekThreshold;

  /// Seeking takes a moment; land slightly ahead so we arrive in step.
  final double seekAheadLead;

  Correction decide({
    required String? roomMediaId,
    required bool roomPlaying,
    required double roomPosition,
    required String? localMediaId,
    required bool localPlaying,
    required double localPosition,
    required bool localBuffering,
  }) {
    if (roomMediaId == null) return const NoCorrection();
    if (roomMediaId != localMediaId) {
      return LoadMedia(roomMediaId, roomPosition, playing: roomPlaying);
    }
    if (roomPlaying != localPlaying && !(roomPlaying && localBuffering)) {
      return SetPlaying(roomPlaying, position: roomPosition);
    }
    // While buffering the player can't seek usefully; wait.
    if (localBuffering) return const NoCorrection();
    final drift = (localPosition - roomPosition).abs();
    if (drift > seekThreshold) {
      return SeekTo(roomPlaying ? roomPosition + seekAheadLead : roomPosition);
    }
    return const NoCorrection();
  }
}
