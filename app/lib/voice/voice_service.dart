import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../api/api_client.dart';
import '../party/party_session.dart';
import '../sync/party_client.dart';
import 'sdp.dart';

/// Party voice through Cloudflare Realtime (prototype).
///
/// Each member publishes one mic track to their own Realtime session and
/// pulls every other member's track into the same peer connection. Who is in
/// voice, and where to pull from, travels over the party socket.
class VoiceService extends ChangeNotifier {
  VoiceService({required this.api, required this.session}) {
    session.addListener(_onSession);
  }

  final ApiClient api;
  final PartySession session;

  bool joined = false;
  bool muted = false;
  bool busy = false;
  String? error;

  RTCPeerConnection? _pc;
  MediaStream? _mic;
  String? _sessionId;
  String? _track;
  final _pulled = <String>{};
  Future<void> _queue = Future.value();
  ConnectionStatus? _lastStatus;

  /// Members other than us who are in voice.
  int get othersInVoice =>
      session.voicePeers.where((p) => p.userId != session.me?.id).length;

  Future<void> join() async {
    if (joined || busy) return;
    error = null;
    _set(busy: true);
    try {
      final me = session.me;
      if (me == null) throw StateError('Not connected to the room yet');
      _mic = await navigator.mediaDevices.getUserMedia({
        'audio': true,
        'video': false,
      });
      final pc = await createPeerConnection({
        'iceServers': [
          {'urls': 'stun:stun.cloudflare.com:3478'},
        ],
        'bundlePolicy': 'max-bundle',
        'sdpSemantics': 'unified-plan',
      });
      _pc = pc;
      await pc.addTransceiver(
        track: _mic!.getAudioTracks().first,
        kind: RTCRtpMediaType.RTCRtpMediaTypeAudio,
        init: RTCRtpTransceiverInit(
          direction: TransceiverDirection.SendOnly,
          streams: [_mic!],
        ),
      );
      final offer = await pc.createOffer();
      await pc.setLocalDescription(offer);
      final mid = audioMidOf(offer.sdp ?? '');
      if (mid == null) throw StateError('No audio section in the offer');

      final sid = await api.createVoiceSession(session.code);
      final track = 'mic-${me.id}';
      final res = await api.voiceTracks(session.code, sid, {
        'sessionDescription': {'type': 'offer', 'sdp': offer.sdp},
        'tracks': [
          {'location': 'local', 'mid': mid, 'trackName': track},
        ],
      });
      final answer = res['sessionDescription'] as Map<String, dynamic>?;
      if (answer == null) throw StateError('Voice server sent no answer');
      await pc.setRemoteDescription(
        RTCSessionDescription(answer['sdp'] as String, 'answer'),
      );
      _sessionId = sid;
      _track = track;
      joined = true;
      session.announceVoice(sid, track);
      _pullNewPeers();
    } catch (e) {
      error = 'Voice failed: $e';
      await _teardown();
    } finally {
      _set(busy: false);
    }
  }

  Future<void> leave() async {
    if (!joined) return;
    session.announceVoice(null, null);
    await _teardown();
    _set();
  }

  void toggleMute() {
    muted = !muted;
    for (final t in _mic?.getAudioTracks() ?? const <MediaStreamTrack>[]) {
      t.enabled = !muted;
    }
    _set();
  }

  void _onSession() {
    // After the party socket reconnects, the room has forgotten our mic.
    final status = session.status;
    if (joined &&
        status == ConnectionStatus.connected &&
        _lastStatus != ConnectionStatus.connected) {
      session.announceVoice(_sessionId, _track);
    }
    _lastStatus = status;
    if (joined) _pullNewPeers();
    notifyListeners();
  }

  /// Pull each new peer's mic, one negotiation at a time.
  void _pullNewPeers() {
    final sid = _sessionId;
    if (sid == null) return;
    for (final peer in session.voicePeers) {
      if (peer.userId == session.me?.id) continue;
      final key = '${peer.session}/${peer.track}';
      if (!_pulled.add(key)) continue;
      _queue = _queue.then((_) async {
        final pc = _pc;
        if (pc == null) return;
        try {
          final res = await api.voiceTracks(session.code, sid, {
            'tracks': [
              {
                'location': 'remote',
                'sessionId': peer.session,
                'trackName': peer.track,
              },
            ],
          });
          final offer = res['sessionDescription'] as Map<String, dynamic>?;
          if (res['requiresImmediateRenegotiation'] == true && offer != null) {
            await pc.setRemoteDescription(
              RTCSessionDescription(offer['sdp'] as String, 'offer'),
            );
            final answer = await pc.createAnswer();
            await pc.setLocalDescription(answer);
            await api.voiceRenegotiate(session.code, sid, {
              'sessionDescription': {'type': 'answer', 'sdp': answer.sdp},
            });
          }
        } catch (e) {
          _pulled.remove(key);
          error = 'Couldn’t hear a friend: $e';
          notifyListeners();
        }
      });
    }
  }

  Future<void> _teardown() async {
    joined = false;
    muted = false;
    _sessionId = null;
    _track = null;
    _pulled.clear();
    final pc = _pc;
    final mic = _mic;
    _pc = null;
    _mic = null;
    await pc?.close();
    for (final t in mic?.getTracks() ?? const <MediaStreamTrack>[]) {
      await t.stop();
    }
    await mic?.dispose();
  }

  void _set({bool? busy, String? error}) {
    if (busy != null) this.busy = busy;
    if (error != null) this.error = error;
    notifyListeners();
  }

  @override
  void dispose() {
    session.removeListener(_onSession);
    unawaited(_teardown());
    super.dispose();
  }
}
