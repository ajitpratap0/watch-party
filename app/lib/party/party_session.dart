import 'dart:async';

import 'package:flutter/foundation.dart';

import '../sync/party_client.dart';
import '../sync/protocol.dart';

/// UI-facing view of one party: playback state, members, host, chat.
class PartySession extends ChangeNotifier {
  PartySession(this.code, this.client) {
    _subs.add(client.messages.listen(_onMessage));
    _subs.add(
      client.status.listen((s) {
        status = s;
        if (client.roomFull) roomFull = true;
        notifyListeners();
      }),
    );
    client.start();
  }

  final String code;
  final PartyClient client;
  final _subs = <StreamSubscription<dynamic>>[];

  ConnectionStatus status = ConnectionStatus.connecting;
  Member? me;
  String? hostId;
  List<Member> members = const [];
  PlaybackState state = PlaybackState.empty;

  /// Who made the last playback change (user id).
  String? lastChangeBy;
  final List<ChatMessage> chat = [];

  /// Members in voice (including this one, once it has joined).
  List<VoicePeer> voicePeers = const [];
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
    switch (m) {
      case Welcome():
        // The server re-sends who is in voice right after this.
        voicePeers = const [];
        me = m.you;
        hostId = m.host;
        members = m.members;
        _setState(m.state, by: null);
      case StateUpdate():
        _setState(m.state, by: m.by);
      case MembersUpdate():
        members = m.members;
        hostId = m.host;
      case ChatReceived():
        chat.add(m.message);
        if (chat.length > 200) chat.removeAt(0);
      case ServerError():
        lastError = m.message;
        if (m.code == ErrorCodes.roomFull) roomFull = true;
      case ReactionReceived():
        return; // shown by the room's overlay, straight off [reactions]
      case VoiceUpdate():
        voicePeers = m.peers;
      case Pong():
        return; // handled by the client's clock
    }
    notifyListeners();
  }

  void _setState(PlaybackState s, {required String? by}) {
    // Ignore anything older than what we have (can happen around reconnects).
    if (s.version < state.version && by != null) return;
    state = s;
    lastChangeBy = by;
    _stateChanges.add(s);
  }

  // --- host controls -------------------------------------------------------
  void load(String mediaId) => client.send(Outgoing.load(mediaId));
  void play(double pos) => client.send(Outgoing.play(pos, _at));
  void pause(double pos) => client.send(Outgoing.pause(pos, _at));
  void seek(double pos) => client.send(Outgoing.seek(pos, _at));
  void heartbeat(double pos, bool playing) =>
      client.send(Outgoing.heartbeat(pos, playing, _at));
  void handOver(String userId) => client.send(Outgoing.handOver(userId));
  void announceVoice(String? session, String? track) =>
      client.send(Outgoing.voice(session, track));

  /// Send a quick reaction (one of [reactions]) to everyone.
  void react(String emoji) => client.send(Outgoing.react(emoji));

  void sendChat(String text) {
    final t = text.trim();
    if (t.isNotEmpty) client.send(Outgoing.chat(t));
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _stateChanges.close();
    client.close();
    super.dispose();
  }
}
