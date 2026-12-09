import 'dart:async';

import 'package:flutter/foundation.dart';

import '../sync/party_client.dart';
import '../sync/protocol.dart';
import '../voice/voice_service.dart';

/// UI-facing view of one party: playback state, members, host, chat.
class PartySession extends ChangeNotifier {
  PartySession(this.code, this.client) {
    _subs.add(client.messages.listen(_onMessage));
    _subs.add(
      client.status.listen((s) {
        status = s;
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

  /// Phones publishing their mic right now.
  List<VoicePeer> voicePeers = const [];

  /// Set by the screen once voice is wired up.
  CloudflareVoice? voice;
  PlaybackState state = PlaybackState.empty;

  /// Who made the last playback change (user id).
  String? lastChangeBy;
  final List<ChatMessage> chat = [];
  String? lastError;

  final _stateChanges = StreamController<PlaybackState>.broadcast();

  /// Fires on every room playback change (welcome or update).
  Stream<PlaybackState> get stateChanges => _stateChanges.stream;

  bool get isHost => me != null && me!.id == hostId;
  int serverNow() => client.serverNow();

  void _onMessage(ServerMessage m) {
    switch (m) {
      case Welcome():
        me = m.you;
        hostId = m.host;
        members = m.members;
        voicePeers = m.voice;
        voice?.updatePeers(voicePeers);
        // A reconnect is a new socket: the server forgot our mic.
        voice?.reannounce();
        _setState(m.state, by: null);
      case StateUpdate():
        _setState(m.state, by: m.by);
      case MembersUpdate():
        members = m.members;
        hostId = m.host;
      case ChatReceived():
        chat.add(m.message);
        if (chat.length > 200) chat.removeAt(0);
      case VoiceUpdate():
        voicePeers = m.peers;
        voice?.updatePeers(voicePeers);
      case ServerError():
        lastError = m.message;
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
  void play(double pos) => client.send(Outgoing.play(pos));
  void pause(double pos) => client.send(Outgoing.pause(pos));
  void seek(double pos) => client.send(Outgoing.seek(pos));
  void heartbeat(double pos, bool playing) =>
      client.send(Outgoing.heartbeat(pos, playing));
  void handOver(String userId) => client.send(Outgoing.handOver(userId));

  void sendRaw(Map<String, Object?> message) => client.send(message);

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
