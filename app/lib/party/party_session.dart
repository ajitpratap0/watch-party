import 'dart:async';

import 'package:flutter/foundation.dart';

import '../sync/party_client.dart';
import '../sync/protocol.dart';
import '../voice/voice_service.dart';
import 'room_chat.dart';

/// A viewer's manual offset survives play/pause at the same position.
/// Heartbeats can also rebase the clock without changing the position.
bool sameCompanionPosition(PlaybackState a, PlaybackState b, int now) {
  if (a.mediaId != b.mediaId ||
      a.mediaTitle != b.mediaTitle ||
      a.rate != b.rate) {
    return false;
  }
  if (a.countdownRemaining(now) > 0 || b.countdownRemaining(now) > 0) {
    return a.playing == b.playing &&
        a.refTime == b.refTime &&
        a.position == b.position;
  }
  final at = a.refTime > b.refTime ? a.refTime : b.refTime;
  // Permit floating point rounding when equivalent snapshots rebase time.
  return (a.expectedPosition(at) - b.expectedPosition(at)).abs() < 0.000001;
}

/// UI-facing view of one party: playback state, members, host, chat.
class PartySession extends ChangeNotifier {
  PartySession(
    this.code,
    this.client, {
    this._chatOn = true,
    this._voiceOn = true,
    this.isCurrent,
  }) {
    _subs.add(client.messages.listen(_onMessage));
    _subs.add(
      client.status.listen((s) {
        if (!_active) return;
        status = s;
        if (s != ConnectionStatus.connected) {
          _welcomed = false;
          _clockReadyNotified = false;
        }
        if (client.roomFull) roomFull = true;
        notifyListeners();
      }),
    );
    client.start();
  }

  final String code;
  final PartyClient client;
  final bool Function()? isCurrent;
  bool _disposed = false;
  bool get _active => !_disposed && isCurrent?.call() != false;
  final _subs = <StreamSubscription<dynamic>>[];

  ConnectionStatus status = ConnectionStatus.connecting;
  bool _welcomed = false;
  bool _clockReadyNotified = false;

  /// Keep the last room visible while reconnecting, but wait for a new
  /// membership snapshot before accepting input. A write can fail before
  /// the client's asynchronous status notification reaches this session.
  bool get ready =>
      _active &&
      status == ConnectionStatus.connected &&
      client.currentStatus == ConnectionStatus.connected &&
      _welcomed &&
      !roomFull;

  Member? me;
  String? hostId;
  List<Member> members = const [];

  // Start with the preview settings, then follow each socket welcome.
  String? _appId;
  bool _chatOn;
  bool _voiceOn;
  String? get appId => _appId;
  bool get chatOn => _chatOn;
  bool get voiceOn => _voiceOn;

  /// Phones publishing their mic right now.
  List<VoicePeer> voicePeers = const [];

  /// Set by the screen once voice is wired up.
  CloudflareVoice? voice;
  PlaybackState state = PlaybackState.empty;

  /// Who made the last playback change (user id).
  String? lastChangeBy;
  final roomChat = RoomChat();
  List<ChatMessage> get chat => roomChat.messages;

  /// Companion mode: each member's latest "I'm at" report, by user id.
  final Map<String, PositionReport> positionReports = {};
  final Map<String, PlaybackState> _reportClocks = {};

  /// Keep the clock that was current when this observation arrived.
  PlaybackState clockForReport(PositionReport report) =>
      identical(positionReports[report.from], report)
      ? (_reportClocks[report.from] ?? state)
      : state;

  String? lastError;

  /// The server turned us away: the party already has [maxMembers] people.
  bool roomFull = false;

  /// Reactions from everyone in the room, as they arrive.
  Stream<ReactionReceived> get reactions => client.reactions;

  final _stateChanges = StreamController<PlaybackState>.broadcast();

  /// Fires on every room playback change (welcome or update).
  Stream<PlaybackState> get stateChanges => _stateChanges.stream;

  bool get isHost => me != null && me!.id == hostId;
  int serverNow() => client.serverNow();

