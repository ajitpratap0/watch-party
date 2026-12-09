import 'package:flutter_test/flutter_test.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/voice/sdp.dart';

void main() {
  group('audioMidOf', () {
    test('finds the mid of the audio section', () {
      const sdp =
          'v=0\r\n'
          'o=- 1 2 IN IP4 127.0.0.1\r\n'
          'a=group:BUNDLE 0 1\r\n'
          'm=video 9 UDP/TLS/RTP/SAVPF 96\r\n'
          'a=mid:0\r\n'
          'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
          'a=sendonly\r\n'
          'a=mid:1\r\n';
      expect(audioMidOf(sdp), '1');
    });

    test('returns null without an audio mid', () {
      expect(audioMidOf('v=0\r\nm=audio 9 RTP/AVP 0\r\nm=video 9\r\n'), null);
      expect(audioMidOf(''), null);
    });
  });

  test('voice messages round-trip', () {
    final m = ServerMessage.fromJson({
      't': 'voice',
      'peers': [
        {'userId': 'a', 'session': 's1', 'track': 'mic-a'},
      ],
    });
    expect(m, isA<VoiceUpdate>());
    expect((m as VoiceUpdate).peers.single.track, 'mic-a');
    expect(Outgoing.voice('s1', 'mic-a'), {
      't': 'voice',
      'session': 's1',
      'track': 'mic-a',
    });
    expect(Outgoing.voice(null, null), {
      't': 'voice',
      'session': null,
      'track': null,
    });
  });
}
