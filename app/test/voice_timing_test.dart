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
  var denyMicrophone = false;
  Completer<void>? releaseMicrophone;
  Completer<void>? requestingMicrophone;
  final nativeCalls = <MethodCall>[];
  final announcements = <Map<String, Object?>>[];
  final pulls = <Map<String, dynamic>>[];
  final closes = <Map<String, dynamic>>[];
  final remoteMids = <String, Map<String, String>>{};
  Completer<void>? replacementPull;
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
    denyMicrophone = false;
    releaseMicrophone = null;
    requestingMicrophone = null;
    nativeCalls.clear();
    announcements.clear();
    pulls.clear();
    closes.clear();
    remoteMids.clear();
    replacementPull = null;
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
        case 'getTransceivers':
          final id = call.arguments['peerConnectionId'] as String;
          final session = id.replaceFirst('timing-', 'session-');
          return {
            'transceivers': [
              for (final mid in (remoteMids[session]?.values ?? <String>[]))
                {
                  'transceiverId': 'remote-$mid',
                  'direction': 'recvonly',
                  'mid': mid,
                  'sender': {
                    'senderId': 'sender-$mid',
                    'track': track,
                    'rtpParameters': parameters,
                    'ownsTrack': false,
                  },
                  'receiver': {
                    'receiverId': 'receiver-$mid',
                    'track': track,
                    'rtpParameters': parameters,
                  },
                },
            ],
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
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          if (request.url.path.endsWith('/close')) closes.add(body);
          final tracks = body['tracks'] as List?;
          if (tracks != null &&
              tracks.isNotEmpty &&
              tracks.first['location'] == 'remote') {
            pulls.add(body);
            final session = body['sessionId'] as String;
            final mids = remoteMids.putIfAbsent(session, () => {});
            final responseTracks = [
              for (final remote in tracks)
                {
                  'sessionId': remote['sessionId'],
                  'trackName': remote['trackName'],
                  'mid': mids.putIfAbsent(
                    '${remote['sessionId']}/${remote['trackName']}',
                    () => '${mids.length + 1}',
                  ),
                },
            ];
            if (session == 'session-2' &&
                replacementPull != null &&
                !replacementPull!.isCompleted) {
              replacementPull!.complete();
            }
            return http.Response(jsonEncode({'tracks': responseTracks}), 200);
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
    'seven remote peers survive muted replacement and membership changes',
    () async {
      VoicePeer remote(int id, {String? session}) => VoicePeer(
        conn: 'friend-$id',
        userId: 'user-$id',
        sessionId: session ?? 'remote-session-$id',
        track: 'mic-$id',
        muted: id.isEven,
      );
      List<Map<String, Object>> expectedTracks(Iterable<VoicePeer> members) => [
        for (final member in members)
          {
            'location': 'remote',
            'sessionId': member.sessionId,
            'trackName': member.track,
          },
      ];
      final members = [for (var id = 1; id <= 7; id++) remote(id)];
      voice.updatePeers(members);
      await voice.join();
      await event('connected');
      expect(pulls, hasLength(1));
      expect(pulls.single['sessionId'], 'session-1');
      expect(pulls.single['tracks'], expectedTracks(members));
      voice.updatePeers(members);
      await voice.join(); // Drain the serialized membership update.
      expect(pulls, hasLength(1));
      await voice.setMuted(true);
      replacementPull = Completer<void>();
      await event('failed');
      await replacementPull!.future;
      await voice.join();
      expect(peers, 2);
      expect(pulls, hasLength(2));
      expect(pulls.last['sessionId'], 'session-2');
      expect(pulls.last['tracks'], expectedTracks(members));
      expect(voice.muted.value, isTrue);
      expect(announcements.last, containsPair('sessionId', 'session-2'));
      expect(announcements.last, containsPair('muted', true));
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
      final announcementCount = announcements.length;
      await event('failed', peer: 1);
      await event('connected', peer: 1);
      expect(peers, 2);
      expect(pulls, hasLength(2));
      expect(announcements, hasLength(announcementCount));
      expect(voice.lastJoinMs, isNull);
      expect(voice.recovering, isTrue);
      await event('connected', peer: 2);
      expect(voice.lastRecoveryMs, isNotNull);
      expect(voice.recovering, isFalse);

      // One participant leaves and another reconnects with a fresh SFU session.
      final updated = [
        for (var id = 2; id <= 7; id++)
          remote(id, session: id == 2 ? 'remote-session-2-new' : null),
      ];
      voice.updatePeers(updated);
      await voice.join();
      expect(closes, hasLength(1));
      expect(closes.single['sessionId'], 'session-2');
      expect(closes.single['mids'], ['1', '2']);
      expect(closes.single['force'], false);
      expect(
        nativeCalls
            .where((c) => c.method == 'rtpTransceiverSetDirection')
            .map((c) => c.arguments),
        [
          {
            'peerConnectionId': 'timing-2',
            'transceiverId': 'remote-1',
            'direction': 'inactive',
          },
          {
            'peerConnectionId': 'timing-2',
            'transceiverId': 'remote-2',
            'direction': 'inactive',
          },
        ],
      );
      expect(pulls, hasLength(3));
      expect(pulls.last['sessionId'], 'session-2');
      expect(pulls.last['tracks'], expectedTracks([updated.first]));
      voice.updatePeers(updated);
      await voice.join();
      expect(pulls, hasLength(3));
      expect(closes, hasLength(1));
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
