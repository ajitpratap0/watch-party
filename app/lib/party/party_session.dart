import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../api/api_client.dart';
import '../apps/companion.dart';
import '../sync/party_client.dart';
import '../sync/protocol.dart';
import '../voice/voice_service.dart';
import 'room_chat.dart';
import 'spoiler_guard.dart';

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
          _clearWatch();
          _clockReadyNotified = false;
          _dropVoiceCalls();
        }
        if (client.roomFull) {
          // This socket won't be back, so the call must not outlive it.
          roomFull = true;
          unawaited(voice?.leave());
        }
        _close(client.closure);
        notifyListeners();
      }),
    );
    client.start();
  }

  final String code;
  final PartyClient client;
  final bool Function()? isCurrent;
  bool _disposed = false;

  /// Completes when the socket has closed, once disposed.
  Future<void> closed = Future.value();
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
      !roomFull &&
      closure == null;

  Member? me;
  String? hostId;

  /// Who made the room; null until a server that says so welcomes us.
  String? creatorId;
  List<Member> members = const [];

  // Start with the preview settings, then follow each socket welcome.
  String? _appId;
  bool _chatOn;
  bool _voiceOn;
  String? get appId => _appId;
  bool get chatOn => _chatOn;
  bool get voiceOn => _voiceOn;

  // The capability belongs to this socket, even if a Netflix title is
  // loaded after welcome. Don't fall back to unversioned actions offline.
  bool _watchEnabled = false;
  bool get _netflix => state.mediaId?.startsWith('nf:') == true;
  bool get watchTogether => ready && _watchEnabled && _netflix;

  List<WatchReadiness> _readiness = [];
  List<PauseRequest> _requests = [];
  Timer? _watchExpiry;

  // A socket may have its first snapshot before the first pong. Hold on
  // to it, but never show expired signals based on an uncalibrated clock.
  Map<String, String> get watchReadiness {
    if (!watchTogether || !clockReady) return const {};
    final now = serverNow();
    return {
      for (final item in _readiness)
        if (item.expiresAt > now) item.from: item.status,
    };
  }

  List<PauseRequest> get pauseRequests {
    if (!watchTogether || !clockReady) return const [];
    final now = serverNow();
    return [
      for (final r in _requests)
        if (r.expiresAt > now) r,
    ];
  }

  void _clearWatch() {
    _watchExpiry?.cancel();
    _readiness.clear();
    _requests.clear();
  }

  // Ad holds: the server pauses the room while someone's YouTube shows an ad.
  bool _canHold = false;
  RoomHold? _hold;

  /// This connection's server can hold the room.
  bool get canHold => ready && _canHold;

  /// User ids the paused room is waiting for; empty when it isn't on hold.
  List<String> get heldFor {
    final hold = _hold;
    return hold != null && hold.version == state.version && !state.playing
        ? hold.from
        : const [];
  }

  bool get held => heldFor.isNotEmpty;

  void askToHold({double? position}) {
    if (canHold) sendRaw(Outgoing.hold(state.version, pos: position));
  }

  void holdDone({double? position}) {
    if (canHold) sendRaw(Outgoing.holdDone(pos: position, at: _at));
  }

  // Live matches: every screen has its own delay, so there is no room clock.
  bool _canMatch = false;
  MatchUpdate _match = const MatchUpdate();
  late final _guard = SpoilerGuard(now: serverNow, release: _release);

  /// The room is on a live match and its server can keep people's delays.
  bool get isMatch => _canMatch && isLiveMatch(state.mediaId);

  /// Seconds behind the earliest screen, by user id. Missing means not set.
  Map<String, double> get matchDelays => isMatch ? _match.delays : const {};
  double? get myDelay => matchDelays[me?.id];

  LineUp? get lineUp {
    final line = _match.line;
    return isMatch && line != null && line.until > serverNow() ? line : null;
  }

  /// How long the slowest wait for chat or a reaction can be right now.
  double get longestWait => [
    for (final m in members)
      if (m.id != me?.id) spoilerWait(myDelay, matchDelays[m.id]),
  ].fold(0, (a, b) => a > b ? a : b);

  void setMyDelay(double? seconds) {
    if (!ready || !isMatch) return;
    sendRaw(Outgoing.matchDelay(seconds));
  }

  void startLineUp(int over) {
    if (ready && isMatch) sendRaw(Outgoing.lineUp(over));
  }

  void tapLineUp() {
    if (lineUp case final line? when ready) {
      sendRaw(Outgoing.lineUpTap(line.id, _at));
    }
  }

  void stopLineUp() {
    if (lineUp case final line? when ready) {
      sendRaw(Outgoing.lineUpStop(line.id));
    }
  }

  void _guarded(ServerMessage message, String from, {int? at}) => from == me?.id
      ? _release(message)
      : _guard.add(message, from, matchDelays[from], at: at);

  void _release(ServerMessage message) {
    if (!_active) return;
    switch (message) {
      case ChatReceived(message: final m, :final replayed):
        // Shown when it lands here, so a held message is still the newest.
        final late = serverNow();
        roomChat.add(
          isMatch && !replayed && m.from.id != me?.id && late - m.at >= 2000
              ? ChatMessage(id: m.id, from: m.from, text: m.text, at: late)
              : m,
        );
      case final ReactionReceived reaction:
        _reactions.add(reaction);
      default:
    }
  }

  bool get _hostPresent => members.any((member) => member.id == hostId);

  void _pruneWatch() {
    _watchExpiry?.cancel();
    if (_readiness.isEmpty && _requests.isEmpty) return;
    final present = members.map((m) => m.id).toSet();
    final now = clockReady ? serverNow() : null;
    bool remove(String from, int expiresAt) =>
        !present.contains(from) || (now != null && expiresAt <= now);
    _readiness.removeWhere((r) => remove(r.from, r.expiresAt));
    _requests.removeWhere(
      (r) => !present.contains(hostId) || remove(r.from, r.expiresAt),
    );
    if (now == null) return;
    // Also rebuild an open roster with no clock tick of its own.
    final deadlines = [
      for (final r in _readiness) r.expiresAt,
      for (final r in _requests) r.expiresAt,
    ];
    if (deadlines.isEmpty) return;
    final next = deadlines.reduce((a, b) => a < b ? a : b);
    _watchExpiry = Timer(Duration(milliseconds: next - now), () {
      if (!watchTogether) return;
      _pruneWatch();
      notifyListeners();
    });
  }

  /// Phones publishing their mic right now.
  List<VoicePeer> voicePeers = const [];

  // Voice signalling over this socket: no new connection, sign-in check or
  // room lookup, which together cost about half a second per call.
  bool _voiceCalls = false;
  int _voiceCallId = 0;
  final _pendingCalls = <int, Completer<Map<String, dynamic>>>{};

  /// Null when this socket can't be trusted to answer; use HTTP instead.
  /// Fails with [VoiceSocketLost] if the socket drops before the answer.
  Future<Map<String, dynamic>>? voiceCall(
    String op,
    Map<String, Object?> body,
  ) {
    if (!ready || !_voiceCalls || !client.responsive) return null;
    final id = ++_voiceCallId;
    final reply = _pendingCalls[id] = Completer();
    sendRaw(Outgoing.voiceCall(id, op, body));
    return reply.future
        .timeout(voiceCallTimeout, onTimeout: () => throw ApiTimeoutException())
        .whenComplete(() => _pendingCalls.remove(id));
  }

  static const voiceCallTimeout = Duration(seconds: 8);

  void _dropVoiceCalls() {
    final lost = [..._pendingCalls.values];
    _pendingCalls.clear();
    for (final call in lost) {
      call.completeError(const VoiceSocketLost());
    }
  }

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

  /// Server time of the latest thing heard from the room.
  int? _heardAt;

  /// When this phone last returned after a silence long enough to lose chat.
  /// Null while the room could replay everything said meanwhile.
  int? chatGapAt;

  /// Pongs arrive every five seconds, so a brief drop stays below this.
  static const chatGapMs = 8000;

  void _hear(int serverTime) {
    if (serverTime > (_heardAt ?? 0)) _heardAt = serverTime;
  }

  void _noteChatGap(Welcome m) {
    final heard = _heardAt;
    _hear(m.serverNow);
    if (heard == null || !chatOn || m.serverNow - heard < chatGapMs) return;
    if (m.chatSince case final since? when since <= heard) return;
    // Alone, there was nobody to miss.
    final others = [...members, ...m.members].any((p) => p.id != m.you.id);
    if (others) chatGapAt = m.serverNow;
  }

  /// Ids of chat that reached this phone, so a replay adds only the rest.
  final _seenChat = <String>{};
  static const _maxSeenChat = 1000;

  bool _firstSight(ChatMessage message) {
    if (!_seenChat.add(message.id)) return false;
    if (_seenChat.length > _maxSeenChat) _seenChat.remove(_seenChat.first);
    return true;
  }

  /// Chat said while this phone was away, as it arrives in a replay.
  Stream<ChatMessage> get missedChat => _missedChat.stream;
  final _missedChat = StreamController<ChatMessage>.broadcast();

  String? lastError;

  /// The server turned us away: the party already has [maxMembers] people.
  bool roomFull = false;

  /// Why the server closed this room to us for good; null while it's open.
  RoomClosure? closure;

  void _close(RoomClosure? reason) {
    if (reason == null || closure != null) return;
    closure = reason;
    voicePeers = const [];
    unawaited(voice?.leave());
  }

  /// People this account blocked: their chat, reactions and voice stay out.
  Set<String> _hidden = const {};

  void hidePeople(Set<String> ids) {
    if (_disposed || setEquals(ids, _hidden)) return;
    _hidden = Set.of(ids);
    roomChat.removeFrom(_hidden);
    _guard.removeFrom(_hidden);
    if (voiceOn) voice?.updatePeers(_audible);
    notifyListeners();
  }

  /// Everyone we should hear. This account can also be in voice on another
  /// device. Two devices in one room would howl if they played each other.
  List<VoicePeer> get _audible => [
    for (final p in voicePeers)
      if (p.userId != me?.id && !_hidden.contains(p.userId)) p,
  ];

  /// The creator can remove anyone else. Whoever has the remote can remove
  /// anyone but the creator. The server checks this again.
  bool canRemove(String userId) =>
      ready &&
      creatorId != null &&
      userId != me?.id &&
      userId != creatorId &&
      (me?.id == creatorId || isHost);

  /// Reactions from everyone in the room, as they arrive.
  Stream<ReactionReceived> get reactions => _reactions.stream;
  final _reactions = StreamController<ReactionReceived>.broadcast();

  final _stateChanges = StreamController<PlaybackState>.broadcast();

  /// Fires on every room playback change (welcome or update).
  Stream<PlaybackState> get stateChanges => _stateChanges.stream;

  bool get isHost => me != null && me!.id == hostId;
  int serverNow() => client.serverNow();

  /// Server time for lines this phone adds to the chat. Until the clock is
  /// measured, the latest time heard is closer than this phone's own.
  int get roomTime => clockReady ? serverNow() : (_heardAt ?? serverNow());

  /// True once a ping/pong has measured this device's clock offset. Until
  /// then [serverNow] is just the local clock and positions can't be trusted.
  bool get clockReady => client.clock.hasEstimate;

  /// Returning from a streaming app starts a fresh measurement on the
  /// existing socket. Fixed paused positions are still available.
  void refreshCompanionClock() {
    if (!_active || client.currentStatus != ConnectionStatus.connected) return;
    _clockReadyNotified = false;
    client.refreshClock();
    notifyListeners();
  }

  /// Server time to stamp on a host report, when the clock is known.
  int? get _at => clockReady ? serverNow() : null;

  void _onMessage(ServerMessage m) {
    if (!_active) return;
    switch (m) {
      case Welcome():
        _welcomed = true;
        _noteChatGap(m);
        _watchEnabled = m.watchTogether;
        _canHold = m.holds;
        _voiceCalls = m.voiceCalls;
        _canMatch = m.matches;
        _hold = null;
        _clearWatch();
        if (me != null && me!.id != m.you.id) {
          positionReports.clear();
          _reportClocks.clear();
        }
        me = m.you;
        hostId = m.host;
        creatorId = m.creator;
        members = m.members;
        _prunePositionReports();
        _appId = m.appId ?? _appId;
        _chatOn = m.chatOn ?? _chatOn;
        _voiceOn = m.voiceOn ?? _voiceOn;
        if (!chatOn) {
          roomChat.clear();
          _guard.clear();
        }
        if (voiceOn) {
          voicePeers = m.voice;
          voice?.updatePeers(_audible);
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
        if (hostId != m.host) _clearWatch();
        hostId = m.host;
        members = m.members;
        _pruneWatch();
        _prunePositionReports();
      case ChatReceived():
        _hear(m.message.at);
        _firstSight(m.message);
        if (!chatOn || _hidden.contains(m.message.from.id)) return;
        _guarded(m, m.message.from.id);
        return;
      case MissedChat():
        if (!chatOn) return;
        // This clock isn't measured yet, so go by the server's own times.
        final skew = serverNow() - (_heardAt ?? serverNow());
        for (final message in m.messages) {
          if (!_firstSight(message)) continue;
          if (_hidden.contains(message.from.id)) continue;
          _missedChat.add(message);
          _guarded(
            ChatReceived(message, replayed: true),
            message.from.id,
            at: message.at + skew,
          );
        }
        return;
      case ReactionReceived():
        // Shown by the room's overlay, off [reactions].
        if (!_hidden.contains(m.from)) _guarded(m, m.from);
        return;
      case MatchUpdate():
        _match = m;
        _guard.mine = myDelay;
      case VoiceUpdate():
        if (!voiceOn) return;
        voicePeers = m.peers;
        voice?.updatePeers(_audible);
      case VoiceReply(:final id, :final status, :final body):
        final call = _pendingCalls.remove(id);
        if (status < 300) {
          call?.complete(body);
        } else {
          call?.completeError(ApiException(status, jsonEncode(body)));
        }
        return;
      case ServerError():
        lastError = m.message;
        if (m.code == ErrorCodes.roomFull) roomFull = true;
        _close(RoomClosure.of(code: m.code));
      case WatchSnapshot():
        if (!watchTogether || m.version != state.version || m.host != hostId) {
          return;
        }
        _readiness = state.playing ? [] : [...m.ready];
        _requests = [
          if (state.playing)
            for (final request in m.requests)
              if (request.from != hostId && (isHost || request.from == me?.id))
                request,
        ];
        _pruneWatch();
      case RoomHold():
        _hold = m;
      case PositionReport():
        if (m.version != null && m.version != state.version) return;
        positionReports[m.from] = m;
        _reportClocks[m.from] = state;
      case Pong():
        _hear(m.serverTime);
        // The client calibrates before publishing this message. Refresh input
        // and sync status once per connection, without rebuilding on every ping.
        if (!clockReady || _clockReadyNotified) return;
        _clockReadyNotified = true;
        _pruneWatch();
    }
    notifyListeners();
  }

  void _setState(PlaybackState s, {required String? by}) {
    // Ignore anything older than what we have (can happen around reconnects).
    if (s.version < state.version && by != null) return;
    if (s.version != state.version) {
      _clearWatch();
      positionReports.removeWhere((_, report) => report.version != null);
      _reportClocks.removeWhere((id, _) => !positionReports.containsKey(id));
    }
    // Other people's reports describe the clock before a pause or seek.
    if (state.playing != s.playing ||
        !sameCompanionPosition(state, s, serverNow())) {
      positionReports.clear();
      _reportClocks.clear();
    }
    state = s;
    lastChangeBy = by;
    if (!isLiveMatch(s.mediaId)) _guard.mine = null;
    _stateChanges.add(s);
  }

  void _prunePositionReports() {
    final present = members.map((member) => member.id).toSet();
    positionReports.removeWhere((id, _) => !present.contains(id));
    _reportClocks.removeWhere((id, _) => !present.contains(id));
  }

  // --- voluntary Netflix signals and versioned host controls ---------------
  void setReadiness(String status) {
    if (!watchTogether ||
        state.playing ||
        !const {'ready', 'wait', 'clear'}.contains(status)) {
      return;
    }
    sendRaw(Outgoing.watch('ready', state.version, status: status));
  }

  bool get _canAsk =>
      watchTogether &&
      !isHost &&
      _hostPresent &&
      state.playing &&
      clockReady &&
      state.countdownRemaining(serverNow()) == 0;

  void askToPause() {
    if (!_canAsk || pauseRequests.isNotEmpty) return;
    sendRaw(Outgoing.watch('ask', state.version, host: hostId));
  }

  void withdrawPause() {
    if (!_canAsk) return;
    final requests = pauseRequests;
    if (requests.length != 1) return;
    sendRaw(Outgoing.watch('withdraw', state.version, id: requests.single.id));
  }

  void resolvePause(String id, {required bool accept}) {
    if (!isHost || !pauseRequests.any((r) => r.id == id)) return;
    sendRaw(
      Outgoing.watch(accept ? 'accept' : 'decline', state.version, id: id),
    );
  }

  bool _validPosition(double pos) => pos >= 0 && pos <= maxReportPosition;

  void startWatchCountdown(double position, int delayMs) {
    if (!watchTogether ||
        !isHost ||
        !_validPosition(position) ||
        (delayMs != countdownMs && delayMs != longCountdownMs) ||
        (state.playing &&
            (!clockReady || state.countdownRemaining(serverNow()) > 0))) {
      return;
    }
    sendRaw(
      Outgoing.watch(
        'countdown',
        state.version,
        delayMs: delayMs,
        pos: position,
      ),
    );
  }

  /// Omit the position to freeze the server clock, even if the running
  /// timeline has advanced beyond the limit for manual time edits.
  void pauseWatch([double? position]) {
    if (!watchTogether || !isHost) return;
    if (position != null && !_validPosition(position)) return;
    sendRaw(Outgoing.watch('pause', state.version, pos: position));
  }

  // --- host controls -------------------------------------------------------
  void load(String mediaId, {String? title, double? position}) =>
      sendRaw(Outgoing.load(mediaId, title: title, position: position));
  void countdown([double? pos]) {
    if (_netflix && !ready) return;
    if (watchTogether) {
      startWatchCountdown(
        pos ?? state.expectedPosition(serverNow()),
        countdownMs,
      );
    } else {
      sendRaw(Outgoing.countdown(pos));
    }
  }

  /// Companion mode, anyone: "I'm at [pos]".
  void reportPosition(double pos) {
    if ((_netflix && !ready) || !_validPosition(pos)) return;
    sendRaw(Outgoing.at(pos, version: watchTogether ? state.version : null));
  }

  void play(double pos) => sendRaw(Outgoing.play(pos, _at));
  void pause(double pos) {
    if (_netflix && !ready) return;
    if (watchTogether) {
      pauseWatch(pos);
    } else {
      sendRaw(Outgoing.pause(pos, _at));
    }
  }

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
    _dropVoiceCalls();
    _clearWatch();
    status = ConnectionStatus.closed;
    for (final s in _subs) {
      s.cancel();
    }
    _stateChanges.close();
    _guard.clear();
    _reactions.close();
    _missedChat.close();
    roomChat.dispose();
    closed = client.close();
    super.dispose();
  }
}
