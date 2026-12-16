import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/voice/voice_service.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const native = MethodChannel('FlutterWebRTC.Method');
  final messenger = binding.defaultBinaryMessenger;
  late CloudflareVoice voice;
  var peers = 0;
  Completer<void>? remoteDescription;
  var failIce = false;
  const track = {
    'id': 'mic',
    'label': 'Microphone',
    'kind': 'audio',
    'enabled': true,
  };
  const parameters = {
    'encodings': <Object>[],
    'headerExtensions': <Object>[],
    'codecs': <Object>[],
    'rtcp': {'cname': '', 'reducedSize': false},
  };

  Future<void> event(String state, {int? peer}) async {
    await messenger.handlePlatformMessage(
      'FlutterWebRTC/peerConnectionEventtiming-${peer ?? peers}',
      const StandardMethodCodec().encodeSuccessEnvelope({
        'event': 'peerConnectionState',
        'state': state,
      }),
      (_) {},
    );
    await Future<void>.delayed(Duration.zero);
  }

  setUp(() {
    peers = 0;
    remoteDescription = null;
    failIce = false;
    messenger.setMockMethodCallHandler(native, (call) async {
      switch (call.method) {
        case 'createPeerConnection':
          peers++;
          messenger.setMockMethodCallHandler(
            MethodChannel('FlutterWebRTC/peerConnectionEventtiming-$peers'),
            (_) async => null,
          );
          return {'peerConnectionId': 'timing-$peers'};
        case 'getUserMedia':
          return {
            'streamId': 'local',
            'audioTracks': [track],
            'videoTracks': <Object>[],
          };
        case 'addTransceiver':
          return {
            'transceiverId': 'tx',
            'direction': 'sendonly',
            'mid': '0',
            'sender': {
              'senderId': 'sender',
              'track': track,
              'rtpParameters': parameters,
              'ownsTrack': false,
            },
            'receiver': {
              'receiverId': 'receiver',
              'track': track,
              'rtpParameters': parameters,
            },
          };
        case 'createOffer':
          return {'type': 'offer', 'sdp': 'test-offer'};
        case 'setRemoteDescription':
          await remoteDescription?.future;
          return null;
        default:
          return null;
      }
    });
    voice = CloudflareVoice(
      api: ApiClient(
        token: () async => 'test-token',
        base: Uri.parse('http://test'),
        httpClient: MockClient((request) async {
          if (request.url.path.endsWith('/ice')) {
            return http.Response(
              jsonEncode({'iceServers': []}),
              failIce ? 503 : 200,
            );
          }
          if (request.url.path.endsWith('/session')) {
            return http.Response(
              jsonEncode({'sessionId': 'session-$peers'}),
              200,
            );
          }
          return http.Response(
            jsonEncode({
              'sessionDescription': {'type': 'answer', 'sdp': 'test-answer'},
            }),
            200,
          );
        }),
      ),
      code: 'ROOM',
      announce: (_) {},
    );
  });
  tearDown(() async {
    await voice.dispose();
    messenger.setMockMethodCallHandler(native, null);
    for (var i = 1; i <= peers; i++) {
      messenger.setMockMethodCallHandler(
        MethodChannel('FlutterWebRTC/peerConnectionEventtiming-$i'),
        null,
      );
    }
  });

  test(
    'signalling completion alone has no connected join measurement',
    () async {
      await voice.join();
      expect(voice.lastJoinMs, isNull);
      final waitForTransport = Stopwatch()..start();
      await Future<void>.delayed(const Duration(milliseconds: 25));
      final waitedMs = waitForTransport.elapsedMilliseconds;
      await event('connected');
      expect(voice.lastJoinMs, isNotNull);
      expect(voice.lastJoinMs, greaterThanOrEqualTo(waitedMs));
      final first = voice.lastJoinMs;
      await event('disconnected');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await event('connected');
      expect(voice.lastJoinMs, first);
    },
  );

  test('connected transport waits for signalling to finish', () async {
    remoteDescription = Completer<void>();
    final joining = voice.join();
    while (peers == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    await event('connected');
    expect(voice.lastJoinMs, isNull);
    remoteDescription!.complete();
    await joining;
    expect(voice.lastJoinMs, isNotNull);
  });

  test('a new failed attempt clears the previous join measurement', () async {
    await voice.join();
    await event('connected');
    expect(voice.lastJoinMs, isNotNull);
    await voice.leave();
    failIce = true;
    await expectLater(voice.join(), throwsA(isA<ApiException>()));
    expect(voice.lastJoinMs, isNull);
    await event('connected');
    expect(voice.lastJoinMs, isNull);
  });

  test('closed peer callbacks cannot measure a later attempt', () async {
    await voice.join();
    await voice.leave();
    await voice.join();
    expect(peers, 2);
    await event('connected', peer: 1);
    expect(voice.lastJoinMs, isNull);
    await event('connected', peer: 2);
    expect(voice.lastJoinMs, isNotNull);
  });

  test('a closed transport cannot later confirm the same join', () async {
    await voice.join();
    await event('closed');
    await event('connected');
    expect(voice.lastJoinMs, isNull);
  });
}
