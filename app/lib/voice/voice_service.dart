import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../api/api_client.dart';
import '../sync/protocol.dart';
import 'voice_plan.dart';

enum VoiceStatus { off, joining, live, failed }

/// Worker route durations measured on a separate clock.
class VoiceIceTimings {
  const VoiceIceTimings({
    required this.authMs,
    required this.lookupMs,
    required this.roomMs,
  });
  final int authMs;
  final int lookupMs;
  final int roomMs;

  static VoiceIceTimings? fromJson(Object? value) {
    if (value is! Map<Object?, Object?>) return null;
    final values = [
      for (final key in ['authMs', 'lookupMs', 'roomMs']) value[key],
    ];
    if (values.any((v) => v is! int || v < 0 || v > 60000)) return null;
    return VoiceIceTimings(
      authMs: values[0] as int,
      lookupMs: values[1] as int,
      roomMs: values[2] as int,
    );
  }
}

/// Worker durations included in publication, measured on a separate clock.
class VoicePublishTimings {
  const VoicePublishTimings({
    required this.quotaMs,
    required this.sessionMs,
    required this.ownershipMs,
    required this.tracksMs,
  });
  final int quotaMs;
  final int sessionMs;
  final int ownershipMs;
  final int tracksMs;

  static VoicePublishTimings? fromJson(Object? value) {
    if (value is! Map<Object?, Object?>) return null;
    final values = [
      for (final key in ['quota', 'session', 'ownership', 'tracks']) value[key],
    ];
    if (values.any((v) => v is! int || v < 0 || v > 60000)) return null;
    return VoicePublishTimings(
      quotaMs: values[0] as int,
      sessionMs: values[1] as int,
      ownershipMs: values[2] as int,
      tracksMs: values[3] as int,
    );
  }
}

/// Elapsed stages for the latest confirmed connection, without identifiers.
class VoiceJoinTimings {
  const VoiceJoinTimings({
    required this.setupMs,
    required this.captureMs,
    required this.offerMs,
    required this.publishMs,
    required this.transportMs,
    required this.combined,
    this.audioRoutingMs,
    this.iceRequestMs,
    this.iceTokenMs,
    this.publishTokenMs,
    this.iceHeadersMs,
    this.iceBodyMs,
    this.publishHeadersMs,
    this.publishBodyMs,
    this.workerPublish,
    this.workerIce,
    this.workerPublishRoute,
    this.iceGatheringWaitMs,
    this.iceGatheringTimedOut,
    this.answerApplicationMs,
  });
  final int setupMs;
  final int captureMs;
  final int offerMs;
  final int publishMs;
  final int transportMs;
  final bool combined;

  /// Both start with setup and overlap. They do not add to the total.
  final int? audioRoutingMs;
  final int? iceRequestMs;

  /// Token acquisition within the ICE and combined publication requests.
  final int? iceTokenMs;
  final int? publishTokenMs;

  /// Request-to-headers and body consumption, excluding token acquisition.
  /// These overlap the ICE request and publication stages, respectively.
  final int? iceHeadersMs;
  final int? iceBodyMs;
  final int? publishHeadersMs;
  final int? publishBodyMs;
  final VoicePublishTimings? workerPublish;
  final VoiceIceTimings? workerIce;

  /// Route room duration includes the phases in [workerPublish].
  final VoiceIceTimings? workerPublishRoute;

  /// Initial candidate wait inside offer, excluding local description work.
  final int? iceGatheringWaitMs;
  final bool? iceGatheringTimedOut;

  /// Native application of the initial answer, included in publication.
  final int? answerApplicationMs;
  int get totalMs => setupMs + captureMs + offerMs + publishMs + transportMs;
}

/// Voice in a party, independent of the provider behind it. Cloudflare
/// Realtime is the day-one implementation; LiveKit would be another.
abstract class VoiceService {
  ValueListenable<VoiceStatus> get status;
  ValueListenable<bool> get muted;

  /// Milliseconds until signalling and transport connectivity are confirmed.
  /// Null before both complete for the latest join attempt. This measures
  /// connection establishment, not whether a peer has heard our audio.
  int? get lastJoinMs;

