import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:watch_party/sync/protocol.dart';
import 'package:watch_party/voice/voice_plan.dart';
import 'package:watch_party/voice/voice_service.dart';

VoicePeer peer(String session, {String user = 'u', bool muted = false}) =>
    VoicePeer(
      conn: 'c-$session',
      userId: user,
      sessionId: session,
      track: 'mic',
      muted: muted,
    );

void main() {
  test(
    'Android room voice keeps communication routing without taking media focus',
    () {
      expect(CloudflareVoice.androidAudioConfiguration.toMap(), {
        ...AndroidAudioConfiguration.communication.toMap(),
        'manageAudioFocus': false,
      });
    },
  );

  group('planPulls', () {
    test('pulls new peers, never our own session', () {
      final plan = planPulls(
        pulling: const [],
        peers: [peer('me'), peer('a'), peer('b')],
        mySessionId: 'me',
      );
      expect(plan.pull.map((p) => p.sessionId), ['a', 'b']);
      expect(plan.close, isEmpty);
    });

    test('closes pulls for people who left, keeps the rest', () {
      final plan = planPulls(
        pulling: const ['a/mic', 'gone/mic'],
        peers: [peer('a', muted: true), peer('c')],
        mySessionId: 'me',
      );
      expect(plan.pull.map((p) => p.sessionId), ['c']);
      expect(plan.close, ['gone/mic']);
    });

    test('muting does not cause a re-pull', () {
      final plan = planPulls(
        pulling: const ['a/mic'],
        peers: [peer('a', muted: true)],
        mySessionId: 'me',
      );
      expect(plan.isEmpty, isTrue);
    });
  });

  group('voice messages', () {
    test('parses voice updates and welcome peers', () {
      final m = ServerMessage.fromJson({
        't': 'voice',
        'peers': [
          {
            'conn': 'c1',
            'userId': 'alice',
            'sessionId': 's1',
            'track': 'mic',
            'muted': false,
          },
        ],
      });
      expect(m, isA<VoiceUpdate>());
      expect((m as VoiceUpdate).peers.single.key, 's1/mic');
      expect(Outgoing.voice(sessionId: 's1', track: 'mic', muted: true), {
        't': 'voice',
        'sessionId': 's1',
        'track': 'mic',
        'muted': true,
      });
      expect(Outgoing.voiceLeave(), {'t': 'voice', 'leave': true});
    });
  });
}
