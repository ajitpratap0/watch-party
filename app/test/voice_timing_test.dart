import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/voice/voice_service.dart';
import 'package:watch_party/sync/protocol.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const native = MethodChannel('FlutterWebRTC.Method');
  final messenger = binding.defaultBinaryMessenger;
  late CloudflareVoice voice;
  var peers = 0;
  Completer<void>? remoteDescription;
  var failIce = false;
  var failPull = false;
  Completer<void>? pullResponse;
  Completer<void>? requestingPull;
  var assignedMid = '7';
  Completer<void>? sessionResponse;
  Completer<void>? requestingSession;
  var failOffer = false;
  var failSession = false;
  var sessionRequests = 0;
  final publishes = <Map<String, dynamic>>[];
  var denyMicrophone = false;
  Completer<void>? releaseMicrophone;
  Completer<void>? requestingMicrophone;
  final nativeCalls = <MethodCall>[];
  final announcements = <Map<String, Object?>>[];
  final pulls = <Map<String, dynamic>>[];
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
    sessionResponse = null;
    requestingSession = null;
    failOffer = false;
    failSession = false;
    sessionRequests = 0;
    peers = 0;
    remoteDescription = null;
    failIce = false;
    failPull = false;
    pullResponse = null;
    requestingPull = null;
    assignedMid = '7';
    publishes.clear();
    denyMicrophone = false;
    releaseMicrophone = null;
    requestingMicrophone = null;
    nativeCalls.clear();
    announcements.clear();
    pulls.clear();
    messenger.setMockMethodCallHandler(native, (call) async {
      nativeCalls.add(call);
      switch (call.method) {
        case 'createPeerConnection':
          peers++;
          messenger.setMockMethodCallHandler(
            MethodChannel('FlutterWebRTC/peerConnectionEventtiming-$peers'),
            (_) async => null,
          );
          return {'peerConnectionId': 'timing-$peers'};
        case 'getUserMedia':
          requestingMicrophone?.complete();
          await releaseMicrophone?.future;
          if (denyMicrophone) {
            throw PlatformException(code: 'permission_denied');
          }
          return {
            'streamId': 'local-$peers',
            'audioTracks': [
              {...track, 'id': 'mic-$peers'},
            ],
            'videoTracks': <Object>[],
          };
        case 'setLocalDescription':
          await messenger.handlePlatformMessage(
            'FlutterWebRTC/peerConnectionEventtiming-$peers',
            const StandardMethodCodec().encodeSuccessEnvelope({
              'event': 'iceGatheringState',
              'state': 'complete',
            }),
            (_) {},
          );
          return null;
        case 'getLocalDescription':
          return {'type': 'offer', 'sdp': 'gathered-offer'};
        case 'getTransceivers':
        case 'addTransceiver':
          Map<String, Object> transceiver(String sender, String mid) => {
            'transceiverId': 'tx-$sender',
            'direction': 'sendonly',
            'mid': mid,
            'sender': {
              'senderId': sender,
              'track': {
                ...track,
                'id': sender == 'sender' ? 'mic-$peers' : 'other',
              },
              'rtpParameters': parameters,
              'ownsTrack': false,
            },
            'receiver': {
              'receiverId': 'receiver',
              'track': track,
              'rtpParameters': parameters,
            },
          };
          // Android returns a snapshot with an unassigned MID until the
          // local description is set. The sender is stable across reads.
          if (call.method == 'addTransceiver') return transceiver('sender', '');
          return {
            'transceivers': [
              transceiver('other', '1'),
              transceiver('sender', assignedMid),
            ],
          };
        case 'createOffer':
          if (failOffer) throw PlatformException(code: 'offer_failed');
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
            sessionRequests++;
            if (failSession) return http.Response('{}', 503);
            requestingSession?.complete();
            await sessionResponse?.future;
            return http.Response(
              jsonEncode({'sessionId': 'session-$peers'}),
              200,
            );
          }
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final tracks = body['tracks'] as List?;
          if (tracks != null && tracks.first['location'] == 'local') {
            publishes.add(body);
            if (tracks.first['mid'] == '') {
              return http.Response('{"error":"bad_tracks"}', 400);
            }
          }
          if (tracks != null &&
              tracks.isNotEmpty &&
              tracks.first['location'] == 'remote') {
            pulls.add(body);
            requestingPull?.complete();
            await pullResponse?.future;
            if (failPull) return http.Response('{}', 503);
            return http.Response(
              jsonEncode({
                'tracks': [
                  {
                    'sessionId': 'friend-session',
                    'trackName': 'mic',
                    'mid': '1',
                  },
                ],
              }),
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
      announce: announcements.add,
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
    'a remote pull failure releases capture and allows manual retry',
    () async {
      await voice.join();
      await event('connected');
      failPull = true;
      voice.updatePeers(const [
        VoicePeer(
          conn: 'friend',
          userId: 'friend',
          sessionId: 'friend-session',
          track: 'mic',
          muted: false,
        ),
      ]);
      await pumpEventQueue(times: 100);
      expect(voice.status.value, VoiceStatus.failed);
      expect(announcements.last, {'t': 'voice', 'leave': true});
      expect(nativeCalls.where((c) => c.method == 'trackDispose').length, 1);
      failPull = false;
      await voice.join();
      expect(voice.status.value, VoiceStatus.live);
      expect(pulls.length, 2);
    },
  );

  test(
    'late remote failure cannot override leave and a queued rejoin',
    () async {
      await voice.join();
      failPull = true;
      pullResponse = Completer<void>();
      requestingPull = Completer<void>();
      voice.updatePeers(const [
        VoicePeer(
          conn: 'friend',
          userId: 'friend',
          sessionId: 'friend-session',
          track: 'mic',
          muted: false,
        ),
      ]);
      await requestingPull!.future;
      final leaving = voice.leave();
      voice.updatePeers(const []);
      final rejoining = voice.join();
      pullResponse!.complete();
      await leaving;
      await rejoining;
      expect(voice.status.value, VoiceStatus.live);
      expect(peers, 2);
      expect(nativeCalls.where((c) => c.method == 'trackDispose').length, 1);
      await event('connected', peer: 1);
      expect(voice.lastJoinMs, isNull);
      await event('connected', peer: 2);
      expect(voice.lastJoinMs, isNotNull);
    },
  );

  test('initial remote pull failure withdraws published microphone', () async {
    failPull = true;
    voice.updatePeers(const [
      VoicePeer(
        conn: 'friend',
        userId: 'friend',
        sessionId: 'friend-session',
        track: 'mic',
        muted: false,
      ),
    ]);
    await expectLater(voice.join(), throwsA(isA<ApiException>()));
    expect(voice.status.value, VoiceStatus.failed);
    expect(announcements.last, {'t': 'voice', 'leave': true});
    expect(nativeCalls.where((c) => c.method == 'trackDispose').length, 1);
  });

  for (final leave in [false, true]) {
    test('microphone offer overlaps session request, leave=$leave', () async {
      sessionResponse = Completer<void>();
      requestingSession = Completer<void>();
      final joining = voice.join();
      await requestingSession!.future;
      await pumpEventQueue();
      final offeredBeforeSession = nativeCalls.any(
        (c) => c.method == 'setLocalDescription',
      );
      final leaving = leave ? voice.leave() : null;
      sessionResponse!.complete();
      await joining;
      await leaving;
      expect(offeredBeforeSession, isTrue);
      expect(publishes.length, leave ? 0 : 1);
      expect(voice.status.value, leave ? VoiceStatus.off : VoiceStatus.live);
      if (leave) {
        expect(nativeCalls.where((c) => c.method == 'trackDispose').length, 1);
        expect(
          nativeCalls.where((c) => c.method == 'peerConnectionClose').length,
          1,
        );
      }
    });
  }

  test('failed parallel offer cleans up without publishing', () async {
    failOffer = true;
    await expectLater(voice.join(), throwsA(isA<String>()));
    expect(voice.status.value, VoiceStatus.failed);
    expect(publishes, isEmpty);
    expect(nativeCalls.where((c) => c.method == 'trackDispose').length, 1);
    expect(
      nativeCalls.where((c) => c.method == 'peerConnectionClose').length,
      1,
    );
  });

  test('failed parallel session cleans up without publishing', () async {
    failSession = true;
    await expectLater(voice.join(), throwsA(isA<ApiException>()));
    expect(voice.status.value, VoiceStatus.failed);
    expect(publishes, isEmpty);
    expect(nativeCalls.where((c) => c.method == 'trackDispose').length, 1);
    expect(
      nativeCalls.where((c) => c.method == 'peerConnectionClose').length,
      1,
    );
  });

  test('publishes the assigned microphone MID and local description', () async {
    await voice.join();
    final body = publishes.single;
    expect((body['tracks'] as List).single, {
      'location': 'local',
      'mid': '7',
      'trackName': 'mic',
    });
    expect(body['sessionDescription'], {
      'type': 'offer',
      'sdp': 'gathered-offer',
    });
    final calls = nativeCalls.map((c) => c.method).toList();
    expect(
      calls.indexOf('getTransceivers'),
      greaterThan(calls.indexOf('setLocalDescription')),
    );
    expect(voice.status.value, VoiceStatus.live);
  });

  test(
    'an unassigned microphone never sends a malformed publish and can retry',
    () async {
      assignedMid = '';
      await expectLater(voice.join(), throwsStateError);
      expect(publishes, isEmpty);
      expect(announcements, isEmpty);
      expect(voice.status.value, VoiceStatus.failed);
      expect(nativeCalls.any((c) => c.method == 'peerConnectionClose'), isTrue);
      assignedMid = '0';
      await voice.join();
      expect((publishes.single['tracks'] as List).single['mid'], '0');
      expect(voice.status.value, VoiceStatus.live);
    },
  );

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

  test(
    'a transient disconnect measures from the first loss of a live peer',
    () async {
      await voice.join();
      await event('disconnected');
      expect(voice.recovering, isFalse);
      await event('connected');
      expect(voice.lastRecoveryMs, isNull);
      final join = voice.lastJoinMs;
      await event('disconnected');
      expect(voice.recovering, isTrue);
      final gap = Stopwatch()..start();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final minimum = gap.elapsedMilliseconds;
      await event('disconnected');
      await event('connected');
      expect(voice.recovering, isFalse);
      expect(voice.lastRecoveryMs, greaterThanOrEqualTo(minimum));
      expect(voice.lastJoinMs, join);
      final completed = voice.lastRecoveryMs;
      await event('connected');
      expect(voice.lastRecoveryMs, completed);
      await event('disconnected');
      expect(voice.lastRecoveryMs, isNull);
      await voice.leave();
      await event('connected');
      expect(voice.recovering, isFalse);
      expect(voice.lastRecoveryMs, isNull);
    },
  );

  test(
    'recovery includes time before replacement and waits for signalling',
    () async {
      await voice.join();
      await event('connected');
      await event('disconnected');
      final gap = Stopwatch()..start();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final minimum = gap.elapsedMilliseconds;
      remoteDescription = Completer<void>();
      await event('failed');
      await pumpEventQueue(times: 100);
      expect(peers, 2);
      await event('connected', peer: 1);
      await event('connected', peer: 2);
      expect(voice.recovering, isTrue);
      expect(voice.lastRecoveryMs, isNull);
      remoteDescription!.complete();
      await pumpEventQueue();
      expect(voice.recovering, isFalse);
      expect(voice.lastRecoveryMs, greaterThanOrEqualTo(minimum));
      await voice.leave();
      await voice.join();
      expect(voice.lastRecoveryMs, isNull);
    },
  );

  test('an unsuccessful replacement cannot claim transport recovery', () async {
    await voice.join();
    await event('connected');
    failIce = true;
    await event('failed');
    await pumpEventQueue(times: 100);
    expect(voice.status.value, VoiceStatus.failed);
    expect(voice.recovering, isFalse);
    expect(voice.lastRecoveryMs, isNull);
    failIce = false;
    await voice.join();
    await event('connected');
    expect(voice.lastRecoveryMs, isNull);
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

  test(
    'muted voice replaces a failed transport and pulls peers again',
    () async {
      voice.updatePeers(const [
        VoicePeer(
          conn: 'friend',
          userId: 'friend',
          sessionId: 'friend-session',
          track: 'mic',
          muted: false,
        ),
      ]);
      await voice.join();
      await event('connected');
      await voice.setMuted(true);
      await event('failed');
      for (
        var i = 0;
        i < 100 && (peers < 2 || voice.status.value != VoiceStatus.live);
        i++
      ) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(peers, 2);
      expect(voice.status.value, VoiceStatus.live);
      expect(voice.muted.value, isTrue);
      expect(
        nativeCalls
            .where((c) => c.method == 'trackDispose')
            .map((c) => c.arguments['trackId']),
        contains('mic-1'),
      );
      expect(
        nativeCalls
            .where((c) => c.method == 'peerConnectionClose')
            .map((c) => c.arguments['peerConnectionId']),
        contains('timing-1'),
      );
      expect(
        nativeCalls
            .where(
              (c) =>
                  c.method == 'mediaStreamTrackSetEnable' &&
                  c.arguments['trackId'] == 'mic-2',
            )
            .map((c) => c.arguments['enabled']),
        [false],
      );
      expect(announcements.last, containsPair('sessionId', 'session-2'));
      expect(announcements.last, containsPair('muted', true));
      expect(pulls.map((p) => p['sessionId']), ['session-1', 'session-2']);
      final count = announcements.length;
      await event('failed', peer: 1);
      await event('connected', peer: 1);
      expect(peers, 2);
      expect(announcements.length, count);
      expect(voice.lastJoinMs, isNull);
      expect(voice.recovering, isTrue);
      await event('connected', peer: 2);
      expect(voice.lastJoinMs, isNotNull);
      expect(voice.lastRecoveryMs, isNotNull);
    },
  );

  test(
    'manual retry recovers after microphone permission is granted',
    () async {
      denyMicrophone = true;
      await expectLater(voice.join(), throwsA(contains('getUserMedia')));
      expect(voice.status.value, VoiceStatus.failed);
      expect(
        nativeCalls.where((c) => c.method == 'peerConnectionClose').length,
        1,
      );
      expect(announcements, isEmpty);
      expect(sessionRequests, 0);
      denyMicrophone = false;
      await voice.join();
      await event('connected');
      expect(peers, 2);
      expect(voice.status.value, VoiceStatus.live);
      expect(voice.lastJoinMs, isNotNull);
      expect(announcements.single, containsPair('sessionId', 'session-2'));
    },
  );

  test('leaving during microphone acquisition stops late tracks', () async {
    requestingMicrophone = Completer<void>();
    releaseMicrophone = Completer<void>();
    final joining = voice.join();
    await requestingMicrophone!.future;
    final leaving = voice.leave();
    releaseMicrophone!.complete();
    await joining;
    await leaving;
    expect(voice.status.value, VoiceStatus.off);
    expect(announcements.where((a) => a.containsKey('sessionId')), isEmpty);
    expect(
      nativeCalls
          .where((c) => c.method == 'trackDispose')
          .map((c) => c.arguments['trackId']),
      contains('mic-1'),
    );
    expect(
      nativeCalls
          .where((c) => c.method == 'streamDispose')
          .map((c) => c.arguments['streamId']),
      contains('local-1'),
    );
    await event('failed');
    expect(peers, 1);
  });

  test('a closed transport cannot later confirm the same join', () async {
    await voice.join();
    await event('closed');
    await event('connected');
    expect(voice.lastJoinMs, isNull);
  });
}