  /// True while an established transport is waiting to reconnect.
  bool get recovering;

  /// From detected WebRTC loss until the same or replacement peer connects.
  /// This does not measure audio delivery or network loss before detection.
  int? get lastRecoveryMs;

  Future<void> join();
  Future<void> leave();
  Future<void> setMuted(bool muted);

  /// Who is publishing right now (from the party server).
  void updatePeers(List<VoicePeer> peers);
  Future<void> dispose();
}

/// Sends a voice presence message over the party socket.
typedef Announce = void Function(Map<String, Object?> message);

typedef _MicrophoneOffer = ({
  RTCSessionDescription description,
  List<RTCRtpTransceiver>? transceivers,
});

/// Makes one signalling call over the room's open socket, or returns null
/// when only HTTP will do.
typedef RoomSignal = Future<Map<String, dynamic>>? Function(
  String op,
  Map<String, Object?> body,
);

/// The room's socket dropped before it answered a signalling call.
class VoiceSocketLost implements Exception {
  const VoiceSocketLost();
}

/// Audio-only voice over Cloudflare Realtime's SFU, with one peer connection:
/// our mic is pushed as track "mic", everyone else's mics are pulled into the
/// same connection. The party server proxies every SFU call.
class CloudflareVoice implements VoiceService {
  CloudflareVoice({
    required this.api,
    required this.code,
    required this.announce,
    this.roomSignal,
  });

  final ApiClient api;
  final String code;
  final Announce announce;
  final RoomSignal? roomSignal;

  static const trackName = 'mic';

  /// Called once the microphone is captured, before publication finishes.
  /// Android can only keep it for the background from this point.
  VoidCallback? onCapture;

  /// The viewer has joined and not left, including while reconnecting.
  bool get wantsVoice => _wantsVoice;

  // The WebView owns playback focus. A second GAIN request on first mic
  // capture pauses the host video and propagates the pause to the room.
  // Retain WebRTC's communication routing and speaker/Bluetooth policy. The
  // plugin only applies the mode along with focus, so [_startCallMode] sets it.
  static final androidAudioConfiguration = AndroidAudioConfiguration(
    manageAudioFocus: false,
    androidAudioMode: AndroidAudioMode.inCommunication,
    androidAudioFocusMode: AndroidAudioFocusMode.gain,
    androidAudioStreamType: AndroidAudioStreamType.voiceCall,
    androidAudioAttributesUsageType:
        AndroidAudioAttributesUsageType.voiceCommunication,
    androidAudioAttributesContentType: AndroidAudioAttributesContentType.speech,
  );

  @override
  final ValueNotifier<VoiceStatus> status = ValueNotifier(VoiceStatus.off);
  @override
  final ValueNotifier<bool> muted = ValueNotifier(false);
  @override
  int? lastJoinMs;
  VoiceJoinTimings? _lastJoinTimings;
  VoiceJoinTimings? get lastJoinTimings => _lastJoinTimings;
  bool _hourlyLimitReached = false;

  /// The latest failed attempt was rejected by the hourly voice quota.
  bool get hourlyLimitReached =>
      status.value == VoiceStatus.failed && _hourlyLimitReached;
  DateTime? _hourlyRetryAt;

  /// Earliest estimated retry from a validated quota response.
  DateTime? get hourlyRetryAt => hourlyLimitReached ? _hourlyRetryAt : null;

  void _recordQuotaFailure(Object error, {required bool active}) {
    _hourlyLimitReached =
        active && error is ApiException && error.status == 429;
    _hourlyRetryAt = null;
    if (!_hourlyLimitReached || error is! ApiException) return;
    try {
      final body = jsonDecode(error.body);
      if (body is! Map<String, dynamic> || body['error'] != 'rate_limited') {
        return;
      }
      final seconds = body['retryAfterSeconds'];
      if (seconds is int && seconds >= 1 && seconds <= 3600) {
        _hourlyRetryAt = DateTime.now().add(Duration(seconds: seconds));
      }
    } on FormatException {
      // Older Workers and invalid metadata retain the generic quota message.
    }
  }