  /// True once a ping/pong has measured this device's clock offset. Until
  /// then [serverNow] is just the local clock and positions can't be trusted.
  bool get clockReady => client.clock.hasEstimate;

  /// Server time to stamp on a host report, when the clock is known.
  int? get _at => clockReady ? serverNow() : null;

  void _onMessage(ServerMessage m) {
    if (!_active) return;
    switch (m) {
      case Welcome():
        _welcomed = true;
        me = m.you;
        hostId = m.host;
        members = m.members;
        _prunePositionReports();
        _appId = m.appId ?? _appId;
        _chatOn = m.chatOn ?? _chatOn;
        _voiceOn = m.voiceOn ?? _voiceOn;
        if (!chatOn) roomChat.clear();
        if (voiceOn) {
          voicePeers = m.voice;
          voice?.updatePeers(voicePeers);
          // The server forgot our mic when the previous socket closed.
          voice?.reannounce();
        } else {
          voicePeers = const [];
          unawaited(voice?.leave());
        }
        _setState(m.state, by: null);
      case StateUpdate():
        _setState(m.state, by: m.by);
      case MembersUpdate():
        members = m.members;
        _prunePositionReports();
        hostId = m.host;
      case ChatReceived():
        if (!chatOn) return;
        roomChat.add(m.message);
        return;
      case ReactionReceived():
        return; // shown by the room's overlay, straight off [reactions]
      case VoiceUpdate():
        if (!voiceOn) return;
        voicePeers = m.peers;
        voice?.updatePeers(voicePeers);
      case ServerError():
        lastError = m.message;
        if (m.code == ErrorCodes.roomFull) roomFull = true;
      case PositionReport():
        positionReports[m.from] = m;
        _reportClocks[m.from] = state;
      case Pong():
        // The client calibrates before publishing this message. Refresh input
        // and sync status once per connection, without rebuilding on every ping.
        if (!clockReady || _clockReadyNotified) return;
        _clockReadyNotified = true;
    }
    notifyListeners();
  }

  void _setState(PlaybackState s, {required String? by}) {
    // Ignore anything older than what we have (can happen around reconnects).
    if (s.version < state.version && by != null) return;
    // Other people's reports describe the clock before a pause or seek.
    if (state.playing != s.playing ||
        !sameCompanionPosition(state, s, serverNow())) {
      positionReports.clear();
      _reportClocks.clear();
    }
    state = s;
    lastChangeBy = by;
    _stateChanges.add(s);
  }

  void _prunePositionReports() {
    final present = members.map((member) => member.id).toSet();
    positionReports.removeWhere((id, _) => !present.contains(id));
    _reportClocks.removeWhere((id, _) => !present.contains(id));
  }

  // --- host controls -------------------------------------------------------
  void load(String mediaId, {String? title}) =>
      sendRaw(Outgoing.load(mediaId, title: title));
  void countdown([double? pos]) => sendRaw(Outgoing.countdown(pos));

  /// Companion mode, anyone: "I'm at [pos]".
  void reportPosition(double pos) => sendRaw(Outgoing.at(pos));
  void play(double pos) => sendRaw(Outgoing.play(pos, _at));
  void pause(double pos) => sendRaw(Outgoing.pause(pos, _at));
  void seek(double pos) => sendRaw(Outgoing.seek(pos, _at));
  void heartbeat(double pos, bool playing) =>
      sendRaw(Outgoing.heartbeat(pos, playing, _at));
  void handOver(String userId) => sendRaw(Outgoing.handOver(userId));

  void sendRaw(Map<String, Object?> message) {
    if (_active) client.send(message);
  }

  /// Send a quick reaction (one of [reactions]) to everyone.
  void react(String emoji) => sendRaw(Outgoing.react(emoji));

  void sendChat(String text) {
    if (!chatOn) return;
    final t = text.trim();
    if (ready && t.isNotEmpty && t.length <= maxChatLength) {
      sendRaw(Outgoing.chat(t));
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    status = ConnectionStatus.closed;
    for (final s in _subs) {
      s.cancel();
    }
    _stateChanges.close();
    roomChat.dispose();
    client.close();
    super.dispose();
  }
}
