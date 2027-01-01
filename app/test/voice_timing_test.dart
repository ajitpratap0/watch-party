import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:watch_party/api/api_client.dart';
import 'package:watch_party/voice/voice_service.dart';
import 'package:watch_party/sync/protocol.dart';

/// Keeps headers available while the response body is deliberately pending.
class _BodyControlledClient extends http.BaseClient {
  _BodyControlledClient(this.inner, this.beforeBody);

  final http.Client inner;
  final Future<void> Function(String operation) beforeBody;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await inner.send(request);
    Stream<List<int>> body() async* {
      await beforeBody(request.url.pathSegments.last);
      yield* response.stream;
    }

    return http.StreamedResponse(
      body(),
      response.statusCode,
      headers: response.headers,
      request: request,
    );
  }

  @override
  void close() => inner.close();
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const native = MethodChannel('FlutterWebRTC.Method');
  const callChannel = MethodChannel('app.watchparty/voice_call');
  final messenger = binding.defaultBinaryMessenger;
  late CloudflareVoice voice;
  var peers = 0;
  Completer<void>? remoteDescription;
  String? stalledNativeMethod;
  Completer<void>? nativeStepRequested;
  Completer<void>? nativeStepResponse;
  Completer<void>? releaseTrackDisposal;
  Completer<void>? releaseStreamDisposal;
  Completer<void>? releasePeerDisposal;
  Completer<void>? localTrackResponse;
  Completer<void>? requestingLocalTracks;
  var tokenDelay = Duration.zero;
  var failIce = false;
  var supportsPublish = false;
  var publishStatus = 200;
  Object? retryAfterSeconds;
  String? quotaBody;
  var quotaError = "rate_limited";
  var omitPublishedSession = false;
  String? publishedSession;
  Object? publishTimingMs;
  Object? iceTimingMs;
  Object? publishRouteTimingMs;
  final requests = <String>[];
  final bodyResponses = <String, Completer<void>>{};
  final requestingBodies = <String, Completer<void>>{};
  Completer<void>? iceResponse;
  Completer<void>? requestingIce;
  var failPull = false;
  var localTrackError = false;
  var renegotiationError = false;
  final remoteReplies = <Map<String, dynamic>>[];
  void Function()? onRemoteReply;
  Completer<void>? pullResponse;
  Completer<void>? requestingPull;
  var assignedMid = '7';
  Completer<void>? transceiverResponse;
  var failTransceivers = false;
  var missingMicrophoneSender = false;
  Completer<void>? sessionResponse;
  Completer<void>? requestingSession;
  var failOffer = false;
  var completeGathering = true;
  String? gatheredCandidate;
  RoomSignal? roomSignal;
  var failSession = false;
  var sessionRequests = 0;
  final publishes = <Map<String, dynamic>>[];
  var denyMicrophone = false;
  var failTrackDisposal = false;
  var failStreamDisposal = false;
  var extraAudioTrack = false;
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

  http.Client controlledClient(
    Future<http.Response> Function(http.Request) handler,
  ) => _BodyControlledClient(MockClient(handler), (operation) async {
    requestingBodies[operation]?.complete();
    await bodyResponses[operation]?.future;
  });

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
    tokenDelay = Duration.zero;
    supportsPublish = false;
    quotaBody = null;
    retryAfterSeconds = null;
    quotaError = "rate_limited";
    publishStatus = 200;
    omitPublishedSession = false;
    publishedSession = null;
    publishTimingMs = null;
    iceTimingMs = null;
    publishRouteTimingMs = null;
    requests.clear();
    bodyResponses.clear();
    requestingBodies.clear();
    sessionResponse = null;
    requestingSession = null;
    failOffer = false;
    completeGathering = true;
    gatheredCandidate = null;
    roomSignal = null;
    failSession = false;
    sessionRequests = 0;
    peers = 0;
    remoteDescription = null;
    stalledNativeMethod = null;
    nativeStepRequested = null;
    nativeStepResponse = null;
    releaseTrackDisposal = null;
    releaseStreamDisposal = null;
    releasePeerDisposal = null;
    localTrackResponse = null;
    requestingLocalTracks = null;
    failIce = false;
    iceResponse = null;
    requestingIce = null;
    failPull = false;
    localTrackError = false;
    renegotiationError = false;
    remoteReplies.clear();
    onRemoteReply = null;
    pullResponse = null;
    requestingPull = null;
    assignedMid = '7';
    transceiverResponse = null;
    failTransceivers = false;
    missingMicrophoneSender = false;
    publishes.clear();
    denyMicrophone = false;
    failTrackDisposal = false;
    failStreamDisposal = false;
    extraAudioTrack = false;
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
      if (call.method == stalledNativeMethod &&
          call.arguments['peerConnectionId'] == 'timing-1') {
        nativeStepRequested!.complete();
        await nativeStepResponse!.future;
      }
      switch (call.method) {
        case 'createPeerConnection':
          peers++;
          messenger.setMockMethodCallHandler(
            MethodChannel('FlutterWebRTC/peerConnectionEventtiming-$peers'),
            (_) async => null,
          );
          return {'peerConnectionId': 'timing-$peers'};
        case 'peerConnectionDispose':
          await releasePeerDisposal?.future;
          return null;
        case 'trackDispose':
          await releaseTrackDisposal?.future;
          if (failTrackDisposal) {
            throw PlatformException(code: 'private_track_error');
          }
          return null;
        case 'streamDispose':
          await releaseStreamDisposal?.future;
          if (failStreamDisposal) {
            throw PlatformException(code: 'private_stream_error');
          }
          return null;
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
              if (extraAudioTrack) {...track, 'id': 'extra-$peers'},
            ],
            'videoTracks': <Object>[],
          };
        case 'setLocalDescription':
          if (gatheredCandidate case final candidate?) {
            await messenger.handlePlatformMessage(
              'FlutterWebRTC/peerConnectionEventtiming-$peers',
              const StandardMethodCodec().encodeSuccessEnvelope({
                'event': 'onCandidate',
                'candidate': {
                  'candidate': candidate,
                  'sdpMid': '0',
                  'sdpMLineIndex': 0,
                },
              }),
              (_) {},
            );
          }
          if (!completeGathering) return null;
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
          await transceiverResponse?.future;
          if (failTransceivers) {
            throw PlatformException(code: 'transceivers_failed');
          }
          return {
            'transceivers': [
              for (final mid
                  in remoteMids[publishedSession ?? 'session-$peers']?.values ??
                      <String>[])
                {
                  ...transceiver('other', mid),
                  'transceiverId': 'remote-$mid',
                  'direction': 'recvonly',
                },
              transceiver(
                missingMicrophoneSender ? 'other' : 'sender',
                assignedMid,
              ),
            ],
          };
        case 'createOffer':
          if (failOffer) throw PlatformException(code: 'offer_failed');
          return {'type': 'offer', 'sdp': 'test-offer'};
        case 'createAnswer':
          return {'type': 'answer', 'sdp': 'test-answer'};
        case 'setRemoteDescription':
          await remoteDescription?.future;
          return null;
        default:
          return null;
      }
    });
    voice = CloudflareVoice(
      api: ApiClient(
        token: () async {
          if (tokenDelay != Duration.zero) {
            await Future<void>.delayed(tokenDelay);
          }
          return 'test-token';
        },
        base: Uri.parse('http://test'),
        httpClient: controlledClient((request) async {
          requests.add(request.url.path.split('/').last);
          if (request.url.path.endsWith('/ice')) {
            requestingIce?.complete();
            await iceResponse?.future;
            return http.Response(
              jsonEncode({
                'iceServers': [],
                'iceTimingMs': ?iceTimingMs,
                if (supportsPublish) 'supportsPublish': true,
              }),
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
          if (request.url.path.endsWith('/close')) {
            closes.add(body);
            if (stalledNativeMethod == 'close') {
              nativeStepRequested!.complete();
              await nativeStepResponse!.future;
            }
          }
          if (request.url.path.endsWith('/publish')) {
            publishes.add(body);
            requestingSession?.complete();
            await sessionResponse?.future;
            if (publishStatus == 429 && quotaBody != null) {
              return http.Response(quotaBody!, 429);
            }
            return http.Response(
              jsonEncode({
                if (!omitPublishedSession)
                  'sessionId': publishedSession ?? 'session-$peers',
                'sessionDescription': {'type': 'answer', 'sdp': 'test-answer'},
                if (localTrackError) 'errorCode': 'track_failed',
                'publishTimingMs': ?publishTimingMs,
                'publishRouteTimingMs': ?publishRouteTimingMs,
                if (publishStatus == 429) 'error': quotaError,
                'retryAfterSeconds': ?retryAfterSeconds,
              }),
              publishStatus,
            );
          }
          if (request.url.path.endsWith('/renegotiate') && renegotiationError) {
            return http.Response('{"errorCode":"upstream_failed"}', 200);
          }
          final tracks = body['tracks'] as List?;
          if (tracks != null && tracks.first['location'] == 'local') {
            requestingLocalTracks?.complete();
            await localTrackResponse?.future;
            publishes.add(body);
            if (localTrackError) {
              return http.Response(
                jsonEncode({
                  'sessionDescription': {
                    'type': 'answer',
                    'sdp': 'test-answer',
                  },
                  'tracks': [
                    {
                      'location': 'local',
                      'mid': assignedMid,
                      'trackName': 'mic',
                      'errorCode': 'track_failed',
                    },
                  ],
                }),
                200,
              );
            }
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
            if (remoteReplies.isNotEmpty) {
              final reply = remoteReplies.removeAt(0);
              onRemoteReply?.call();
              return http.Response(jsonEncode(reply), 200);
            }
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
            if (session == (publishedSession ?? 'session-2') &&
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
      roomSignal: (op, body) => roomSignal?.call(op, body),
    );
  });
  tearDown(() async {
    await voice.dispose();
    messenger.setMockMethodCallHandler(callChannel, null);
    messenger.setMockMethodCallHandler(native, null);
    for (var i = 1; i <= peers; i++) {
      messenger.setMockMethodCallHandler(
        MethodChannel('FlutterWebRTC/peerConnectionEventtiming-$i'),
        null,
      );
    }
  });

  test(
    'capability publishes after permission with two requests and resolved MID',
    () async {
      supportsPublish = true;
      await voice.setMuted(true);
      await voice.join();
      await event('connected');
      expect(requests, ['ice', 'publish']);
      expect(sessionRequests, 0);
      expect(publishes.single.containsKey('sessionId'), isFalse);
      expect((publishes.single['tracks'] as List).single['mid'], '7');
      expect(announcements.single, containsPair('sessionId', 'session-1'));
      expect(announcements.single, containsPair('muted', true));
      expect(voice.lastJoinMs, isNotNull);
    },
  );

  for (final (type, enough) in [
    ('srflx', true),
    ('relay', true),
    ('host', false),
  ]) {
    test('a $type address is enough to send the offer: $enough', () async {
      supportsPublish = true;
      completeGathering = false;
      gatheredCandidate =
          'candidate:1 1 udp 1 203.0.113.5 5000 typ $type generation 0';
      await voice.join();
      await event('connected');
      expect(voice.lastJoinTimings!.iceGatheringTimedOut, !enough);
    });
  }

  test('prepared settings leave one request after the tap', () async {
    supportsPublish = true;
    await voice.prepare();
    await voice.prepare();
    expect(requests, ['ice']);
    expect(nativeCalls, isEmpty);
    await voice.join();
    expect(requests, ['ice', 'publish']);
    // A failed attempt asks for fresh settings next time.
    await voice.leave();
    publishStatus = 503;
    await expectLater(voice.join(), throwsA(isA<ApiException>()));
    publishStatus = 200;
    requests.clear();
    await voice.join();
    expect(requests, ['ice', 'publish']);
  });

  test('a failed preparation is asked for again on joining', () async {
    supportsPublish = true;
    failIce = true;
    await voice.prepare();
    failIce = false;
    await voice.join();
    expect(requests, ['ice', 'ice', 'publish']);
    expect(voice.status.value, VoiceStatus.live);
  });

  test('signalling uses the room socket and no HTTP', () async {
    final calls = <String>[];
    roomSignal = (op, body) async {
      calls.add(op);
      return op == 'ice'
          ? {'iceServers': <Object>[], 'supportsPublish': true}
          : {
              'sessionId': 'over-socket',
              'sessionDescription': {'type': 'answer', 'sdp': 'test-answer'},
            };
    };
    await voice.join();
    expect(calls, ['ice', 'publish']);
    expect(requests, isEmpty);
    expect(announcements.single, containsPair('sessionId', 'over-socket'));
  });

  test('a socket lost while publishing falls back to HTTP', () async {
    supportsPublish = true;
    roomSignal = (op, body) =>
        op == 'publish' ? Future.error(const VoiceSocketLost()) : null;
    await voice.join();
    expect(requests, ['ice', 'publish']);
    expect(voice.status.value, VoiceStatus.live);
  });

  test('a socket lost after leaving does not publish again', () async {
    supportsPublish = true;
    final asked = Completer<void>();
    final answer = Completer<Map<String, dynamic>>();
    roomSignal = (op, body) {
      if (op != 'publish') return null;
      asked.complete();
      return answer.future;
    };
    final joining = voice.join();
    await asked.future;
    final leaving = voice.leave();
    answer.completeError(const VoiceSocketLost());
    await expectLater(joining, throwsA(isA<VoiceSocketLost>()));
    await leaving;
    expect(requests, ['ice']);
    expect(voice.status.value, VoiceStatus.off);
  });

  for (final completes in [true, false]) {
    test(
      'records gathering outcome and native answer time, complete=$completes',
      () async {
        supportsPublish = true;
        completeGathering = completes;
        await voice.join();
        await event('connected');
        final timings = voice.lastJoinTimings!;
        expect(timings.iceGatheringTimedOut, !completes);
        expect(timings.iceGatheringWaitMs, isNonNegative);
        expect(timings.iceGatheringWaitMs!, lessThanOrEqualTo(timings.offerMs));
        expect(timings.answerApplicationMs, isNonNegative);
        expect(
          timings.answerApplicationMs!,
          lessThanOrEqualTo(timings.publishMs),
        );
        expect(timings.totalMs, voice.lastJoinMs);
        await voice.leave();
        completeGathering = true;
        await voice.join();
        await event('connected');
        expect(voice.lastJoinTimings!.iceGatheringTimedOut, isFalse);
      },
    );
  }

  for (final combined in [false, true]) {
    test(
      'join timings sum to measured connection combined=$combined',
      () async {
        supportsPublish = combined;
        await voice.join();
        expect(voice.lastJoinTimings, isNull);
        await event('connected');
        final timings = voice.lastJoinTimings!;
        expect(timings.combined, combined);
        expect(timings.totalMs, voice.lastJoinMs);
        expect(
          [
            timings.setupMs,
            timings.captureMs,
            timings.offerMs,
            timings.publishMs,
            timings.transportMs,
          ].every((n) => n >= 0),
          isTrue,
        );
        await event('connected');
        expect(voice.lastJoinTimings, same(timings));
        await voice.leave();
        failIce = true;
        await expectLater(voice.join(), throwsA(isA<ApiException>()));
        expect(voice.lastJoinTimings, isNull);
        expect(voice.lastJoinMs, isNull);
      },
    );
  }

  test('old Worker keeps session and tracks requests', () async {
    await voice.join();
    expect(requests, ['ice', 'session', 'tracks']);
  });

  test(
    'parallel setup and included Worker phases preserve connection total',
    () async {
      supportsPublish = true;
      publishTimingMs = {'quota': 2, 'session': 4, 'ownership': 1, 'tracks': 5};
      iceResponse = Completer<void>();
      requestingIce = Completer<void>();
      final joining = voice.join();
      await requestingIce!.future;
      final waiting = Stopwatch()..start();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final heldMs = waiting.elapsedMilliseconds;
      iceResponse!.complete();
      await joining;
      await event('connected');
      final timings = voice.lastJoinTimings!;
      expect(timings.audioRoutingMs, inInclusiveRange(0, timings.setupMs));
      expect(timings.iceRequestMs, inInclusiveRange(0, timings.setupMs));
      expect(timings.iceRequestMs, greaterThanOrEqualTo(heldMs));
      expect(timings.audioRoutingMs, lessThan(timings.iceRequestMs!));
      expect(timings.workerPublish?.quotaMs, 2);
      expect(timings.workerPublish?.sessionMs, 4);
      expect(timings.workerPublish?.ownershipMs, 1);
      expect(timings.workerPublish?.tracksMs, 5);
      expect(timings.totalMs, voice.lastJoinMs);
    },
  );

  test(
    'Worker timing accepts integer bounds and ignores unrecognized fields',
    () {
      final parsed = VoicePublishTimings.fromJson({
        'quota': 0,
        'session': 60000,
        'ownership': 0,
        'tracks': 1,
        'private': 'not part of diagnostics',
      });
      expect(parsed?.quotaMs, 0);
      expect(parsed?.sessionMs, 60000);
      expect(parsed?.ownershipMs, 0);
      expect(parsed?.tracksMs, 1);
    },
  );

  for (final invalid in [
    null,
    'private-data',
    [],
    {},
    {'quota': -1, 'session': 4, 'ownership': 1, 'tracks': 5},
    {'quota': 1.0, 'session': 4, 'ownership': 1, 'tracks': 5},
    {'quota': true, 'session': 4, 'ownership': 1, 'tracks': 5},
    {'quota': 60001, 'session': 4, 'ownership': 1, 'tracks': 5},
    {'quota': 1, 'session': 4, 'ownership': 1},
  ]) {
    test('invalid optional Worker timing is ignored: $invalid', () async {
      supportsPublish = true;
      publishTimingMs = invalid;
      await voice.join();
      await event('connected');
      expect(voice.status.value, VoiceStatus.live);
      expect(voice.lastJoinTimings!.workerPublish, isNull);
      expect(voice.lastJoinTimings!.totalMs, voice.lastJoinMs);
    });
  }

  test('request headers and bodies are measured within join stages', () async {
    supportsPublish = true;
    requestingIce = Completer<void>();
    iceResponse = Completer<void>();
    requestingSession = Completer<void>();
    sessionResponse = Completer<void>();
    for (final operation in ['ice', 'publish']) {
      requestingBodies[operation] = Completer<void>();
      bodyResponses[operation] = Completer<void>();
    }
    final joining = voice.join();
    Future<int> holdThenRelease(Completer<void> response) async {
      final waiting = Stopwatch()..start();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final held = waiting.elapsedMilliseconds;
      response.complete();
      return held;
    }

    await requestingIce!.future;
    final iceHeadersHeld = await holdThenRelease(iceResponse!);
    await requestingBodies['ice']!.future;
    expect(voice.lastJoinTimings, isNull);
    final iceBodyHeld = await holdThenRelease(bodyResponses['ice']!);
    await requestingSession!.future;
    final publishHeadersHeld = await holdThenRelease(sessionResponse!);
    await requestingBodies['publish']!.future;
    expect(voice.lastJoinTimings, isNull);
    final publishBodyHeld = await holdThenRelease(bodyResponses['publish']!);
    await joining;
    expect(voice.lastJoinTimings, isNull);
    await event('connected');
    final timing = voice.lastJoinTimings!;
    expect(timing.iceHeadersMs, greaterThanOrEqualTo(iceHeadersHeld));
    expect(timing.iceBodyMs, greaterThanOrEqualTo(iceBodyHeld));
    expect(timing.publishHeadersMs, greaterThanOrEqualTo(publishHeadersHeld));
    expect(timing.publishBodyMs, greaterThanOrEqualTo(publishBodyHeld));
    expect(
      timing.iceHeadersMs! + timing.iceBodyMs!,
      lessThanOrEqualTo(timing.iceRequestMs!),
    );
    expect(
      timing.publishHeadersMs! + timing.publishBodyMs!,
      lessThanOrEqualTo(timing.publishMs),
    );
    expect(timing.totalMs, voice.lastJoinMs);

    await voice.leave();
    bodyResponses.clear();
    requestingBodies.clear();
    requestingIce = null;
    iceResponse = null;
    requestingSession = null;
    sessionResponse = null;
    supportsPublish = false;
    await voice.join();
    await event('connected');
    final legacy = voice.lastJoinTimings!;
    expect(legacy.iceHeadersMs, isNonNegative);
    expect(legacy.iceBodyMs, isNonNegative);
    expect(legacy.publishHeadersMs, isNull);
    expect(legacy.publishBodyMs, isNull);
    expect(legacy.totalMs, voice.lastJoinMs);
  });

  for (final operation in ['ice', 'publish']) {
    test('cancel during $operation body discards late timings', () async {
      supportsPublish = true;
      requestingBodies[operation] = Completer<void>();
      bodyResponses[operation] = Completer<void>();
      final joining = voice.join();
      await requestingBodies[operation]!.future;
      final leaving = voice.leave();
      bodyResponses[operation]!.complete();
      await joining;
      await leaving;
      await event('connected');
      expect(voice.status.value, VoiceStatus.off);
      expect(voice.lastJoinTimings, isNull);
      expect(voice.lastJoinMs, isNull);
      expect(
        nativeCalls.where((c) => c.method == 'setRemoteDescription'),
        isEmpty,
      );

      bodyResponses.clear();
      requestingBodies.clear();
      supportsPublish = false;
      await voice.join();
      await event('connected');
      expect(voice.lastJoinTimings!.iceHeadersMs, isNonNegative);
      expect(voice.lastJoinTimings!.iceBodyMs, isNonNegative);
      expect(voice.lastJoinTimings!.publishHeadersMs, isNull);
      expect(voice.lastJoinTimings!.publishBodyMs, isNull);
    });
  }

  test('token lookup durations belong to the completed attempt', () async {
    supportsPublish = true;
    tokenDelay = const Duration(milliseconds: 35);
    await voice.join();
    expect(voice.lastJoinTimings, isNull);
    await event('connected');
    final timing = voice.lastJoinTimings!;
    expect(timing.iceTokenMs, greaterThanOrEqualTo(30));
    expect(timing.publishTokenMs, greaterThanOrEqualTo(30));
    expect(timing.iceTokenMs!, lessThanOrEqualTo(timing.setupMs));
    expect(timing.publishTokenMs!, lessThanOrEqualTo(timing.publishMs));
    expect(timing.totalMs, voice.lastJoinMs);
    await voice.leave();
    tokenDelay = Duration.zero;
    supportsPublish = false;
    await voice.join();
    await event('connected');
    expect(voice.lastJoinTimings!.publishTokenMs, isNull);
    expect(voice.lastJoinTimings!.iceTokenMs, isNonNegative);
  });

  test(
    'publish route timing is attached only to its completed connection',
    () async {
      publishRouteTimingMs = {
        'authMs': 0,
        'lookupMs': 60000,
        'roomMs': 4,
        'private': 'excluded',
      };
      supportsPublish = true;
      await voice.join();
      expect(voice.lastJoinTimings, isNull);
      await event('connected');
      final timing = voice.lastJoinTimings!;
      expect(timing.workerPublishRoute?.authMs, 0);
      expect(timing.workerPublishRoute?.lookupMs, 60000);
      expect(timing.workerPublishRoute?.roomMs, 4);
      expect(timing.totalMs, voice.lastJoinMs);
      await voice.leave();
      supportsPublish = false;
      await voice.join();
      await event('connected');
      expect(voice.lastJoinTimings!.combined, isFalse);
      expect(voice.lastJoinTimings!.workerPublishRoute, isNull);
    },
  );

  for (final invalid in [
    null,
    'private',
    [],
    {},
    {'authMs': 0, 'lookupMs': 1},
    {'authMs': -1, 'lookupMs': 1, 'roomMs': 2},
    {'authMs': 1.0, 'lookupMs': 1, 'roomMs': 2},
    {'authMs': true, 'lookupMs': 1, 'roomMs': 2},
    {'authMs': 0, 'lookupMs': 60001, 'roomMs': 2},
  ]) {
    test(
      'invalid publish route timing does not prevent joining: $invalid',
      () async {
        publishRouteTimingMs = invalid;
        supportsPublish = true;
        await voice.join();
        await event('connected');
        expect(voice.status.value, VoiceStatus.live);
        expect(voice.lastJoinTimings!.workerPublishRoute, isNull);
        expect(voice.lastJoinTimings!.totalMs, voice.lastJoinMs);
      },
    );
  }

  test('ICE timing is attached only to its completed connection', () async {
    iceTimingMs = {
      'authMs': 0,
      'lookupMs': 60000,
      'roomMs': 4,
      'private': 'excluded',
    };
    await voice.join();
    expect(voice.lastJoinTimings, isNull);
    await event('connected');
    final timing = voice.lastJoinTimings!;
    expect(timing.workerIce?.authMs, 0);
    expect(timing.workerIce?.lookupMs, 60000);
    expect(timing.workerIce?.roomMs, 4);
    expect(timing.totalMs, voice.lastJoinMs);
    await voice.leave();
    iceTimingMs = null;
    await voice.join();
    await event('connected');
    expect(voice.lastJoinTimings!.workerIce, isNull);
  });

  for (final invalid in [
    null,
    'private',
    [],
    {},
    {'authMs': 0, 'lookupMs': 1},
    {'authMs': -1, 'lookupMs': 1, 'roomMs': 2},
    {'authMs': 1.0, 'lookupMs': 1, 'roomMs': 2},
    {'authMs': true, 'lookupMs': 1, 'roomMs': 2},
    {'authMs': 0, 'lookupMs': 60001, 'roomMs': 2},
  ]) {
    test('invalid ICE timing does not prevent joining: $invalid', () async {
      iceTimingMs = invalid;
      await voice.join();
      await event('connected');
      expect(voice.status.value, VoiceStatus.live);
      expect(voice.lastJoinTimings!.workerIce, isNull);
      expect(voice.lastJoinTimings!.totalMs, voice.lastJoinMs);
    });
  }

  test('capability permission denial allocates no session', () async {
    supportsPublish = true;
    denyMicrophone = true;
    await expectLater(voice.join(), throwsA(contains('getUserMedia')));
    expect(requests, ['ice']);
    expect(sessionRequests, 0);
    expect(announcements, isEmpty);
  });

  test('capable Worker does not allocate when the local offer fails', () async {
    supportsPublish = true;
    failOffer = true;
    await expectLater(voice.join(), throwsA(anything));
    expect(requests, ['ice']);
    expect(sessionRequests, 0);
    expect(nativeCalls.where((c) => c.method == 'trackDispose').length, 1);
    expect(announcements, isEmpty);
  });

  test(
    'leaving during microphone acquisition avoids publish allocation',
    () async {
      supportsPublish = true;
      requestingMicrophone = Completer<void>();
      releaseMicrophone = Completer<void>();
      final joining = voice.join();
      await requestingMicrophone!.future;
      final leaving = voice.leave();
      releaseMicrophone!.complete();
      await joining;
      await leaving;
      expect(requests, ['ice']);
      expect(voice.status.value, VoiceStatus.off);
      expect(announcements.where((a) => a.containsKey('sessionId')), isEmpty);
    },
  );

  for (final value in [1, 61, 3600, 0, -1, 3601, 1.5, '60', null]) {
    test('quota retry estimate validates $value', () async {
      supportsPublish = true;
      publishStatus = 429;
      retryAfterSeconds = value;
      quotaError = 'rate_limited';
      final before = DateTime.now();
      await expectLater(voice.join(), throwsA(isA<ApiException>()));
      final valid = value is int && value >= 1 && value <= 3600;
      if (valid) {
        expect(voice.hourlyRetryAt, isNotNull);
        expect(
          voice.hourlyRetryAt!.isBefore(before.add(Duration(seconds: value))),
          isFalse,
        );
        expect(
          voice.hourlyRetryAt!.isAfter(
            DateTime.now().add(Duration(seconds: value)),
          ),
          isFalse,
        );
      } else {
        expect(voice.hourlyRetryAt, isNull);
      }
      await voice.leave();
      expect(voice.hourlyRetryAt, isNull);
    });
  }

  for (final body in [
    'invalid JSON',
    '[]',
    'null',
    '{"error":"rate_limited","retryAfterSeconds":true}',
  ]) {
    test('invalid quota metadata retains generic warning: $body', () async {
      supportsPublish = true;
      publishStatus = 429;
      quotaBody = body;
      await expectLater(voice.join(), throwsA(isA<ApiException>()));
      expect(voice.hourlyLimitReached, isTrue);
      expect(voice.hourlyRetryAt, isNull);
    });
  }

  test('successful retry clears a valid quota estimate', () async {
    supportsPublish = true;
    publishStatus = 429;
    retryAfterSeconds = 60;
    quotaError = 'rate_limited';
    await expectLater(voice.join(), throwsA(isA<ApiException>()));
    expect(voice.hourlyRetryAt, isNotNull);
    publishStatus = 200;
    await voice.join();
    expect(voice.hourlyRetryAt, isNull);
    expect(voice.hourlyLimitReached, isFalse);
  });

  test('unrelated quota response supplies no retry estimate', () async {
    supportsPublish = true;
    publishStatus = 429;
    retryAfterSeconds = 60;
    quotaError = 'different_error';
    await expectLater(voice.join(), throwsA(isA<ApiException>()));
    expect(voice.hourlyRetryAt, isNull);
  });

  for (final status in [429, 503]) {
    test(
      'publish $status fails without duplicate allocation and can retry',
      () async {
        supportsPublish = true;
        publishStatus = status;
        await expectLater(voice.join(), throwsA(isA<ApiException>()));
        expect(requests, ['ice', 'publish']);
        expect(voice.status.value, VoiceStatus.failed);
        expect(voice.hourlyLimitReached, status == 429);
        expect(announcements, isEmpty);
        expect(nativeCalls.where((c) => c.method == 'trackDispose').length, 1);
        publishStatus = 200;
        await voice.join();
        expect(voice.hourlyLimitReached, isFalse);
        expect(requests, ['ice', 'publish', 'ice', 'publish']);
        expect(voice.status.value, VoiceStatus.live);
      },
    );
  }

  test(
    'cancel while publishing ignores late session and releases microphone',
    () async {
      supportsPublish = true;
      sessionResponse = Completer<void>();
      requestingSession = Completer<void>();
      final joining = voice.join();
      await requestingSession!.future;
      final leaving = voice.leave();
      try {
        await pumpEventQueue();
        expect(
          nativeCalls.where((c) => c.method == 'trackDispose'),
          hasLength(1),
          reason: 'Cancelling must stop capture before the server replies',
        );
        expect(
          nativeCalls.where((c) => c.method == 'streamDispose'),
          hasLength(1),
        );
      } finally {
        sessionResponse!.complete();
        await joining;
        await leaving;
      }
      expect(requests, ['ice', 'publish']);
      expect(voice.status.value, VoiceStatus.off);
      expect(
        nativeCalls.where((c) => c.method == 'setRemoteDescription'),
        isEmpty,
      );
      expect(announcements.where((a) => a.containsKey('sessionId')), isEmpty);
      expect(nativeCalls.where((c) => c.method == 'trackDispose').length, 1);
    },
  );

  group('Android call mode', () {
    /// The steps whose order decides which mode is left behind.
    List<String> steps() => [
      for (final c in nativeCalls)
        if (c.method == 'callMode')
          'callMode ${c.arguments}'
        else if (const {
          'getUserMedia',
          'peerConnectionDispose',
        }.contains(c.method))
          c.method,
    ];
    const call = [
      'getUserMedia',
      'callMode true',
      'peerConnectionDispose',
      'callMode false',
    ];
    setUp(() {
      messenger.setMockMethodCallHandler(callChannel, (c) async {
        nativeCalls.add(c);
        return null;
      });
    });

    test('starts after capture and ends after disposal', () async {
      await voice.join();
      await event('connected');
      expect(steps(), call.take(2));
      await voice.leave();
      expect(steps(), call);
    });

    test('ends and starts again around a reconnect', () async {
      await voice.join();
      await event('connected');
      await event('failed');
      await pumpEventQueue();
      expect(steps(), [...call, ...call.take(2)]);
    });

    test('ends when publishing fails', () async {
      supportsPublish = true;
      publishStatus = 503;
      await expectLater(voice.join(), throwsA(isA<ApiException>()));
      expect(steps(), call);
    });

    test('never starts without the microphone', () async {
      denyMicrophone = true;
      await expectLater(voice.join(), throwsA(anything));
      expect(steps(), ['getUserMedia', 'peerConnectionDispose']);
    });

    test('leaving an older room keeps it for the newer call', () async {
      final next = CloudflareVoice(
        api: voice.api,
        code: 'NEXT',
        announce: (_) {},
      );
      await voice.join();
      await next.join();
      nativeCalls.clear();
      await voice.leave();
      expect(steps(), ['peerConnectionDispose']);
      await next.leave();
      expect(steps().last, 'callMode false');
      await next.dispose();
    });

    test('voice still joins when Android refuses it', () async {
      messenger.setMockMethodCallHandler(
        callChannel,
        (_) async => throw PlatformException(code: 'error'),
      );
      await voice.join();
      expect(voice.status.value, VoiceStatus.live);
    });
  });

  // Android gives its audio routing back when the last peer is disposed. Doing
  // that after the next peer exists, or its capture began, would mute the call.
  for (final reconnect in [false, true]) {
    test(
      'the next call waits for peer disposal, reconnect=$reconnect',
      () async {
        final disposal = releasePeerDisposal = Completer<void>();
        Iterable<String> peerCalls() => nativeCalls
            .where(
              (c) => const {
                'createPeerConnection',
                'getUserMedia',
                'peerConnectionClose',
                'peerConnectionDispose',
              }.contains(c.method),
            )
            .map((c) => c.method);
        await voice.join();
        await event('connected');
        nativeCalls.clear();
        final pending = <Future<void>>[];
        if (reconnect) {
          await event('failed');
        } else {
          pending
            ..add(voice.leave())
            ..add(voice.join());
        }
        await pumpEventQueue();
        expect(peerCalls(), ['peerConnectionClose', 'peerConnectionDispose']);
        disposal.complete();
        await Future.wait(pending);
        await pumpEventQueue();
        expect(peerCalls(), [
          'peerConnectionClose',
          'peerConnectionDispose',
          'createPeerConnection',
          'getUserMedia',
        ]);
        expect(voice.status.value, VoiceStatus.live);
      },
    );
  }

  test(
    'joining leaves the choice of headphones or speaker to Android',
    () async {
      await voice.join();
      await event('connected');
      expect(
        nativeCalls.map((c) => c.method.toLowerCase()),
        everyElement(
          isNot(anyOf(contains('speaker'), contains('audiooutput'))),
        ),
      );
    },
  );

  test(
    'a quick rejoin waits for microphone release after cancellation',
    () async {
      supportsPublish = true;
      final publishing = requestingSession = Completer<void>();
      final response = sessionResponse = Completer<void>();
      final disposal = releaseTrackDisposal = Completer<void>();
      final streamDisposal = releaseStreamDisposal = Completer<void>();
      final first = voice.join();
      await publishing.future;
      requestingSession = null;
      final leaving = voice.leave();
      final retry = voice.join();
      try {
        await pumpEventQueue();
        expect(
          nativeCalls.where((c) => c.method == 'trackDispose'),
          hasLength(1),
        );
        response.complete();
        await pumpEventQueue();
        expect(peers, 1);
        disposal.complete();
        await pumpEventQueue();
        expect(
          nativeCalls.where((c) => c.method == 'streamDispose'),
          hasLength(1),
        );
        expect(
          nativeCalls.where((c) => c.method == 'getUserMedia'),
          hasLength(1),
        );
        expect(peers, 1);
        expect(requests, ['ice', 'publish']);
        expect(announcements.where((m) => m.containsKey('sessionId')), isEmpty);
      } finally {
        if (!response.isCompleted) response.complete();
        if (!disposal.isCompleted) disposal.complete();
        streamDisposal.complete();
        await Future.wait([first, leaving, retry]);
      }
      expect(voice.status.value, VoiceStatus.live);
      expect(peers, 2);
      expect(announcements.last, containsPair('sessionId', 'session-2'));
      expect(
        nativeCalls.where((c) => c.method == 'streamDispose'),
        hasLength(1),
      );
    },
  );

  test(
    'cancelled legacy track publish discards its remote description',
    () async {
      localTrackResponse = Completer<void>();
      requestingLocalTracks = Completer<void>();
      final joining = voice.join();
      await requestingLocalTracks!.future;
      final leaving = voice.leave();
      try {
        await pumpEventQueue();
        expect(
          nativeCalls.where((c) => c.method == 'trackDispose'),
          hasLength(1),
        );
      } finally {
        localTrackResponse!.complete();
        await joining;
        await leaving;
      }
      expect(requests, ['ice', 'session', 'tracks']);
      expect(voice.status.value, VoiceStatus.off);
      expect(
        nativeCalls.where((c) => c.method == 'setRemoteDescription'),
        isEmpty,
      );
      expect(nativeCalls.where((c) => c.method == 'trackDispose').length, 1);
      expect(announcements.where((a) => a.containsKey('sessionId')), isEmpty);
    },
  );

  for (final invalidId in ['bad session', '../session', '', 'x' * 257]) {
    test('publish rejects invalid session id ${invalidId.length}', () async {
      supportsPublish = true;
      publishedSession = invalidId;
      await expectLater(voice.join(), throwsStateError);
      expect(voice.status.value, VoiceStatus.failed);
      expect(announcements, isEmpty);
      expect(
        nativeCalls.where((c) => c.method == 'setRemoteDescription'),
        isEmpty,
      );
    });
  }

  for (final missingSession in [false, true]) {
    test(
      'invalid publish response fails safely missingSession=$missingSession',
      () async {
        supportsPublish = true;
        omitPublishedSession = missingSession;
        localTrackError = !missingSession;
        await expectLater(voice.join(), throwsStateError);
        expect(requests, ['ice', 'publish']);
        expect(voice.status.value, VoiceStatus.failed);
        expect(announcements, isEmpty);
      },
    );
  }

  VoicePeer remote(String id) => VoicePeer(
    conn: id,
    userId: id,
    sessionId: '$id-session',
    track: 'mic',
    muted: false,
  );
  Map<String, dynamic> remoteTrack(String id) => {
    'sessionId': '$id-session',
    'trackName': 'mic',
    'mid': id == 'friend' ? '1' : '2',
  };

  for (final fail in [false, true]) {
    test(
      'leaving during delayed ICE prevents capture and allocation fail=$fail',
      () async {
        iceResponse = Completer<void>();
        requestingIce = Completer<void>();
        failIce = fail;
        final joining = voice.join();
        // Observe an expected failure before releasing the delayed response.
        final observed = fail
            ? expectLater(joining, throwsA(isA<ApiException>()))
            : joining;
        await requestingIce!.future;
        expect(nativeCalls.where((c) => c.method == 'getUserMedia'), isEmpty);
        expect(sessionRequests, 0);
        final leaving = voice.leave();
        iceResponse!.complete();
        await observed;
        await leaving;
        expect(voice.status.value, VoiceStatus.off);
        expect(nativeCalls.where((c) => c.method == 'getUserMedia'), isEmpty);
        expect(sessionRequests, 0);
      },
    );
  }

  test('HTTP 200 local track error cannot announce microphone', () async {
    localTrackError = true;
    await expectLater(voice.join(), throwsStateError);
    expect(voice.status.value, VoiceStatus.failed);
    expect(announcements, isEmpty);
    expect(nativeCalls.where((c) => c.method == 'trackDispose').length, 1);
  });

  for (final missingMid in [false, true]) {
    test(
      'HTTP 200 repeated remote error fails safely missingMid=$missingMid',
      () async {
        await voice.join();
        final failure = {
          'tracks': [
            {
              'sessionId': 'friend-session',
              'trackName': 'mic',
              if (!missingMid) 'errorCode': 'track_failed',
            },
          ],
        };
        remoteReplies.addAll([failure, failure]);
        voice.updatePeers([remote('friend')]);
        await pumpEventQueue(times: 200);
        expect(pulls.length, 2);
        expect(voice.status.value, VoiceStatus.failed);
        expect(announcements.last, {'t': 'voice', 'leave': true});
        expect(nativeCalls.where((c) => c.method == 'trackDispose').length, 1);
      },
    );
  }

  test(
    'HTTP 200 transient remote error retries without a roster event',
    () async {
      await voice.join();
      remoteReplies.addAll([
        {
          'tracks': [
            {
              'sessionId': 'friend-session',
              'trackName': 'mic',
              'errorCode': 'track_failed',
            },
          ],
        },
        {
          'tracks': [remoteTrack('friend')],
        },
      ]);
      voice.updatePeers([remote('friend')]);
      await pumpEventQueue(times: 200);
      expect(pulls.length, 2);
      expect(voice.status.value, VoiceStatus.live);
      expect(nativeCalls.where((c) => c.method == 'trackDispose'), isEmpty);
    },
  );

  test('HTTP 200 partial success retries only missing remote audio', () async {
    await voice.join();
    remoteReplies.addAll([
      {
        'tracks': [
          remoteTrack('friend'),
          {
            'sessionId': 'other-session',
            'trackName': 'mic',
            'errorCode': 'track_failed',
          },
        ],
      },
      {
        'tracks': [remoteTrack('other')],
      },
    ]);
    voice.updatePeers([remote('friend'), remote('other')]);
    await pumpEventQueue(times: 200);
    expect(pulls.length, 2);
    expect((pulls.last['tracks'] as List).single['sessionId'], 'other-session');
    expect(voice.status.value, VoiceStatus.live);
    expect(nativeCalls.where((c) => c.method == 'trackDispose'), isEmpty);
  });

  test('unavailable peer cannot end working audio after the retry', () async {
    await voice.join();
    final friend = remote('friend');
    voice.updatePeers([friend]);
    await pumpEventQueue(times: 100);
    final failure = {
      'tracks': [
        {...remoteTrack('other'), 'errorCode': 'track_failed'},
      ],
    };
    remoteReplies.addAll([failure, failure]);
    voice.updatePeers([friend, remote('other')]);
    await pumpEventQueue(times: 200);
    expect(pulls.length, 3);
    for (final retry in pulls.skip(1)) {
      expect((retry['tracks'] as List).single['sessionId'], 'other-session');
    }
    expect(voice.status.value, VoiceStatus.live);
    expect(nativeCalls.where((c) => c.method == 'trackDispose'), isEmpty);
  });

  test(
    'HTTP 200 error for departed peer does not retry or end the call',
    () async {
      await voice.join();
      remoteReplies.add({
        'tracks': [
          {
            'sessionId': 'friend-session',
            'trackName': 'mic',
            'errorCode': 'track_failed',
          },
        ],
      });
      onRemoteReply = () => voice.updatePeers(const []);
      voice.updatePeers([remote('friend')]);
      await pumpEventQueue(times: 200);
      expect(pulls.length, 1);
      expect(voice.status.value, VoiceStatus.live);
      expect(nativeCalls.where((c) => c.method == 'trackDispose'), isEmpty);
    },
  );

  test('HTTP 200 renegotiation error releases the microphone', () async {
    await voice.join();
    renegotiationError = true;
    remoteReplies.add({
      'tracks': [remoteTrack('friend')],
      'requiresImmediateRenegotiation': true,
      'sessionDescription': {'type': 'offer', 'sdp': 'remote-offer'},
    });
    voice.updatePeers([remote('friend')]);
    await pumpEventQueue(times: 200);
    expect(voice.status.value, VoiceStatus.failed);
    expect(announcements.last, {'t': 'voice', 'leave': true});
    expect(nativeCalls.where((c) => c.method == 'trackDispose').length, 1);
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
      try {
        await pumpEventQueue();
        expect(
          nativeCalls.where((c) => c.method == 'trackDispose'),
          hasLength(1),
          reason: 'Leaving must release the mic during a pending pull',
        );
      } finally {
        pullResponse!.complete();
        await leaving;
        await rejoining;
      }
      expect(voice.status.value, VoiceStatus.live);
      expect(peers, 2);
      expect(nativeCalls.where((c) => c.method == 'trackDispose').length, 1);
      await event('connected', peer: 1);
      expect(voice.lastJoinMs, isNull);
      await event('connected', peer: 2);
      expect(voice.lastJoinMs, isNotNull);
    },
  );

  test(
    'late successful pull cannot renegotiate after leave and queued rejoin',
    () async {
      await voice.join();
      final response = pullResponse = Completer<void>();
      final requested = requestingPull = Completer<void>();
      remoteReplies.add({
        'tracks': [remoteTrack('friend')],
        'requiresImmediateRenegotiation': true,
        'sessionDescription': {'type': 'offer', 'sdp': 'late-remote-offer'},
      });
      voice.updatePeers([remote('friend')]);
      await requested.future;
      final originalNegotiations = nativeCalls
          .where(
            (c) =>
                c.arguments['peerConnectionId'] == 'timing-1' &&
                [
                  'setRemoteDescription',
                  'createAnswer',
                  'setLocalDescription',
                ].contains(c.method),
          )
          .length;
      final leaving = voice.leave();
      voice.updatePeers(const []);
      final rejoining = voice.join();
      try {
        await pumpEventQueue();
        expect(
          nativeCalls.where((c) => c.method == 'trackDispose'),
          hasLength(1),
          reason: 'Capture must stop before the pending pull responds',
        );
      } finally {
        response.complete();
        await Future.wait([leaving, rejoining]);
      }
      expect(
        nativeCalls.where(
          (c) =>
              c.arguments['peerConnectionId'] == 'timing-1' &&
              [
                'setRemoteDescription',
                'createAnswer',
                'setLocalDescription',
              ].contains(c.method),
        ),
        hasLength(originalNegotiations),
        reason: 'A cancelled pull must not negotiate the original peer',
      );
      expect(requests, isNot(contains('renegotiate')));
      expect(pulls, hasLength(1));
      expect(peers, 2);
      expect(voice.status.value, VoiceStatus.live);
      expect(announcements.last, containsPair('sessionId', 'session-2'));
      await event('connected', peer: 1);
      expect(voice.lastJoinMs, isNull);
      await event('connected', peer: 2);
      expect(voice.lastJoinMs, isNotNull);
    },
  );

  for (final closing in [false, true]) {
    final steps = closing
        ? [
            'getTransceivers',
            'rtpTransceiverSetDirection',
            'createOffer',
            'setLocalDescription',
            'close',
          ]
        : ['setRemoteDescription', 'createAnswer', 'setLocalDescription'];
    for (final step in steps) {
      test(
        'leave during pending $step cancels remaining negotiation closing=$closing',
        () async {
          await voice.join();
          if (closing) {
            voice.updatePeers([remote('friend'), remote('other')]);
            await voice.join(); // Drain the initial subscriptions.
          } else {
            remoteReplies.add({
              'tracks': [remoteTrack('friend')],
              'requiresImmediateRenegotiation': true,
              'sessionDescription': {'type': 'offer', 'sdp': 'remote-offer'},
            });
          }
          stalledNativeMethod = step;
          final requested = nativeStepRequested = Completer<void>();
          final response = nativeStepResponse = Completer<void>();
          voice.updatePeers(closing ? const [] : [remote('friend')]);
          await requested.future;
          const negotiationMethods = [
            'getTransceivers',
            'rtpTransceiverSetDirection',
            'createOffer',
            'setRemoteDescription',
            'createAnswer',
            'setLocalDescription',
          ];
          int oldNegotiations() => nativeCalls
              .where(
                (call) =>
                    negotiationMethods.contains(call.method) &&
                    call.arguments['peerConnectionId'] == 'timing-1',
              )
              .length;
          final previousNegotiations = oldNegotiations();
          final leaving = voice.leave();
          voice.updatePeers(const []);
          final rejoining = voice.join();
          try {
            await pumpEventQueue();
            expect(
              nativeCalls.where((call) => call.method == 'trackDispose'),
              hasLength(1),
              reason: 'Capture stops while native negotiation is pending',
            );
            expect(peers, 1, reason: 'Rejoin waits for the old operation');
          } finally {
            stalledNativeMethod = null;
            response.complete();
            await Future.wait([leaving, rejoining]);
          }
          expect(oldNegotiations(), previousNegotiations);
          expect(requests, isNot(contains('renegotiate')));
          expect(closes, hasLength(step == 'close' ? 1 : 0));
          expect(pulls, hasLength(1));
          expect(peers, 2);
          expect(voice.status.value, VoiceStatus.live);
          expect(announcements.last, containsPair('sessionId', 'session-2'));
          await event('connected', peer: 1);
          expect(voice.lastJoinMs, isNull);
          await event('connected', peer: 2);
          expect(voice.lastJoinMs, isNotNull);
        },
      );
    }
  }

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

  for (final combined in [false, true]) {
    test(
      'seven remote peers survive muted replacement and membership changes combined=$combined',
      () async {
        supportsPublish = combined;
        final initialSession = combined ? 'combined-initial' : 'session-1';
        final replacementSession = combined
            ? 'combined-replacement'
            : 'session-2';
        if (combined) publishedSession = initialSession;
        VoicePeer remote(int id, {String? session}) => VoicePeer(
          conn: 'friend-$id',
          userId: 'user-$id',
          sessionId: session ?? 'remote-session-$id',
          track: 'mic-$id',
          muted: id.isEven,
        );
        List<Map<String, Object>> expectedTracks(Iterable<VoicePeer> members) =>
            [
              for (final member in members)
                {
                  'location': 'remote',
                  'sessionId': member.sessionId,
                  'trackName': member.track,
                },
            ];
        assignedMid = '0';
        final members = [for (var id = 1; id <= 7; id++) remote(id)];
        voice.updatePeers(members);
        await voice.join();
        await event('connected');
        expect(
          requests,
          combined
              ? ['ice', 'publish', 'tracks']
              : ['ice', 'session', 'tracks', 'tracks'],
        );
        expect(pulls, hasLength(1));
        expect(pulls.single['sessionId'], initialSession);
        expect(pulls.single['tracks'], expectedTracks(members));
        voice.updatePeers(members);
        await voice.join(); // Drain the serialized membership update.
        expect(pulls, hasLength(1));
        await voice.setMuted(true);
        if (combined) publishedSession = replacementSession;
        replacementPull = Completer<void>();
        await event('failed');
        await replacementPull!.future;
        await voice.join();
        expect(peers, 2);
        expect(sessionRequests, combined ? 0 : 2);
        expect(
          requests.where((op) => op == 'publish').length,
          combined ? 2 : 0,
        );
        expect(publishes, hasLength(2));
        for (final (index, publication) in publishes.indexed) {
          if (combined) {
            expect(publication.containsKey('sessionId'), isFalse);
          } else {
            expect(publication['sessionId'], 'session-${index + 1}');
          }
        }
        expect(pulls, hasLength(2));
        expect(pulls.last['sessionId'], replacementSession);
        expect(pulls.last['tracks'], expectedTracks(members));
        expect(voice.muted.value, isTrue);
        expect(
          announcements.last,
          containsPair('sessionId', replacementSession),
        );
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
        expect(closes.single['sessionId'], replacementSession);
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
        expect(pulls.last['sessionId'], replacementSession);
        expect(pulls.last['tracks'], expectedTracks([updated.first]));
        voice.updatePeers(updated);
        await voice.join();
        expect(pulls, hasLength(3));
        expect(closes, hasLength(1));
        expect(sessionRequests, combined ? 0 : 2);
        expect(publishes, hasLength(2));
      },
    );
  }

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

  Future<void> finishGathering() async {
    await messenger.handlePlatformMessage(
      'FlutterWebRTC/peerConnectionEventtiming-$peers',
      const StandardMethodCodec().encodeSuccessEnvelope({
        'event': 'iceGatheringState',
        'state': 'complete',
      }),
      (_) {},
    );
    await pumpEventQueue();
  }

  for (final combined in [false, true]) {
    for (final step in [
      'createOffer',
      'setLocalDescription',
      'getTransceivers',
      'gathering',
    ]) {
      test(
        'leave during microphone $step stops stale native work combined=$combined',
        () async {
          supportsPublish = combined;
          completeGathering = step != 'gathering';
          final requested = nativeStepRequested = Completer<void>();
          final response = nativeStepResponse = Completer<void>();
          if (step != 'gathering') stalledNativeMethod = step;
          final joining = voice.join();
          if (step == 'gathering') {
            await pumpEventQueue();
            expect(
              nativeCalls.where((c) => c.method == 'getTransceivers'),
              hasLength(1),
            );
            expect(
              nativeCalls.where((c) => c.method == 'getLocalDescription'),
              isEmpty,
            );
          } else {
            await requested.future;
          }
          const offerMethods = [
            'createOffer',
            'setLocalDescription',
            'getTransceivers',
            'getLocalDescription',
          ];
          int oldOfferCalls() => nativeCalls
              .where(
                (c) =>
                    offerMethods.contains(c.method) &&
                    c.arguments['peerConnectionId'] == 'timing-1',
              )
              .length;
          final callsBeforeLeave = oldOfferCalls();
          final leaving = voice.leave();
          final retry = voice.join();
          try {
            await pumpEventQueue();
            expect(peers, 1, reason: 'Retry waits for the old offer');
            expect(
              nativeCalls.where((c) => c.method == 'trackDispose'),
              hasLength(1),
              reason: 'Capture stops before the pending offer resolves',
            );
            expect(publishes, isEmpty);
          } finally {
            stalledNativeMethod = null;
            completeGathering = true;
            if (step == 'gathering') await finishGathering();
            response.complete();
            await Future.wait([joining, leaving, retry]);
          }
          expect(oldOfferCalls(), callsBeforeLeave);
          expect(peers, 2);
          expect(publishes, hasLength(1));
          expect(voice.status.value, VoiceStatus.live);
          expect(announcements.last, containsPair('sessionId', 'session-2'));
          for (final method in [
            'trackDispose',
            'streamDispose',
            'peerConnectionClose',
          ]) {
            expect(nativeCalls.where((c) => c.method == method), hasLength(1));
          }
        },
      );
    }
  }

  for (final combined in [false, true]) {
    for (final midFirst in [false, true]) {
      test(
        'MID read overlaps gathering combined=$combined midFirst=$midFirst',
        () async {
          supportsPublish = combined;
          completeGathering = false;
          final response = transceiverResponse = Completer<void>();
          final joining = voice.join();
          await pumpEventQueue();
          try {
            expect(
              nativeCalls.where((c) => c.method == 'getTransceivers'),
              hasLength(1),
            );
            expect(
              nativeCalls.where((c) => c.method == 'getLocalDescription'),
              isEmpty,
            );
            if (midFirst) {
              response.complete();
              await pumpEventQueue();
            } else {
              await finishGathering();
            }
            expect(publishes, isEmpty);
            if (midFirst) {
              await finishGathering();
            } else {
              response.complete();
            }
            await joining;
            expect((publishes.single['tracks'] as List).single['mid'], '7');
            expect(publishes.single['sessionDescription'], {
              'type': 'offer',
              'sdp': 'gathered-offer',
            });
          } finally {
            if (!response.isCompleted) response.complete();
            await finishGathering();
            await joining;
          }
        },
      );
    }
  }

  test(
    'failed overlapping MID read is handled while gathering waits',
    () async {
      supportsPublish = true;
      completeGathering = false;
      failTransceivers = true;
      final joining = expectLater(voice.join(), throwsA(isA<String>()));
      await pumpEventQueue();
      expect(
        nativeCalls.where((c) => c.method == 'getTransceivers'),
        hasLength(1),
      );
      expect(publishes, isEmpty);
      await finishGathering();
      await joining;
      expect(voice.status.value, VoiceStatus.failed);
      expect(
        nativeCalls.where((c) => c.method == 'peerConnectionClose'),
        hasLength(1),
      );
    },
  );

  test('leave during overlapping MID read prevents publication', () async {
    supportsPublish = true;
    completeGathering = false;
    final response = transceiverResponse = Completer<void>();
    final joining = voice.join();
    await pumpEventQueue();
    final leaving = voice.leave();
    // Even an unusable snapshot must not bypass the active-intent guard.
    missingMicrophoneSender = true;
    await finishGathering();
    response.complete();
    await joining;
    await leaving;
    expect(publishes, isEmpty);
    expect(voice.status.value, VoiceStatus.off);
    expect(
      nativeCalls.where((c) => c.method == 'peerConnectionClose'),
      hasLength(1),
    );
  });

  test(
    'retry after cancelled MID lookup waits for failed capture cleanup',
    () async {
      supportsPublish = true;
      completeGathering = false;
      final midResponse = transceiverResponse = Completer<void>();
      final streamDisposal = releaseStreamDisposal = Completer<void>();
      final joining = voice.join();
      await pumpEventQueue();
      failTrackDisposal = true;
      failStreamDisposal = true;
      final leaving = voice.leave();
      final retry = voice.join();
      try {
        expect(
          nativeCalls.where((c) => c.method == 'getTransceivers'),
          hasLength(1),
        );
        await pumpEventQueue();
        final disabled = nativeCalls.indexWhere(
          (c) =>
              c.method == 'mediaStreamTrackSetEnable' &&
              c.arguments['trackId'] == 'mic-1' &&
              c.arguments['enabled'] == false,
        );
        final stopped = nativeCalls.indexWhere(
          (c) => c.method == 'trackDispose',
        );
        expect(disabled, isNonNegative);
        expect(disabled, lessThan(stopped));
        expect(
          nativeCalls.where((c) => c.method == 'streamDispose'),
          hasLength(1),
          reason: 'A failed track stop must still attempt stream disposal',
        );
        expect(publishes, isEmpty);
        expect(announcements, isEmpty);
        expect(peers, 1);

        // Releasing capture can invalidate the cancelled sender snapshot.
        missingMicrophoneSender = true;
        await finishGathering();
        midResponse.complete();
        await pumpEventQueue();
        expect(
          nativeCalls.where((c) => c.method == 'getUserMedia'),
          hasLength(1),
          reason: 'Retry must wait for stream disposal even after MID resolves',
        );
        expect(peers, 1);
        expect(publishes, isEmpty);
        expect(announcements, isEmpty);
        expect(
          nativeCalls.where((c) => c.method == 'peerConnectionClose'),
          isEmpty,
        );

        missingMicrophoneSender = false;
        transceiverResponse = null;
        completeGathering = true;
        streamDisposal.complete();
        await Future.wait([joining, leaving, retry]);
        expect(voice.status.value, VoiceStatus.live);
        expect(peers, 2);
        expect(publishes, hasLength(1));
        expect(announcements.last, containsPair('sessionId', 'session-2'));
        for (final method in [
          'trackDispose',
          'streamDispose',
          'peerConnectionClose',
        ]) {
          expect(
            nativeCalls.where((c) => c.method == method),
            hasLength(1),
            reason: 'Cancelled capture must be cleaned up exactly once',
          );
        }
      } finally {
        failTrackDisposal = false;
        failStreamDisposal = false;
        missingMicrophoneSender = false;
        completeGathering = true;
        transceiverResponse = null;
        await finishGathering();
        if (!midResponse.isCompleted) midResponse.complete();
        if (!streamDisposal.isCompleted) streamDisposal.complete();
        await Future.wait([joining, leaving, retry]);
      }
    },
  );

  test('a snapshot without the microphone sender cannot publish', () async {
    missingMicrophoneSender = true;
    await expectLater(voice.join(), throwsStateError);
    expect(publishes, isEmpty);
    expect(voice.status.value, VoiceStatus.failed);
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

  test(
    'unexpected live closure releases capture and allows explicit retry',
    () async {
      await voice.join();
      await event('connected');
      await event('closed');
      expect(voice.status.value, VoiceStatus.failed);
      expect(
        nativeCalls
            .where((c) => c.method == 'trackDispose')
            .map((c) => c.arguments['trackId']),
        contains('mic-1'),
      );
      expect(announcements.where((a) => a['leave'] == true), hasLength(1));
      expect(peers, 1);
      expect(voice.lastJoinMs, isNull);
      expect(voice.lastJoinTimings, isNull);
      await voice.join();
      await event('connected');
      expect(voice.status.value, VoiceStatus.live);
      await event('closed', peer: 1);
      expect(voice.status.value, VoiceStatus.live);
      expect(announcements.where((a) => a['leave'] == true), hasLength(1));
      expect(peers, 2);
    },
  );

  test(
    'failed publication disables capture despite native cleanup errors',
    () async {
      supportsPublish = true;
      publishStatus = 503;
      failTrackDisposal = true;
      failStreamDisposal = true;
      await expectLater(
        voice.join(),
        throwsA(isA<ApiException>().having((e) => e.status, 'status', 503)),
      );
      expect(voice.status.value, VoiceStatus.failed);
      expect(announcements, isEmpty);
      final disabled = nativeCalls.indexWhere(
        (c) =>
            c.method == 'mediaStreamTrackSetEnable' &&
            c.arguments['trackId'] == 'mic-1' &&
            c.arguments['enabled'] == false,
      );
      final stopped = nativeCalls.indexWhere((c) => c.method == 'trackDispose');
      expect(disabled, isNonNegative);
      expect(disabled, lessThan(stopped));
      expect(
        nativeCalls.where((c) => c.method == 'streamDispose'),
        hasLength(1),
      );
      expect(
        nativeCalls.where((c) => c.method == 'peerConnectionClose'),
        hasLength(1),
      );
      failTrackDisposal = false;
      failStreamDisposal = false;
      publishStatus = 200;
      await voice.join();
      await event('connected');
      expect(voice.status.value, VoiceStatus.live);
    },
  );

  for (final failStream in [false, true]) {
    test(
      'closure cleans capture after stop failure, stream=$failStream',
      () async {
        extraAudioTrack = true;
        await voice.join();
        await event('connected');
        failTrackDisposal = true;
        failStreamDisposal = failStream;
        await event('closed');
        await pumpEventQueue();
        expect(voice.status.value, VoiceStatus.failed);
        for (final id in ['mic-1', 'extra-1']) {
          expect(
            nativeCalls.where(
              (c) =>
                  c.method == 'mediaStreamTrackSetEnable' &&
                  c.arguments['trackId'] == id &&
                  c.arguments['enabled'] == false,
            ),
            hasLength(1),
          );
        }
        expect(
          nativeCalls
              .where((c) => c.method == 'trackDispose')
              .map((c) => c.arguments['trackId']),
          containsAll(['mic-1', 'extra-1']),
        );
        expect(
          nativeCalls
              .where((c) => c.method == 'streamDispose')
              .map((c) => c.arguments['streamId']),
          contains('local-1'),
        );
        expect(
          nativeCalls
              .where((c) => c.method == 'peerConnectionClose')
              .map((c) => c.arguments['peerConnectionId']),
          contains('timing-1'),
        );
        expect(announcements.where((a) => a['leave'] == true), hasLength(1));
        failTrackDisposal = false;
        failStreamDisposal = false;
        await voice.join();
        await event('connected');
        expect(peers, 2);
        expect(voice.status.value, VoiceStatus.live);
      },
    );
  }

  test(
    'a synchronous failure listener retries only after native cleanup',
    () async {
      await voice.join();
      await event('connected');
      final disposal = Completer<void>();
      releaseTrackDisposal = disposal;
      Future<void>? retry;
      void onStatus() {
        if (voice.status.value == VoiceStatus.failed && retry == null) {
          retry = voice.join();
        }
      }

      voice.status.addListener(onStatus);
      try {
        await event('closed');
        await Future<void>.delayed(const Duration(milliseconds: 5));
        expect(retry, isNotNull);
        expect(
          peers,
          1,
          reason: 'Native disposal must finish before creating the retry peer',
        );
        expect(
          announcements.where((a) => a.containsKey('sessionId')),
          hasLength(1),
        );
      } finally {
        voice.status.removeListener(onStatus);
        disposal.complete();
        await retry;
      }
      expect(peers, 2);
      expect(voice.status.value, VoiceStatus.live);
      expect(announcements.where((a) => a['leave'] == true), hasLength(1));
    },
  );

  test(
    'closure during publication never announces a live microphone',
    () async {
      supportsPublish = true;
      sessionResponse = Completer<void>();
      requestingSession = Completer<void>();
      final pending = voice.join();
      await requestingSession!.future;
      await event('closed');
      final closedStatus = voice.status.value;
      expect(
        nativeCalls
            .where((c) => c.method == 'trackDispose')
            .map((c) => c.arguments['trackId']),
        contains('mic-1'),
        reason: 'Capture must stop before the pending publication completes',
      );
      sessionResponse!.complete();
      await pending;
      expect(closedStatus, VoiceStatus.failed);
      expect(voice.status.value, VoiceStatus.failed);
      expect(announcements, isEmpty);
      expect(
        nativeCalls
            .where((c) => c.method == 'trackDispose')
            .map((c) => c.arguments['trackId']),
        contains('mic-1'),
      );
      expect(voice.lastJoinMs, isNull);
      expect(peers, 1);
    },
  );

  test('a closed transport cannot later confirm the same join', () async {
    await voice.join();
    await event('closed');
    await event('connected');
    expect(voice.lastJoinMs, isNull);
  });
}