  Stopwatch? _recovery;
  @override
  bool get recovering => _recovery != null;
  @override
  int? lastRecoveryMs;

  RTCPeerConnection? _pc;
  MediaStream? _mic;
  Future<void>? _micRelease;
  String? _sessionId;
  List<VoicePeer> _peers = const [];
  bool _wantsVoice = false;
  bool _disposed = false;
  int _intent = 0;

  bool _active(int intent) => !_disposed && _wantsVoice && intent == _intent;

  /// Pulled tracks: "session/track" → transceiver mid.
  final _pulling = <String, String>{};

  /// SDP negotiations must not overlap; everything goes through this chain.
  Future<void> _queue = Future.value();
  Future<void> _serial(Future<void> Function() step) {
    final next = _queue.then((_) => step());
    _queue = next.catchError((Object e) {
      // Signalling exceptions can carry private upstream response bodies.
      debugPrint('voice: operation failed (${e.runtimeType})');
    });
    return next;
  }

  /// The room's socket is already open, so it answers sooner than HTTP.
  Future<Map<String, dynamic>> _signal(
    String op, [
    Map<String, Object?> body = const {},
    void Function(int elapsedMs)? onTokenMeasured,
    void Function(int headersMs, int bodyMs)? onResponseMeasured,
  ]) async {
    final answer = roomSignal?.call(op, body);
    if (answer != null) {
      try {
        return await answer;
      } on VoiceSocketLost {
        // Repeating these at worst leaves an unused session behind. The others
        // change a session, so a lost answer has to end the attempt.
        final repeatable = op == 'ice' || (op == 'publish' && _wantsVoice);
        if (!repeatable || _disposed) rethrow;
      }
    }
    return api.voice(code, op, body, onTokenMeasured, onResponseMeasured);
  }

  /// Relay credentials last six hours; stay well inside that.
  static const _iceLifetime = Duration(hours: 1);
  ({Map<String, dynamic> config, DateTime at})? _prepared;
  Future<void>? _preparing;

  /// Fetch the connection settings before anyone taps Join voice. They hold
  /// no session, so this uses no microphone and no hourly allowance.
  Future<void> prepare() {
    if (_disposed || _freshIce != null) return Future.value();
    return _preparing ??= _fetchIce().whenComplete(() => _preparing = null);
  }

  Future<void> _fetchIce() async {
    try {
      _prepared = (config: await _signal('ice'), at: DateTime.now());
    } catch (_) {
      // Joining asks again and reports the failure.
    }
  }

  Map<String, dynamic>? get _freshIce {
    final prepared = _prepared;
    if (prepared == null) return null;
    final age = DateTime.now().difference(prepared.at);
    return age.isNegative || age > _iceLifetime ? null : prepared.config;
  }

  @override
  Future<void> join() {
    if (_disposed) return Future.value();
    _wantsVoice = true;
    return _join(_intent, manual: true);
  }

