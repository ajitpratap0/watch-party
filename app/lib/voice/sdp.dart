/// The `a=mid` of the first audio section in an SDP, which the Realtime API
/// needs to know which transceiver carries the mic.
String? audioMidOf(String sdp) {
  var inAudio = false;
  for (final raw in sdp.split('\n')) {
    final line = raw.trim();
    if (line.startsWith('m=')) {
      if (inAudio) return null;
      inAudio = line.startsWith('m=audio');
    } else if (inAudio && line.startsWith('a=mid:')) {
      return line.substring('a=mid:'.length);
    }
  }
  return null;
}