  Future<void> _join(int intent, {bool manual = false}) => _serial(() async {
    if (!_active(intent)) return;
    if (status.value == VoiceStatus.live ||
        status.value == VoiceStatus.joining) {
      return;
    }
    final started = Stopwatch()..start();
    if (manual) {
      _recovery = null;
      lastRecoveryMs = null;
    }
    lastJoinMs = null;
    _lastJoinTimings = null;
    _hourlyLimitReached = false;
    _hourlyRetryAt = null;
    status.value = VoiceStatus.joining;
    try {
      // Routing and ICE configuration are independent. Await both before
      // acquiring the microphone, including when either operation fails.
      late Map<String, dynamic> ice;
      var audioRoutingMs = 0;
      var iceRequestMs = 0;
      int? iceTokenMs;
      int? publishTokenMs;
      int? iceHeadersMs;
      int? iceBodyMs;
      int? publishHeadersMs;
      int? publishBodyMs;
      final setupStarted = Stopwatch()..start();
      await Future.wait<void>([
        _configureAudio().then((_) {
          audioRoutingMs = setupStarted.elapsedMilliseconds;
        }),
        () async {
          if (_preparing case final pending?) await pending;
          final ready = _freshIce;
          ice =
              ready ??
              await _signal(
                'ice',
                const {},
                (elapsed) {
                  iceTokenMs = elapsed;
                },
                (headersMs, bodyMs) {
                  iceHeadersMs = headersMs;
                  iceBodyMs = bodyMs;
                },
              );
          iceRequestMs = setupStarted.elapsedMilliseconds;
        }(),
      ]);
      setupStarted.stop();
      if (!_active(intent)) return;
      final setupDone = started.elapsedMilliseconds;
      final workerIce = VoiceIceTimings.fromJson(ice['iceTimingMs']);
      var captureDone = setupDone;
      var offerDone = setupDone;
      var publishDone = setupDone;
      final publishTogether = ice['supportsPublish'] == true;
      VoicePublishTimings? workerPublish;
      VoiceIceTimings? workerPublishRoute;
      int? gatheringWaitMs;
      bool? gatheringTimedOut;
      int? answerApplicationMs;
      void gathered(int elapsed, bool timedOut) {
        gatheringWaitMs = elapsed;
        gatheringTimedOut = timedOut;
      }

      final pc = await createPeerConnection({
        'iceServers': ice['iceServers'],
        'bundlePolicy': 'max-bundle',
        'sdpSemantics': 'unified-plan',
      });
      _pc = pc;
      var connected = false;
      var signallingDone = false;
      var failed = false;
      void measureConnection() {
        if (!connected || !signallingDone || failed || !identical(_pc, pc)) {
          return;
        }
        if (lastJoinMs == null) {
          final total = started.elapsedMilliseconds;
          lastJoinMs = total;
          _lastJoinTimings = VoiceJoinTimings(
            setupMs: setupDone,
            captureMs: captureDone - setupDone,
            offerMs: offerDone - captureDone,
            publishMs: publishDone - offerDone,
            transportMs: total - publishDone,
            combined: publishTogether,
            audioRoutingMs: audioRoutingMs,
            iceRequestMs: iceRequestMs,
            iceTokenMs: iceTokenMs,
            publishTokenMs: publishTokenMs,
            iceHeadersMs: iceHeadersMs,
            iceBodyMs: iceBodyMs,
            publishHeadersMs: publishHeadersMs,
            publishBodyMs: publishBodyMs,
            workerPublish: workerPublish,
            workerIce: workerIce,
            workerPublishRoute: workerPublishRoute,
            iceGatheringWaitMs: gatheringWaitMs,
            iceGatheringTimedOut: gatheringTimedOut,
            answerApplicationMs: answerApplicationMs,
          );
        }
        started.stop();
        if (_recovery case final timer?) {
          lastRecoveryMs = timer.elapsedMilliseconds;
          _recovery = null;
        }
      }

      pc.onConnectionState = (s) {
        if (!_active(intent) || !identical(_pc, pc) || failed) return;
        connected = s == RTCPeerConnectionState.RTCPeerConnectionStateConnected;
        // Carry the first loss through repeated events and peer replacement.
        if (lastJoinMs != null &&
            (s == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected ||
                s == RTCPeerConnectionState.RTCPeerConnectionStateFailed)) {
          _recovery ??= Stopwatch()..start();
          lastRecoveryMs = null;
        }
        if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
            s == RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
          failed = true;
          started.stop();
        }
        if (s == RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
          final announced = status.value == VoiceStatus.live;
          _wantsVoice = false;
          _intent++;
          _mic?.getAudioTracks().forEach((track) => track.enabled = false);
          lastJoinMs = null;
          _lastJoinTimings = null;
          lastRecoveryMs = null;
          _recovery = null;
          // Begin releasing capture even while a signalling request is pending.
          final cleanup = _teardown().catchError((Object e) {
            debugPrint('voice: cleanup failed (${e.runtimeType})');
          });
          // A manual retry must wait for native cleanup to finish.
          unawaited(_serial(() => cleanup));
          // Register the barrier before callbacks can request another join.
          status.value = VoiceStatus.failed;
          if (announced) announce(Outgoing.voiceLeave());
        }
        measureConnection();
        if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
          unawaited(_restart(intent));
        }
      };
      if (!_active(intent)) {
        await _teardown();
        return;
      }

      _mic = await navigator.mediaDevices.getUserMedia({
        'audio': {
          'echoCancellation': true,
          'noiseSuppression': true,
          'autoGainControl': true,
        },
        'video': false,
      });
      if (!_active(intent)) {
        await _teardown();
        return;
      }
      final track = _mic!.getAudioTracks().first;
      track.enabled = !muted.value;
      onCapture?.call();
      _startCallMode();
      final tx = await pc.addTransceiver(
        track: track,
        kind: RTCRtpMediaType.RTCRtpMediaTypeAudio,
        init: RTCRtpTransceiverInit(
          direction: TransceiverDirection.SendOnly,
          streams: [_mic!],
        ),
      );

      if (!_active(intent)) {
        await _teardown();
        return;
      }
      // Older Workers allocate while gathering. A capable Worker allocates
      // and publishes in one request after permission and offer creation.
      captureDone = started.elapsedMilliseconds;
      late _MicrophoneOffer? offer;
      if (publishTogether) {
        offer = await _microphoneOffer(
          pc,
          intent,
          gathered,
          readTransceivers: tx.mid.isEmpty,
        );
      } else {
        await Future.wait<void>([
          _signal('session').then((res) {
            _sessionId = res['sessionId'] as String;
          }),
          _microphoneOffer(
            pc,
            intent,
            gathered,
            readTransceivers: tx.mid.isEmpty,
          ).then((local) {
            offer = local;
          }),
        ]);
      }
      final microphoneOffer = offer;
      if (!_active(intent) || microphoneOffer == null) {
        await _teardown();
        return;
      }
      // Native addTransceiver returns a snapshot. Its MID can still be
      // empty even after setLocalDescription assigned one to the sender.
      var mid = tx.mid;
      if (mid.isEmpty) {
        mid = microphoneOffer.transceivers!
            .singleWhere((t) => t.sender.track?.id == track.id)
            .mid;
      }
      if (mid.isEmpty) throw StateError('Microphone has no assigned media ID');
      if (!_active(intent)) {
        await _teardown();
        return;
      }
      offerDone = started.elapsedMilliseconds;
      final res = await _signal(
        publishTogether ? 'publish' : 'tracks',
        {
          if (!publishTogether) 'sessionId': _sessionId,
          'sessionDescription': {
            'type': 'offer',
            'sdp': microphoneOffer.description.sdp,
          },
          'tracks': [
            {'location': 'local', 'mid': mid, 'trackName': trackName},
          ],
        },
        publishTogether
            ? (elapsed) {
                publishTokenMs = elapsed;
              }
            : null,
        publishTogether
            ? (headersMs, bodyMs) {
                publishHeadersMs = headersMs;
                publishBodyMs = bodyMs;
              }
            : null,
      );
      if (!_active(intent)) {
        await _teardown();
        return;
      }
      _checkSignalling(res);
      if (publishTogether) {
        workerPublish = VoicePublishTimings.fromJson(res['publishTimingMs']);
        workerPublishRoute = VoiceIceTimings.fromJson(
          res['publishRouteTimingMs'],
        );
        final session = res['sessionId'];
        if (session is! String ||
            !RegExp(r'^[A-Za-z0-9_-]{1,256}$').hasMatch(session)) {
          throw StateError('Voice session is unavailable');
        }
        _sessionId = session;
      }
      final answer = res['sessionDescription'] as Map<String, dynamic>;
      final applyingAnswer = Stopwatch()..start();
      await pc.setRemoteDescription(
        RTCSessionDescription(answer['sdp'] as String, 'answer'),
      );
      applyingAnswer.stop();
      answerApplicationMs = applyingAnswer.elapsedMilliseconds;

      if (!_active(intent)) {
        await _teardown();
        return;
      }

      publishDone = started.elapsedMilliseconds;
      signallingDone = true;
      measureConnection();
      status.value = VoiceStatus.live;
      _announce();
      await _syncPulls();
    } catch (e) {
      started.stop();
      _prepared = null;
      _recordQuotaFailure(e, active: _active(intent));
      if (_active(intent) && status.value == VoiceStatus.live) {
        announce(Outgoing.voiceLeave());
      }
      lastJoinMs = null;
      _lastJoinTimings = null;
      _recovery = null;
      status.value = VoiceStatus.failed;
      await _teardown();
      rethrow;
    }
  });

  Future<_MicrophoneOffer?> _microphoneOffer(
    RTCPeerConnection pc,
    int intent,
    void Function(int, bool) recordGathering, {
    required bool readTransceivers,
  }) async {
    final gathered = Completer<void>();
    pc.onIceGatheringState = (state) {
      if (state == RTCIceGatheringState.RTCIceGatheringStateComplete &&
          !gathered.isCompleted) {
        gathered.complete();
      }
    };
    // A public address is all the media service needs from this phone. One
    // unreachable STUN port otherwise holds up every join for the full wait.
    pc.onIceCandidate = (candidate) {
      final type = candidate.candidate ?? '';
      if ((type.contains(' typ srflx') || type.contains(' typ relay')) &&
          !gathered.isCompleted) {
        gathered.complete();
      }
    };
    try {
      final offer = await pc.createOffer();
      if (!_active(intent)) return null;
      await pc.setLocalDescription(offer);
      if (!_active(intent)) return null;
      Future<void> waitForGathering() async {
        // Send the current SDP including gathered candidates. A blocked
        // STUN address must not hold up the join indefinitely.
        var timedOut = false;
        final waiting = Stopwatch()..start();
        if (!gathered.isCompleted &&
            pc.iceGatheringState !=
                RTCIceGatheringState.RTCIceGatheringStateComplete) {
          await gathered.future.timeout(
            const Duration(milliseconds: 500),
            onTimeout: () {
              timedOut = true;
            },
          );
        }
        waiting.stop();
        recordGathering(waiting.elapsedMilliseconds, timedOut);
      }

      // setLocalDescription assigns the sender's MID. Read the native
      // snapshot during gathering, joining both futures even on failure.
      List<RTCRtpTransceiver>? transceivers;
      await Future.wait<void>([
        waitForGathering(),
        if (readTransceivers)
          pc.getTransceivers().then((value) {
            transceivers = value;
          }),
      ]);
      if (!_active(intent)) return null;
      final local = await pc.getLocalDescription();
      if (local == null || local.type != 'offer' || (local.sdp ?? '').isEmpty) {
        throw StateError('Missing local microphone offer');
      }
      return (description: local, transceivers: transceivers);
    } finally {
      pc.onIceGatheringState = null;
      pc.onIceCandidate = null;
    }
  }

  @override
  Future<void> leave() {
    _wantsVoice = false;
    _hourlyLimitReached = false;
    _hourlyRetryAt = null;
    _recovery = null;
    _intent++;
    // A pending publish or pull can hold the signalling queue for seconds.
    // Start stopping capture now. Teardown waits for this same release.
    _stopCapture();
    return _serial(() async {
      if (status.value == VoiceStatus.off) return;
      announce(Outgoing.voiceLeave());
      await _teardown();
      status.value = VoiceStatus.off;
    });
  }

  @override
  Future<void> setMuted(bool value) async {
    if (_disposed) return;
    muted.value = value;
    _mic?.getAudioTracks().forEach(
      (t) => t.enabled = _wantsVoice && !_disposed && !value,
    );
    if (status.value == VoiceStatus.live) _announce();
  }

  @override
  void updatePeers(List<VoicePeer> peers) {
    _peers = peers;
    if (status.value != VoiceStatus.live) return;
    final intent = _intent;
    unawaited(
      _serial(() async {
        if (!_active(intent) || status.value != VoiceStatus.live) return;
        try {
          await _syncPulls();
        } catch (e) {
          // Peer updates are fire-and-forget. A failed negotiation must release
          // capture and expose manual retry instead of leaving a silent live call.
          debugPrint('voice: peer update failed (${e.runtimeType})');
          if (!_active(intent)) return;
          announce(Outgoing.voiceLeave());
          _recordQuotaFailure(e, active: true);
          lastJoinMs = null;
          _lastJoinTimings = null;
          lastRecoveryMs = null;
          _recovery = null;
          await _teardown();
          status.value = VoiceStatus.failed;
        }
      }),
    );
  }

  /// After a socket reconnect the server has forgotten us; say it again.
  void reannounce() {
    if (status.value == VoiceStatus.live) _announce();
  }

  void _announce() {
    final sessionId = _sessionId;
    if (sessionId == null || !_wantsVoice || _disposed) return;
    announce(
      Outgoing.voice(
        sessionId: sessionId,
        track: trackName,
        muted: muted.value,
      ),
    );
  }

  // The signalling proxy can return an HTTP success with a rejected operation
  // or track. Keep provider details out of exceptions shown by the app.
  static void _checkSignalling(Map<String, dynamic> result) {
    final tracks = result['tracks'] as List?;
    if (result['errorCode'] != null ||
        (tracks != null && tracks.any((t) => t['errorCode'] != null))) {
      throw StateError('Voice signalling failed');
    }
  }

  Future<void> _syncPulls() async {
    final pc = _pc;
    if (pc == null) return;
    final intent = _intent;
    final plan = planPulls(
      pulling: _pulling.keys,
      peers: _peers,
      mySessionId: _sessionId,
    );
    if (plan.isEmpty) return;

    if (plan.close.isNotEmpty) {
      final mids = [for (final k in plan.close) _pulling.remove(k)!];
      final transceivers = await pc.getTransceivers();
      if (!_active(intent)) return;
      for (final t in transceivers) {
        if (mids.contains(t.mid)) {
          await t.setDirection(TransceiverDirection.Inactive);
          if (!_active(intent)) return;
        }
      }
      final offer = await pc.createOffer();
      if (!_active(intent)) return;
      await pc.setLocalDescription(offer);
      if (!_active(intent)) return;
      final res = await _signal('close', {
        'sessionId': _sessionId,
        'mids': mids,
        'force': false,
        'sessionDescription': {'type': 'offer', 'sdp': offer.sdp},
      });
      if (!_active(intent)) return;
      final answer = res['sessionDescription'] as Map<String, dynamic>?;
      if (answer != null) {
        await pc.setRemoteDescription(
          RTCSessionDescription(answer['sdp'] as String, 'answer'),
        );
      }
    }

    var pending = plan.pull;
    // A track can disappear between the roster event and the SFU response.
    // Retry just the missing, still-advertised tracks once.
    for (var attempt = 0; attempt < 2 && pending.isNotEmpty; attempt++) {
      if (!_active(intent)) return;
      final res = await _signal('tracks', {
        'sessionId': _sessionId,
        'tracks': [
          for (final p in pending)
            {
              'location': 'remote',
              'sessionId': p.sessionId,
              'trackName': p.track,
            },
        ],
      });
      // A late pull must not start another negotiation after cancellation.
      if (!_active(intent)) return;
      if (res['errorCode'] != null) throw StateError('Voice pull failed');
      final received = <String, String>{};
      for (final t in (res['tracks'] as List? ?? const [])) {
        final m = t as Map<String, dynamic>;
        final mid = m['mid'];
        if (m['errorCode'] != null || mid is! String || mid.isEmpty) continue;
        final key = '${m['sessionId']}/${m['trackName']}';
        if (pending.any((p) => p.key == key)) received[key] = mid;
      }
      if (res['requiresImmediateRenegotiation'] == true) {
        final offer = res['sessionDescription'] as Map<String, dynamic>;
        await pc.setRemoteDescription(
          RTCSessionDescription(offer['sdp'] as String, 'offer'),
        );
        if (!_active(intent)) return;
        final answer = await pc.createAnswer();
        if (!_active(intent)) return;
        await pc.setLocalDescription(answer);
        if (!_active(intent)) return;
        final result = await _signal('renegotiate', {
          'sessionId': _sessionId,
          'sessionDescription': {'type': 'answer', 'sdp': answer.sdp},
        });
        _checkSignalling(result);
      }
      if (!_active(intent)) return;
      _pulling.addAll(received);
      final wanted = _peers.map((p) => p.key).toSet();
      pending = [
        for (final p in pending)
          if (wanted.contains(p.key) && !_pulling.containsKey(p.key)) p,
      ];
    }
    // Keep working audio if only a subset of the room failed to subscribe.
    if (pending.isNotEmpty && !_peers.any((p) => _pulling.containsKey(p.key))) {
      throw StateError('No remote microphone could be subscribed');
    }
  }

  /// The connection died (e.g. Wi-Fi to 4G): start a fresh session.
  Future<void> _restart(int intent) async {
    try {
      await _serial(() async {
        if (!_active(intent)) return;
        announce(Outgoing.voiceLeave());
        await _teardown();
        status.value = VoiceStatus.off;
      });
      if (_active(intent)) await _join(intent);
    } catch (_) {
      // This runs from an unawaited connection callback. Signalling can be
      // unavailable or rate limited; leave a failed state for manual retry.
      // The serial queue already logs the error.
      if (_active(intent)) {
        _recovery = null;
        status.value = VoiceStatus.failed;
      }
    }
  }

  Future<void> _configureAudio() async {
    if (WebRTC.platformIsIOS) {
      await Helper.setAppleAudioIOMode(
        AppleAudioIOMode.localAndRemote,
        preferSpeakerOutput: true,
      );
    } else if (defaultTargetPlatform == TargetPlatform.android) {
      // The plugin already prefers Bluetooth, then wired, then the speaker, and
      // follows changes. Choosing a device here pins the speaker, because the
      // first call runs before Android has listed any headphones.
      await Helper.setAndroidAudioConfiguration(androidAudioConfiguration);
    }
  }

  /// The voice that put Android in call mode, across rooms.
  static CloudflareVoice? _callModeOwner;

  /// Only after capture: the plugin has saved the earlier mode by then, and
  /// would otherwise restore call mode when voice ends.
  void _startCallMode() {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    _callModeOwner = this;
    _setCallMode(true);
  }

  /// Only after the plugin has restored its saved mode, so this has the last
  /// word. A newer room's call keeps the mode.
  void _endCallMode() {
    if (!identical(_callModeOwner, this)) return;
    _callModeOwner = null;
    _setCallMode(false);
  }

  static void _setCallMode(bool on) {
    unawaited(
      const MethodChannel('app.watchparty/voice_call')
          .invokeMethod<void>('callMode', on)
          .catchError((Object e) {
            debugPrint('voice: call mode failed (${e.runtimeType})');
          }),
    );
  }

  void _stopCapture() {
    final mic = _mic;
    if (mic == null) return;
    _mic = null;
    _micRelease = _releaseCapture(mic);
  }

  Future<void> _releaseCapture(MediaStream mic) async {
    // Silence capture before awaiting native release, including join failures.
    for (final t in mic.getTracks()) {
      try {
        if (t.enabled) t.enabled = false;
      } catch (e) {
        debugPrint('voice: track disable failed (${e.runtimeType})');
      }
    }
    for (final t in mic.getTracks()) {
      try {
        await t.stop();
      } catch (e) {
        // One native failure must not prevent releasing the other tracks.
        debugPrint('voice: track cleanup failed (${e.runtimeType})');
      }
    }
    try {
      await mic.dispose();
    } catch (e) {
      debugPrint('voice: stream cleanup failed (${e.runtimeType})');
    }
  }

  Future<void> _teardown() async {
    final pc = _pc;
    _pc = null;
    _pulling.clear();
    _sessionId = null;
    _stopCapture();
    await _micRelease;
    _micRelease = null;
    try {
      await pc?.close();
    } catch (e) {
      debugPrint('voice: peer cleanup failed (${e.runtimeType})');
    }
    try {
      // Only this gives Android its audio routing back, and only once no peer
      // is left. Joins wait for it, so it can't undo a newer call's routing.
      await pc?.dispose();
    } catch (e) {
      debugPrint('voice: peer disposal failed (${e.runtimeType})');
    }
    _endCallMode();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await leave();
    status.dispose();
    muted.dispose();
  }
}
