import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show
        TargetPlatform,
        ValueListenable,
        defaultTargetPlatform,
        kIsWeb,
        visibleForTesting;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart';

import '../l10n.dart';
import '../api/api_client.dart';
import '../apps/companion.dart';
import '../apps/streaming_apps.dart';
import '../files/file_stage.dart';
import '../files/local_video.dart';
import '../links/netflix_share_prompt.dart';
import '../links/netflix_shares.dart';
import '../prefs/app_prefs.dart';
import '../push/push_service.dart';
import '../safety/block_list.dart';
import '../safety/people_sheet.dart';
import '../safety/person_sheet.dart';
import '../safety/room_closed_view.dart';
import '../sync/drift_stats.dart';
import '../sync/party_client.dart';
import '../sync/protocol.dart';
import '../sync/sync_report.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import '../ui/kernel.dart';
import '../voice/background_voice.dart';
import '../voice/voice_service.dart';
import 'account_room_guard.dart';
import 'ad_hold.dart';
import 'background_chat.dart';
import 'companion_room.dart';
import 'netflix_episode_sheet.dart';
import 'create_party_screen.dart' show InviteSheet, youtubeIdFrom;
import 'fullscreen_reactions.dart';
import 'hold_banner.dart';
import 'match_panel.dart';
import 'open_room.dart';
import 'party_session.dart';
import 'reaction_overlay.dart';
import 'room_chat.dart';
import 'room_full_view.dart';
import 'player_sync.dart';
import 'sync_health.dart';
import 'tv_mode.dart';
import 'voice_availability.dart';
import 'watching_together.dart';
import 'youtube_origin.dart';

export 'room_chat.dart' show RoomEvent;

/// Apply a manual catch-up to the current YouTube playback.
Future<void> manualResyncPlayback(
  PartySession session,
  YoutubePlayerController player, {
  required bool Function() isActive,
}) async {
  final state = session.state;
  final host = session.hostId;
  bool current() =>
      isActive() &&
      session.ready &&
      session.clockReady &&
      identical(state, session.state) &&
      host == session.hostId;
  if (state.mediaId == null || isCompanionId(state.mediaId) || !current()) {
    return;
  }
  // A handoff or reconnect can complete while the native seek is pending.
  // Once invalidated, this request stays invalid even if the role returns.
  var invalidated = false;
  void changed() {
    if (!current()) invalidated = true;
  }

  session.addListener(changed);
  try {
    await player.seekTo(
      seconds: state.expectedPosition(session.serverNow()),
      allowSeekAhead: true,
    );
    if (!invalidated && current() && state.playing) await player.playVideo();
  } on PlatformException {
    // The player may be rebuilding. A later manual attempt can retry.
  } on TimeoutException {
    // Do not leave an unhandled future when the native view is unavailable.
  } finally {
    session.removeListener(changed);
  }
}

bool _roomInputReady(BuildContext context, PartySession session) {
  if (session.ready) return true;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(context.text.commonReconnectingTryAgainWhenConnected),
    ),
  );
  return false;
}

bool _chatInputReady(BuildContext context, PartySession session, String text) {
  final message = text.trim();
  if (message.isEmpty) return false;
  if (!_roomInputReady(context, session)) return false;
  if (message.length <= maxChatLength) return true;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        context.text.roomKeepMessagesToCountCharacters(maxChatLength),
      ),
    ),
  );
  return false;
}

/// The live watch party room (Figma "Live Watch Party Room" and its
/// resyncing, retry and back-in-sync states).
class PartyScreen extends StatefulWidget {
  const PartyScreen({
    super.key,
    required this.api,
    required this.code,
    required this.title,
    this.app = StreamingApp.youtube,
    this.initialVideoId,
    this.initialTitle,
    this.initialPosition,
    this.voiceOn = true,
    this.chatOn = true,
  }) : networkChanges = null,
       clientFactory = null,
       playerFactory = null,
       playerBuilder = null;

  @visibleForTesting
  const PartyScreen.testing({
    super.key,
    required this.api,
    required this.code,
    required this.title,
    required this.clientFactory,
    required this.playerFactory,
    required this.playerBuilder,
    this.networkChanges = const Stream.empty(),
    this.app = StreamingApp.youtube,
    this.initialVideoId,
    this.initialTitle,
    this.initialPosition,
    this.voiceOn = true,
    this.chatOn = true,
  });

  final PartyClient Function()? clientFactory;
  final Stream<void>? networkChanges;
  final YoutubePlayerController Function()? playerFactory;
  final Widget Function(YoutubePlayer)? playerBuilder;
  final ApiClient api;
  final String code;
  final String title;
  final StreamingApp app;

  /// Host only: a video to load as soon as the room is ready.
  final String? initialVideoId;

  /// Host only: the human title for a companion-mode [initialVideoId].
  final String? initialTitle;
  final double? initialPosition;

  /// Initial settings from creation or the join preview.
  final bool voiceOn;
  final bool chatOn;

  @override
  State<PartyScreen> createState() => _AccountRoomState();
}

// Keep the route in place, but dispose its live room when its account ends.
// This also works while another route covers it and never pops that route.
class _AccountRoomState extends State<PartyScreen> {
  int? _generation;
  bool _left = false;

  @override
  Widget build(BuildContext context) {
    final prefs = PrefsScope.of(context);
    _generation ??= prefs.accountGeneration;
    bool current() =>
        mounted && prefs.roomsAllowed && prefs.accountGeneration == _generation;
    if (_left && current()) return const SizedBox.shrink();
    if (current()) {
      return _ActiveRoom(
        widget,
        current,
        onLeave: () => setState(() => _left = true),
      );
    }
    return const AccountEndedRoom();
  }
}

class _ActiveRoom extends StatefulWidget {
  const _ActiveRoom(this.screen, this.isCurrent, {required this.onLeave});
  final PartyScreen screen;
  final bool Function() isCurrent;

  /// Takes this room off the screen, which disposes it.
  final VoidCallback onLeave;

  @override
  State<_ActiveRoom> createState() => _PartyScreenState();
}

class _PartyScreenState extends State<_ActiveRoom> implements OpenRoom {
  final _closed = Completer<Object?>();
  bool _leaving = false;

  @override
  String get code => _screen.code;
  @override
  bool get usable =>
      !_leaving &&
      _accountCurrent &&
      !session.roomFull &&
      session.closure == null;
  @override
  Route<Object?>? get route => mounted ? ModalRoute.of(context) : null;

  @override
  Future<void> leave() {
    if (!_leaving && mounted) {
      _leaving = true;
      widget.onLeave();
    }
    return _closed.future;
  }

  // Share one native subscription across overlapping routes. The platform
  // suppresses its initial snapshot and reports no network identifiers.
  static final Stream<void> _pathChanges =
      !kIsWeb &&
          (defaultTargetPlatform == TargetPlatform.android ||
              defaultTargetPlatform == TargetPlatform.iOS)
      ? const EventChannel('app.watchparty/network_changes')
            .receiveBroadcastStream()
            .map<void>((_) {})
      : const Stream.empty();
  late final StreamSubscription<void> _pathSubscription;
  late final AppLifecycleListener _lifecycle;

  void _probe() {
    if (_accountCurrent &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      session.client.probeConnection();
    }
  }

  PartyScreen get _screen => widget.screen;
  late final PartySession session;
  late YoutubePlayerController player;
  late PlayerSync sync;
  late AdHold adHold;
  late final CloudflareVoice voice;
  late final BackgroundVoice _backgroundVoice;
  late final BackgroundChat _backgroundChat;
  late final _blocks = BlockList(_screen.api);
  Timer? _blocksRetry;
  late final VoiceAvailability _voiceAvailability;
  bool get _accountCurrent => mounted && widget.isCurrent();
  final _chatInput = TextEditingController();
  final _videoInput = TextEditingController();

  /// The sync card reacts to drift the crew would notice, not to every
  /// small correction the player makes on its own.
  final _tracker = SyncHealthTracker(tolerance: 1.0);
  final _health = ValueNotifier<SyncHealth>(SyncHealth.ok);
  DriftSample? _previousReading;
  (PlaybackState, String?)? _timeline;

  void _resetHealth() {
    // Keep the diagnostic history across reconnects, but never present a
    // previous connection's last sample as evidence for this timeline.
    _previousReading = sync.stats.latest;
    _tracker.reset();
    _health.value = SyncHealth.ok;
  }

  late final Timer _tick;

  String? _pendingVideo;
  Set<String>? _memberIds;
  final _events = <RoomEvent>[];
  StreamSubscription<ServerMessage>? _roomFeedback;
  Timer? _chatDeadline;
  String? _pendingChat;
  static const _maxRecoverableChats = 10;
  // Local to this mounted room; never persisted or automatically resent.
  final _recoverableChats = <String>[];

  @override
  void initState() {
    super.initState();
    OpenRoom.entered(this);
    _pendingVideo = _screen.initialVideoId;
    session = PartySession(
      _screen.code,
      _screen.clientFactory?.call() ??
          PartyClient(uri: () => _screen.api.partySocketUri(_screen.code)),
      isCurrent: () => _accountCurrent,
      chatOn: _screen.chatOn,
      voiceOn: _screen.voiceOn,
    );
    player = _newPlayer();
    _startSync();
    voice = CloudflareVoice(
      api: _screen.api,
      code: _screen.code,
      announce: session.sendRaw,
      roomSignal: session.voiceCall,
    );
    session.voice = voice;
    _backgroundVoice = BackgroundVoice(voice);
    _backgroundChat = BackgroundChat(session, onUnsent: _reviewReplies);
    _lifecycle = AppLifecycleListener(onResume: _probe);
    _pathSubscription = (_screen.networkChanges ?? _pathChanges).listen(
      (_) => _probe(),
      // Network hints are optional. The normal ping timer is always active.
      onError: (Object _) {},
    );
    _voiceAvailability = VoiceAvailability(session, _screen.api.voiceEnabled)
      ..addListener(_onVoiceAvailability);
    session.addListener(_onSession);
    _blocks.addListener(_onBlocks);
    unawaited(_loadBlocks());
    _roomFeedback = session.client.messages.listen(_onRoomFeedback);
    // Closes with the session.
    session.missedChat.listen(_confirmChat);
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => _checkHealth());
    // First time in a room: a good moment to ask for invite notifications.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_accountCurrent) PushScope.maybeOf(context)?.requestPermissionOnce();
    });
  }

  void _onBlocks() => session.hidePeople(_blocks.ids);

  /// Blocked people's words must not appear because one request failed.
  Future<void> _loadBlocks([int retrySeconds = 2]) async {
    try {
      await _blocks.load();
    } catch (e) {
      // 404: a server from before blocking existed.
      if (!mounted || (e is ApiException && e.status == 404)) return;
      _blocksRetry = Timer(
        Duration(seconds: retrySeconds),
        () => _loadBlocks(math.min(retrySeconds * 2, 60)),
      );
    }
  }

  void _startSync() {
    late final PlayerSync next;
    adHold = AdHold(session, player, loadedMedia: () => next.loadedMedia);
    final hold = adHold;
    next = PlayerSync(session, player, adShowing: () => hold.blocking);
    sync = next;
  }

  YoutubePlayerController _newPlayer() =>
      _screen.playerFactory?.call() ??
      YoutubePlayerController(
        params: YoutubePlayerParams(
          showFullscreenButton: true,
          strictRelatedVideos: true,
          origin: youtubeOrigin,
        ),
      );

  Future<void> _closePlayer(YoutubePlayerController retired) async {
    try {
      await retired.close();
    } catch (_) {
      // A failed native view must not prevent its replacement or room exit.
    }
  }

  void _retryPlayer(YoutubePlayerController expected) {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (!_accountCurrent ||
        (lifecycle != null && lifecycle != AppLifecycleState.resumed) ||
        ModalRoute.isCurrentOf(context) == false ||
        !identical(player, expected) ||
        !session.ready ||
        session.state.mediaId == null ||
        isCompanionId(session.state.mediaId) ||
        (!_youtubeInitializing(player) &&
            !sync.commandPending.value &&
            !sync.correctionFailed.value)) {
      return;
    }
    final replacement = _newPlayer();
    final retired = player;
    // Invalidate old reads and seek continuations before starting a new sync.
    adHold.dispose();
    sync.dispose();
    setState(() {
      player = replacement;
      _startSync();
      // A restarted renderer starts a fresh measurement window.
      _resetHealth();
    });
    unawaited(_closePlayer(retired));
  }

  @override
  void dispose() {
    OpenRoom.left(this, _closed.future);
    _lifecycle.dispose();
    unawaited(_pathSubscription.cancel());
    _tick.cancel();
    _chatDeadline?.cancel();
    unawaited(_roomFeedback?.cancel());
    _voiceAvailability.dispose();
    session.removeListener(_onSession);
    _blocksRetry?.cancel();
    _blocks.dispose();
    session.voice = null;
    _backgroundVoice.dispose();
    _backgroundChat.dispose();
    adHold.dispose();
    sync.dispose();
    final voiceClosed = voice.dispose();
    session.dispose();
    _closed.complete(
      Future.wait([voiceClosed, session.closed, _closePlayer(player)]),
    );
    _chatInput.dispose();
    _videoInput.dispose();
    _health.dispose();
    super.dispose();
  }

  void _onVoiceAvailability() {
    if (_voiceAvailability.available) unawaited(voice.prepare());
    if (mounted) setState(() {});
  }

  void _onSession() {
    if (!session.ready) _chatUnknown();
    // No way back in, so the Rooms tab shouldn't offer one.
    if (_accountCurrent &&
        (session.closure == RoomClosure.removed ||
            session.closure == RoomClosure.ended)) {
      unawaited(PrefsScope.of(context).forgetRoom(_screen.code));
    }
    final timeline = (session.state, session.hostId);
    if (!session.ready || !session.clockReady || timeline != _timeline) {
      _timeline = timeline;
      _resetHealth();
    }
    // A video picked on the create screen plays once we hold the remote.
    if (_pendingVideo != null &&
        session.ready &&
        session.isHost &&
        session.state.mediaId == null) {
      session.load(
        _pendingVideo!,
        title: _screen.initialTitle,
        position: _screen.initialPosition,
      );
      if (session.ready) _pendingVideo = null;
    }
    _explainPendingVideo();
    if (session.roomFull || session.closure != null) unawaited(_stopPlayer());
    // Joins and leaves show as small lines in the chat.
    final ids = {for (final m in session.members) m.id};
    final before = _memberIds;
    if (before != null && session.me != null) {
      final now = session.roomTime;
      for (final m in session.members) {
        if (!before.contains(m.id) && m.id != session.me!.id) {
          _events.add(RoomEvent(now, appText.roomNameJoinedTheRoom(m.name)));
        }
      }
      for (final id in before.difference(ids)) {
        _events.add(
          RoomEvent(
            now,
            appText.roomNameLeft(_names[id] ?? appText.roomSomeone),
          ),
        );
      }
      if (_events.length > 50) _events.removeRange(0, _events.length - 50);
    }
    _showChatGap();
    if (session.members.isNotEmpty) _memberIds = ids;
    _names.addAll({for (final m in session.members) m.id: m.name});
  }

  final _names = <String, String>{};

  /// A friend who came in first can hold the remote. Say why the video picked
  /// on the create screen isn't on. It still loads if they pass the remote.
  void _explainPendingVideo() {
    final host = session.hostId;
    if (_pendingExplained ||
        _pendingVideo == null ||
        !session.ready ||
        host == null ||
        session.isHost) {
      return;
    }
    _pendingExplained = true;
    final name = session.members.where((m) => m.id == host).firstOrNull?.name;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          appText.roomNameIsHostYourPickHasntLoaded(
            name ?? appText.roomSomeone,
          ),
        ),
        duration: const Duration(seconds: 8),
      ),
    );
  }

  bool _pendingExplained = false;
  bool _playerStopped = false;

  /// The page that replaces a closed room hides the player but doesn't stop it.
  Future<void> _stopPlayer() async {
    if (_playerStopped) return;
    _playerStopped = true;
    try {
      await player.stopVideo();
    } catch (_) {
      // Leaving the page closes the player anyway.
    }
  }

  RoomEvent? _chatGap;

  void _showChatGap() {
    final at = session.chatGapAt;
    final last = _chatGap;
    if (at == null || at == last?.at) return;
    // Repeated drops with no chat between them need only one line.
    if (last != null && !session.chat.any((m) => m.at > last.at)) {
      _events.remove(last);
    }
    _events.add(
      _chatGap = RoomEvent(at, appText.roomYouWereDisconnectedAndMay),
    );
  }

  void _checkHealth() {
    final latest = sync.stats.latest;
    if (latest == null ||
        identical(latest, _previousReading) ||
        !session.ready ||
        !session.clockReady ||
        !session.state.playing ||
        player.value.playerState != PlayerState.playing ||
        sync.correctionFailed.value) {
      _resetHealth();
      return;
    }
    final now = DateTime.now();
    final sampledAt = DateTime.fromMillisecondsSinceEpoch(latest.at);
    if (sampledAt.isAfter(now) ||
        now.difference(sampledAt) > _tracker.staleAfter) {
      _resetHealth();
      return;
    }
    _health.value = _tracker.update(
      now: now,
      drift: latest.drift,
      sampledAt: sampledAt,
    );
  }

  /// "Resync now": jump straight to where the room is.
  Future<void> _resync(YoutubePlayerController current) async {
    if (!_accountCurrent || !identical(current, player)) return;
    final accepted = await sync.tryManualResync(() {
      _resetHealth();
      return manualResyncPlayback(
        session,
        current,
        isActive: () => _accountCurrent && identical(current, player),
      );
    });
    if (!accepted && mounted && _accountCurrent && identical(current, player)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(appText.roomAlreadySyncingTryAgainIn)),
      );
    }
  }

  void _loadVideo() {
    if (!_accountCurrent) return;
    final id = youtubeIdFrom(_videoInput.text);
    if (id == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(appText.roomThatDoesntLookLikeA)));
      return;
    }
    session.load(id);
    if (!_roomInputReady(context, session)) return;
    _videoInput.clear();
    FocusScope.of(context).unfocus();
  }

  void _sendChat() {
    if (!_accountCurrent) return;
    if (_recoverableChats.length + (_pendingChat == null ? 0 : 1) >=
        _maxRecoverableChats) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(appText.roomReviewYourSavedMessagesBefore)),
      );
      return;
    }
    final text = _chatInput.text;
    // A second submission must not replace text whose outcome is still unknown.
    _chatUnknown(announce: false);
    _pendingChat = text;
    _chatDeadline?.cancel();
    _chatDeadline = Timer(const Duration(seconds: 10), _chatUnknown);
    session.sendChat(text);
    if (_roomInputReady(context, session)) _chatInput.clear();
    if (!session.ready) _chatUnknown();
  }

  /// Replies typed over another app that the room never confirmed.
  void _reviewReplies(List<String> texts) {
    if (!mounted || !_accountCurrent) return;
    final added = texts.where((t) => !_recoverableChats.contains(t)).toList();
    if (added.isEmpty) return;
    setState(() => _recoverableChats.addAll(added));
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(appText.roomAReplyMayNotHave)));
  }

  void _chatUnknown({bool announce = true}) {
    final text = _pendingChat;
    if (!mounted || text == null) return;
    _chatDeadline?.cancel();
    _pendingChat = null;
    setState(() => _recoverableChats.add(text));
    if (announce) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(appText.roomMessageOutcomeIsNotConfirmed)),
      );
    }
  }

  /// This only establishes that matching text is visible in the room.
  /// The protocol cannot attribute a send to one of an account's sockets.
  void _confirmChat(ChatMessage message) {
    if (!_accountCurrent || message.from.id != session.me?.id) return;
    final previous = _recoverableChats.indexWhere(
      (text) => text.trim() == message.text,
    );
    if (previous != -1) {
      setState(() => _recoverableChats.removeAt(previous));
    } else if (_pendingChat != null && message.text == _pendingChat!.trim()) {
      _chatDeadline?.cancel();
      _pendingChat = null;
    }
  }

  void _onRoomFeedback(ServerMessage message) {
    if (!_accountCurrent) return;
    switch (message) {
      case ChatReceived():
        _confirmChat(message.message);
      case ServerError():
        if (message.code == ErrorCodes.roomFull ||
            RoomClosure.of(code: message.code) != null) {
          return;
        }
        _chatUnknown(announce: false);
        final text = switch (message.code) {
          ErrorCodes.rateLimited => appText.roomSlowDownThatRoomRequest,
          ErrorCodes.chatDisabled => appText.roomChatIsDisabledInThis,
          ErrorCodes.tooLong => appText.roomKeepMessagesToCountCharacters(
            maxChatLength,
          ),
          ErrorCodes.notHost => appText.roomOnlyTheHostCanControl,
          ErrorCodes.voiceDisabled => appText.roomVoiceIsDisabledInThis,
          _ => appText.roomThatRoomRequestWasRejected,
        };
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(text)));
      default:
        break;
    }
  }

  Widget _accountOverlay(
    Widget Function(BuildContext, bool Function()) builder,
  ) {
    final prefs = PrefsScope.of(context);
    return AccountRoomGuard(
      prefs: prefs,
      generation: prefs.accountGeneration,
      builder: builder,
    );
  }

  void _reviewChat() {
    if (!_accountCurrent) return;
    final texts = List<String>.of(_recoverableChats);
    if (texts.isEmpty) return;
    final review = _accountOverlay(
      (dialogContext, current) => AlertDialog(
        title: Text(appText.roomMessagesToReview),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(appText.roomCheckChatBeforeSendingAgain),
              if (_chatInput.text.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(appText.roomYourCurrentDraftIsKept),
              ],
              for (final text in texts) ...[
                const Divider(),
                SelectableText(text),
                TextButton(
                  onPressed: _chatInput.text.isEmpty
                      ? () {
                          // The draft may have changed while this dialog was open.
                          if (!current() ||
                              !_accountCurrent ||
                              ModalRoute.of(dialogContext)?.isCurrent != true ||
                              _chatInput.text.isNotEmpty) {
                            return;
                          }
                          _chatInput.text = text;
                          setState(() => _recoverableChats.remove(text));
                          Navigator.of(dialogContext).pop();
                        }
                      : null,
                  child: Text(appText.roomRestoreDraft),
                ),
                TextButton(
                  onPressed: () {
                    if (!current() ||
                        !_accountCurrent ||
                        ModalRoute.of(dialogContext)?.isCurrent != true) {
                      return;
                    }
                    setState(() => _recoverableChats.remove(text));
                    Navigator.of(dialogContext).pop();
                  },
                  child: Text(appText.roomDiscardSavedText),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              if (current() &&
                  ModalRoute.of(dialogContext)?.isCurrent == true) {
                Navigator.of(dialogContext).pop();
              }
            },
            child: Text(appText.commonClose),
          ),
        ],
      ),
    );
    showDialog<void>(context: context, builder: (_) => review);
  }

  void _showInvite() {
    if (!_accountCurrent) return;
    final sheet = _accountOverlay(
      (_, current) => InviteSheet(
        code: _screen.code,
        title: _screen.title,
        api: _screen.api,
        isCurrent: () => current() && _accountCurrent,
      ),
    );
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => sheet,
    );
  }

  void _showStats() {
    if (!_accountCurrent) return;
    final sheet = _accountOverlay(
      (_, current) => SyncStatsSheet(
        session: session,
        stats: sync.stats,
        voice: voice,
        isCurrent: () => current() && _accountCurrent,
        localPlaying: () =>
            _accountCurrent && player.value.playerState == PlayerState.playing,
      ),
    );
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => sheet,
    );
  }

  void _showPerson(Member person, [String? message]) {
    if (!_accountCurrent || person.id == session.me?.id) return;
    final sheet = _accountOverlay(
      (_, _) => ListenableBuilder(
        listenable: session,
        builder: (_, _) => PersonSheet(
          api: _screen.api,
          blocks: _blocks,
          person: person,
          roomCode: _screen.code,
          message: message,
          canRemove: () => session.canRemove(person.id),
        ),
      ),
    );
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => sheet,
    );
  }

  void _showPeople() {
    if (!_accountCurrent) return;
    final sheet = _accountOverlay(
      (_, _) => PeopleSheet(
        api: _screen.api,
        session: session,
        blocks: _blocks,
        onPerson: _showPerson,
      ),
    );
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => sheet,
    );
  }

  void _showRemote() {
    if (!_accountCurrent) return;
    final sheet = _accountOverlay((_, _) => _RemoteSheet(session: session));
    showModalBottomSheet<void>(context: context, builder: (_) => sheet);
  }

  @override
  Widget build(BuildContext context) {
    final current = player;
    final surface = YoutubePlayer(
      key: ObjectKey(current),
      controller: current,
      // Nothing may cover the player, so only its full-screen bars are used.
      controlsBuilder: (context, fullscreen) => fullscreen
          ? FullscreenReactions(reactions: session.reactions)
          : const SizedBox.shrink(),
    );
    return RoomView(
      title: _screen.title,
      app: _screen.app,
      session: session,
      player: _screen.playerBuilder?.call(surface) ?? surface,
      playerController: current,
      playerRecovery: PlayerRecovery(
        session: session,
        player: current,
        commandPending: sync.commandPending,
        correctionFailed: sync.correctionFailed,
        typing: MediaQuery.viewInsetsOf(context).bottom > 0,
        onRetry: () => _retryPlayer(current),
      ),
      health: _health,
      voice: _voiceAvailability.available ? voice : null,
      events: _events,
      chatInput: _chatInput,
      videoInput: _videoInput,
      onSend: _sendChat,
      onReviewChat: _recoverableChats.isEmpty ? null : _reviewChat,
      onLoadVideo: _loadVideo,
      onResync: () => _resync(current),
      onStats: _showStats,
      onInvite: _showInvite,
      onPassRemote: _showRemote,
      onPeople: _showPeople,
      onMessageAction: (m) => _showPerson(m.from, m.text),
    );
  }
}

/// The room's layout, apart from the player, socket and voice plumbing in
/// [PartyScreen], so it can be rendered and tested on its own.
class RoomView extends StatelessWidget {
  const RoomView({
    super.key,
    required this.title,
    required this.app,
    required this.session,
    required this.player,
    required this.health,
    required this.voice,
    required this.events,
    required this.chatInput,
    required this.videoInput,
    required this.onSend,
    required this.onLoadVideo,
    required this.onResync,
    required this.onStats,
    required this.onInvite,
    required this.onPassRemote,
    this.onReviewChat,
    this.onPeople,
    this.onMessageAction,
    this.onChatViewportChanged,
    this.playerRecovery,
    this.playerController,
  });
  final String title;
  final StreamingApp app;
  final PartySession session;
  final Widget player;
  final ValueListenable<SyncHealth> health;
  final CloudflareVoice? voice;
  final List<RoomEvent> events;
  final TextEditingController chatInput;
  final TextEditingController videoInput;
  final VoidCallback onSend;
  final VoidCallback? onReviewChat;

  /// Opens the list of people with report, block, remove and end room.
  final VoidCallback? onPeople;
  final ValueChanged<ChatMessage>? onMessageAction;

  /// Scroll and viewport changes are a cue to check visibility. A built
  /// message may be off screen, so this does not mark anything as read.
  final ValueChanged<ScrollMetrics>? onChatViewportChanged;
  final VoidCallback onLoadVideo;
  final VoidCallback onResync;
  final VoidCallback onStats;
  final VoidCallback onInvite;
  final VoidCallback onPassRemote;
  final Widget? playerRecovery;

  /// Drives accessibility exclusions while its fullscreen portal covers the room.
  final YoutubePlayerController? playerController;

  void _submitVideo(BuildContext context) {
    if (session.isHost && _roomInputReady(context, session)) onLoadVideo();
  }

  void _submitChat(BuildContext context) {
    if (_chatInputReady(context, session, chatInput.text)) onSend();
  }

  // A creator can return via the invite link before launching a title.
  void _shareTitle(BuildContext context, CompanionApp service) {
    final name = videoInput.text.trim();
    if (name.isEmpty || !session.isHost || !_roomInputReady(context, session)) {
      return;
    }
    session.load(
      service.mediaIdFor(nowMs: DateTime.now().millisecondsSinceEpoch),
      title: name.substring(0, math.min(name.length, maxTitleLength)),
    );
    if (!_roomInputReady(context, session)) return;
    videoInput.clear();
    FocusScope.of(context).unfocus();
  }

  @override
  Widget build(BuildContext context) => _RoomFullscreenSemantics(
    controller: playerController,
    builder: _buildRoom,
  );

  Widget _buildRoom(BuildContext context, bool fullscreen) {
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        if (session.roomFull) return RoomFullView(title: title);
        if (session.closure case final reason?) {
          return RoomClosedView(reason: reason, title: title);
        }
        // Scaffold removes the consumed keyboard inset from its body.
        final typing = MediaQuery.viewInsetsOf(context).bottom > 0;
        return Scaffold(
          backgroundColor: Theme.of(context).colorScheme.surface,
          body: AmbientSafeArea(
            child: LayoutBuilder(
              builder: (context, box) {
                final chatOn = session.me != null && session.chatOn;
                final wide =
                    chatOn &&
                    box.maxWidth >= 620 &&
                    box.maxWidth > box.maxHeight;
                // A tall IME can leave only enough space for the host editor or
                // the latest messages above the dock. Keep the player mounted.
                final compactTyping =
                    typing &&
                    box.maxHeight <
                        220 + MediaQuery.textScalerOf(context).scale(64);
                final compactMedia =
                    compactTyping && !wide && (chatOn || session.isHost);
                // The conversation takes a side panel; the video gets the rest.
                final panelWidth = (box.maxWidth * .4).clamp(290.0, 380.0);
                final stageWidth = wide
                    ? box.maxWidth - panelWidth
                    : box.maxWidth;
                // A file has its own buttons below it: beside the chat they
                // need room under the picture without scrolling.
                final fileControls =
                    wide && isFileId(session.state.mediaId) && !typing;
                final playerHeight = math.min(
                  stageWidth * 9 / 16,
                  fileControls
                      ? math.max(120.0, box.maxHeight - 164)
                      : box.maxHeight * (wide ? .74 : .42),
                );
                // Under those buttons there is no room left for a notice.
                final tightFile =
                    fileControls && playerHeight + 164 + 60 > box.maxHeight;
                final roomVoice = session.me != null && session.voiceOn
                    ? voice
                    : null;
                // Companion titles play in each viewer's own app.
                final mediaId = session.state.mediaId;
                // Everyone opens their own copy of a video file, here.
                final file = isFileId(mediaId);
                final service = file ? null : CompanionApp.forMediaId(mediaId);
                final companion = service != null;
                // The host may have switched services since the preview.
                final roomApp = switch (service) {
                  CompanionApp(:final appId) => StreamingApp.forRoom(appId),
                  null when file => StreamingApp.file,
                  null when mediaId != null => StreamingApp.youtube,
                  null => switch (session.appId) {
                    final appId? => StreamingApp.forRoom(appId),
                    null => app,
                  },
                };
                final pending = mediaId == null
                    ? CompanionApp.forAppId(roomApp.id)
                    : null;
                final unknownApp = roomApp == StreamingApp.unknown;
                // A host here can still paste a YouTube link instead.
                final chooseFile =
                    mediaId == null && roomApp == StreamingApp.file;
                final waiting =
                    pending != null ||
                    chooseFile ||
                    mediaId == null && unknownApp && !session.isHost;
                final youtube = !companion && !waiting && !file;
                final covered = fullscreen && youtube;
                final submit = pending == null
                    ? () => _submitVideo(context)
                    : () => _shareTitle(context, pending);
                final hostField = chooseFile
                    ? ChooseRoomVideo(session: session)
                    : roomApp == StreamingApp.netflix
                    ? Padding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 520),
                          child: SizedBox(
                            width: double.infinity,
                            child: PrimaryPill(
                              label: context.text.roomChooseNetflixTitle,
                              icon: Icons.movie_outlined,
                              onPressed: session.ready
                                  ? () => showNetflixEpisodeSheet(
                                      context,
                                      session,
                                    )
                                  : null,
                            ),
                          ),
                        ),
                      )
                    : Padding(
                        key: const ValueKey('host-media-editor'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        child: GlassField(
                          controller: videoInput,
                          hint: waiting
                              ? context.text.roomEnterAAppTitle(roomApp.name)
                              : context.text.commonPasteAYoutubeLink,
                          icon: waiting
                              ? Icons.movie_outlined
                              : Icons.link_rounded,
                          onSubmitted: (_) => submit(),
                          suffix: IconButton(
                            // A new video waits, paused, until the host plays.
                            tooltip: waiting
                                ? context.text.commonShareTitle
                                : context.text.commonLoadForEveryone,
                            onPressed: submit,
                            icon: Icon(
                              Icons.arrow_circle_right_rounded,
                              size: 30,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        ),
                      );
                final actions = ExcludeSemantics(
                  key: const ValueKey('room-actions'),
                  excluding: covered,
                  child: _RoomControls(
                    session: session,
                    voice: roomVoice,
                    onPassRemote: onPassRemote,
                  ),
                );
                final showActions =
                    !typing &&
                    (roomVoice != null ||
                        (session.isHost && session.members.length > 1));
                // YouTube forbids drawing over its player, so reactions float
                // over the chat, or the empty space below the controls.
                final reactions = !youtube || covered
                    ? null
                    : ReactionOverlay(
                        reactions: session.reactions,
                        maxVisible: 5,
                      );
                final conversation = Column(
                  children: [
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, area) => Column(
                          children: [
                            if (showActions)
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxHeight: area.maxHeight,
                                ),
                                child: SingleChildScrollView(
                                  primary: false,
                                  child: actions,
                                ),
                              ),
                            Expanded(
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  _ChatList(
                                    session: session,
                                    events: events,
                                    onMessageAction: covered
                                        ? null
                                        : onMessageAction,
                                    onViewportChanged: covered
                                        ? null
                                        : onChatViewportChanged,
                                  ),
                                  ?reactions,
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (!typing) _Reactions(onReact: session.react),
                    if (typing && session.isMatch) LineUpBar(session: session),
                    _ChatDock(
                      controller: chatInput,
                      voice: roomVoice,
                      onSend: () => _submitChat(context),
                      onReview: onReviewChat,
                    ),
                  ],
                );
                final reviewingLink =
                    roomApp == StreamingApp.netflix &&
                    session.isHost &&
                    session.ready &&
                    !typing &&
                    NetflixShareScope.of(context)?.pending != null;
                final stage = SingleChildScrollView(
                  primary: false,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (reviewingLink)
                        NetflixSharePrompt(
                          onReview: (ref) => showNetflixEpisodeSheet(
                            context,
                            session,
                            sharedNetflixRef: ref,
                          ),
                        ),
                      Offstage(
                        // The fullscreen portal inherits accessibility from
                        // its owner even while the keyboard covers the room.
                        offstage: compactMedia && !covered,
                        child: _RoomMedia(
                          key: const ValueKey('room-media'),
                          session: session,
                          player: player,
                          showPlayer: youtube,
                          fileId: file ? mediaId : null,
                          companion: companion,
                          typing: typing,
                          app: roomApp,
                          waitingText: chooseFile
                              ? session.isHost
                                    ? context.text.roomChooseTheVideoToWatch
                                    : context.text.roomWaitingForTheHostTo
                              : session.isHost
                              ? context.text.roomWhatAreYouWatchingOn(
                                  roomApp.name,
                                )
                              : unknownApp
                              ? context.text.roomWaitingForTheHostToPick
                              : context.text.roomWaitingForATitleOn(
                                  roomApp.name,
                                ),
                          playerHeight: playerHeight,
                          tightFile: tightFile,
                        ),
                      ),
                      ExcludeSemantics(
                        excluding: covered,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (!typing && youtube)
                              playerRecovery ?? const SizedBox.shrink(),
                            if (!typing &&
                                youtube &&
                                mediaId != null &&
                                session.ready &&
                                session.clockReady &&
                                session.state.playing)
                              _SyncCard(health: health, onResync: onResync),
                            if (!typing && youtube)
                              HoldBanner(session: session),
                            if (session.isHost && mediaId == null) hostField,
                            if (!typing && !chatOn)
                              _Reactions(onReact: session.react),
                            if (!chatOn && !compactMedia) actions,
                            if (session.isHost &&
                                mediaId != null &&
                                !file &&
                                !session.isMatch &&
                                roomApp != StreamingApp.netflix)
                              hostField,
                            if (!chatOn && compactMedia) actions,
                          ],
                        ),
                      ),
                    ],
                  ),
                );
                final header = box.maxHeight > 200 && !compactTyping
                    ? ExcludeSemantics(
                        excluding: covered,
                        child: _RoomHeader(
                          title: PrefsScope.of(context)
                              .roomLabel(session.code, title),
                          app: roomApp,
                          session: session,
                          health: health,
                          onStats: onStats,
                          onInvite: onInvite,
                          onPeople: onPeople,
                        ),
                      )
                    : null;
                return Column(
                  children: [
                    if (!wide) ?header,
                    if (!session.ready)
                      const LinearProgressIndicator(minHeight: 2),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, available) {
                          final height = available.maxHeight;
                          // Reserve the extra line height in the dock without
                          // squeezing the stage when the keyboard is up.
                          final lineHeight = MediaQuery.textScalerOf(context)
                              .scale(24);
                          final extra = showActions
                              ? math.max(0.0, lineHeight - 24)
                              : 0.0;
                          // Let the share prompt borrow one line of message
                          // history while keeping reactions above the dock.
                          final reactionSpace = typing ? 0.0 : 48.0;
                          final chatLimit =
                              (reviewingLink ? 164.0 : 196.0) + reactionSpace;
                          final chatSpace = chatOn
                              ? math.min(
                                  height,
                                  math.min(
                                    chatLimit + extra,
                                    math.max(
                                      108.0 + reactionSpace,
                                      height * .44 + extra,
                                    ),
                                  ),
                                )
                              : 0.0;
                          // Only the axis changes on rotation. The platform view,
                          // voice actions and both editors retain their elements.
                          return Flex(
                            direction: wide ? Axis.horizontal : Axis.vertical,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: stageWidth,
                                  maxHeight: wide ? height : height - chatSpace,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (wide) ?header,
                                    Flexible(
                                      key: const ValueKey('stage'),
                                      child: stage,
                                    ),
                                  ],
                                ),
                              ),
                              if (chatOn)
                                Expanded(
                                  child: ExcludeSemantics(
                                    excluding: covered,
                                    child: DecoratedBox(
                                      decoration: wide
                                          ? _panel(context)
                                          : const BoxDecoration(),
                                      child: conversation,
                                    ),
                                  ),
                                )
                              else if (reactions != null)
                                Expanded(child: reactions),
                            ],
                          );
                        },
                      ),
                    ),
                    if (!chatOn && roomVoice != null)
                      ExcludeSemantics(
                        excluding: covered,
                        child: TextFieldTapRegion(child: _LiveMic(roomVoice)),
                      ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }
}

/// The side panel's surface. Its copies carry the colour under the status bar
/// and the home indicator, which the content itself stays clear of.
BoxDecoration _panel(BuildContext context) {
  final color = SyncRoom.bar(Theme.of(context).colorScheme);
  return BoxDecoration(
    color: color,
    boxShadow: [
      for (final offset in const [Offset(0, -80), Offset(0, 80)]) ...[
        BoxShadow(color: color, offset: offset),
        BoxShadow(color: color, offset: offset + const Offset(80, 0)),
      ],
      BoxShadow(color: color, offset: const Offset(80, 0)),
    ],
  );
}

/// The plugin's fullscreen portal covers the room without pushing a route.
/// Keep its owner outside semantic exclusions so native controls remain exposed.
class _RoomFullscreenSemantics extends StatefulWidget {
  const _RoomFullscreenSemantics({
    required this.controller,
    required this.builder,
  });
  final YoutubePlayerController? controller;
  final Widget Function(BuildContext, bool fullscreen) builder;

  @override
  State<_RoomFullscreenSemantics> createState() =>
      _RoomFullscreenSemanticsState();
}

class _RoomFullscreenSemanticsState extends State<_RoomFullscreenSemantics> {
  StreamSubscription<YoutubePlayerValue>? _values;
  bool _fullscreen = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  void _listen() {
    final generation = ++_generation;
    unawaited(_values?.cancel());
    final controller = widget.controller;
    _fullscreen = controller?.value.fullScreenOption.enabled ?? false;
    _values = controller?.stream.listen((value) {
      if (!mounted || generation != _generation) return;
      final fullscreen = value.fullScreenOption.enabled;
      if (fullscreen != _fullscreen) setState(() => _fullscreen = fullscreen);
    });
  }

  @override
  void didUpdateWidget(_RoomFullscreenSemantics oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) _listen();
  }

  @override
  void dispose() {
    _generation++;
    unawaited(_values?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _fullscreen);
}

/// Title, app tag and the live sync line ("Synced • 00:42:18").
class _RoomHeader extends StatelessWidget {
  const _RoomHeader({
    required this.title,
    required this.app,
    required this.session,
    required this.health,
    required this.onStats,
    required this.onInvite,
    this.onPeople,
  });
  final String title;
  final StreamingApp app;
  final PartySession session;
  final ValueListenable<SyncHealth> health;
  final VoidCallback onStats;
  final VoidCallback onInvite;
  final VoidCallback? onPeople;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final s = Theme.of(context).colorScheme;
    final crew =
        MediaQuery.sizeOf(context).width >= 360 &&
        MediaQuery.textScalerOf(context).scale(14) <= 20;
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: t.titleMedium,
        ),
        ValueListenableBuilder(
          valueListenable: health,
          builder: (context, h, _) =>
              _SyncStatus(session: session, health: h, app: app),
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.arrow_back_rounded),
            tooltip: context.text.roomLeaveRoom,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          const SizedBox(width: 2),
          Expanded(
            // Without room for faces, the title opens the list of people.
            child: crew || onPeople != null
                ? heading
                : Semantics(
                    button: true,
                    hint: context.text.roomShowPeopleInTheRoom(
                      session.members.length,
                    ),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => showWatchingTogether(context, session),
                      child: heading,
                    ),
                  ),
          ),
          if (crew)
            _Crew(session: session, onPeople: onPeople)
          else if (onPeople != null)
            IconButton(
              icon: const Icon(Icons.shield_outlined),
              tooltip: context.text.commonPeopleAndSafety,
              onPressed: onPeople,
            ),
          IconButton(
            icon: const Icon(Icons.query_stats_rounded),
            color: s.onSurfaceVariant,
            tooltip: context.text.roomSyncStats,
            onPressed: onStats,
          ),
          IconButton(
            icon: const Icon(Icons.person_add_alt_rounded),
            tooltip: context.text.commonInviteFriends,
            onPressed: onInvite,
          ),
        ],
      ),
    );
  }
}

/// Who is here. Tap for names, the host and who is ready.
class _Crew extends StatelessWidget {
  const _Crew({required this.session, this.onPeople});
  final PartySession session;
  final VoidCallback? onPeople;

  static const _size = 32.0;
  static const _step = 23.0;

  @override
  Widget build(BuildContext context) {
    final members = session.members;
    if (members.isEmpty) return const SizedBox.shrink();
    final more = members.length > 3 ? members.length - 2 : 0;
    final crew = members.take(more > 0 ? 2 : 3).toList();
    final seats = crew.length + (more > 0 ? 1 : 0);
    final inVoice = {for (final p in session.voicePeers) p.userId};
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      label: context.text.roomPeopleInTheRoomCount(members.length),
      child: InkWell(
        onTap: onPeople ?? () => showWatchingTogether(context, session),
        borderRadius: Glass.pill,
        child: SizedBox(
          // At least 48 wide when only one person is here.
          width: math.max(48, _size + (seats - 1) * _step + 8),
          height: 48,
          child: Stack(
            alignment: Alignment.centerLeft,
            children: [
              for (final (index, member) in crew.indexed)
                PositionedDirectional(
                  start: 4 + index * _step,
                  child: Tooltip(
                    message: [
                      member.name,
                      if (member.id == session.me?.id) context.text.crewYou,
                      if (member.id == session.hostId) context.text.crewHost,
                      if (inVoice.contains(member.id)) context.text.roomInVoice,
                    ].join(', '),
                    child: InitialsAvatar(
                      name: member.name,
                      size: _size,
                      gap: scheme.surface,
                      ring: inVoice.contains(member.id)
                          ? scheme.secondary
                          : null,
                    ),
                  ),
                ),
              if (more > 0)
                PositionedDirectional(
                  start: 4 + crew.length * _step,
                  child: Container(
                    width: _size,
                    height: _size,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHigh,
                      shape: BoxShape.circle,
                      border: Border.all(color: scheme.surface, width: 2),
                    ),
                    child: Text(
                      '+$more',
                      textScaler: TextScaler.noScaling,
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Synced · 42:18", "Syncing · 2s behind", "Out of sync · 2s behind".
class _SyncStatus extends StatelessWidget {
  const _SyncStatus({
    required this.session,
    required this.health,
    required this.app,
  });
  final PartySession session;
  final SyncHealth health;
  final StreamingApp app;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final connected = session.ready;
    final String label;
    String? detail;
    final Color color;
    String offBy() => health.ahead
        ? context.text.roomSecondsSAhead(health.secondsBehind)
        : context.text.commonSecondsSBehind(health.secondsBehind);
    if (!connected) {
      label = context.text.roomConnecting;
      color = s.onSurfaceVariant;
    } else if (session.state.mediaId == null) {
      label = !session.isHost
          ? context.text.roomWaitingForTheHostShort
          : app.playsInApp
          ? context.text.roomPasteALinkToStart
          : app == StreamingApp.file
          ? context.text.roomChooseAVideoToStart
          : context.text.roomShareATitleToStart;
      color = s.onSurfaceVariant;
    } else if (!app.playsInApp) {
      label = session.isMatch
          ? context.text.commonLiveMatch
          : context.text.commonWatchTogether;
      color = s.onSurfaceVariant;
    } else if (!session.clockReady) {
      label = context.text.commonMatchingClocks;
      color = s.onSurfaceVariant;
    } else if (session.held) {
      label = context.text.roomOnHold;
      color = s.tertiary;
    } else if (session.state.playing && health.drift == null) {
      label = context.text.roomCheckingPlayback;
      color = s.onSurfaceVariant;
    } else if (session.state.playing && health.phase == SyncPhase.recovered) {
      label = context.text.roomBackInSync;
      color = s.secondary;
    } else if (session.state.playing && health.phase == SyncPhase.syncing) {
      label = context.text.roomSyncing;
      detail = offBy();
      color = s.tertiary;
    } else if (session.state.playing && health.phase == SyncPhase.stuck) {
      label = context.text.roomOutOfSync;
      detail = offBy();
      color = s.tertiary;
    } else {
      detail = formatClock(session.state.expectedPosition(session.serverNow()));
      label = session.state.playing
          ? context.text.roomSynced
          : context.text.commonPaused;
      color = session.state.playing ? s.secondary : s.onSurfaceVariant;
    }
    // Only the phase is live. Keep the changing clock or offset available
    // on demand in a separate, non-live semantics node.
    return Semantics(
      container: true,
      label: detail,
      child: Semantics(
        container: true,
        liveRegion: true,
        label: label,
        excludeSemantics: true,
        child: Row(
          children: [
            DecoratedBox(
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              child: const SizedBox.square(dimension: 7),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                detail == null ? label : '$label · $detail',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: color,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

bool _youtubeInitializing(YoutubePlayerController player) =>
    player.value.playerState == PlayerState.unknown ||
    player.value.playerState == PlayerState.unStarted;

/// An explicit local retry outside YouTube's native loading overlay.
class PlayerRecovery extends StatefulWidget {
  const PlayerRecovery({
    super.key,
    required this.session,
    required this.player,
    required this.typing,
    required this.onRetry,
    this.commandPending,
    this.correctionFailed,
  });
  final PartySession session;
  final YoutubePlayerController player;
  final bool typing;
  final VoidCallback onRetry;

  /// Native work still awaiting completion; buffering by itself is not a fault.
  final ValueListenable<bool>? commandPending;

  /// Failed corrections remain eligible until a current correction succeeds.
  final ValueListenable<bool>? correctionFailed;

  @override
  State<PlayerRecovery> createState() => _PlayerRecoveryState();
}

class _PlayerRecoveryState extends State<PlayerRecovery>
    with WidgetsBindingObserver {
  Timer? _deadline;
  StreamSubscription<YoutubePlayerValue>? _values;
  (String, String?, bool, String?, bool)? _title;
  bool _foreground = true;
  int _generation = 0;
  bool _timedOut = false;
  bool _routeCurrent = false;

  bool get _eligible =>
      !widget.typing &&
      _foreground &&
      _routeCurrent &&
      widget.session.ready &&
      widget.session.state.mediaId != null &&
      !isCompanionId(widget.session.state.mediaId) &&
      (_youtubeInitializing(widget.player) ||
          (widget.commandPending?.value ?? false) ||
          (widget.correctionFailed?.value ?? false));

  @override
  void initState() {
    super.initState();
    _foreground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    widget.session.addListener(_watch);
    widget.commandPending?.addListener(_watch);
    widget.correctionFailed?.addListener(_watch);
    _listen();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _routeCurrent = ModalRoute.isCurrentOf(context) ?? true;
    _watch();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (foreground == _foreground) return;
    _foreground = foreground;
    _watch();
  }

  void _listen() {
    final current = widget.player;
    _values = current.stream.listen((_) {
      if (mounted && identical(current, widget.player)) _watch();
    });
  }

  void _reset() {
    _deadline?.cancel();
    _title = null;
    _timedOut = false;
    _generation++;
  }

  void _watch() {
    final state = widget.session.state;
    // Initialization owns its deadline even while short commands come and go.
    final title = _eligible
        ? (
            state.mediaId!,
            state.mediaTitle,
            _youtubeInitializing(widget.player),
            widget.session.hostId,
            widget.session.isHost,
          )
        : null;
    if (title == _title) return;
    final wasTimedOut = _timedOut;
    _reset();
    _title = title;
    if (title != null) {
      final generation = _generation;
      _deadline = Timer(const Duration(seconds: 20), () {
        if (!mounted || generation != _generation || !_eligible) return;
        setState(() => _timedOut = true);
      });
    }
    if (wasTimedOut) setState(() {});
  }

  @override
  void didUpdateWidget(PlayerRecovery oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) {
      oldWidget.session.removeListener(_watch);
      widget.session.addListener(_watch);
      _reset();
    }
    if (oldWidget.commandPending != widget.commandPending) {
      oldWidget.commandPending?.removeListener(_watch);
      widget.commandPending?.addListener(_watch);
      _reset();
    }
    if (oldWidget.correctionFailed != widget.correctionFailed) {
      oldWidget.correctionFailed?.removeListener(_watch);
      widget.correctionFailed?.addListener(_watch);
      _reset();
    }
    if (oldWidget.player != widget.player) {
      unawaited(_values?.cancel());
      _reset();
      _listen();
    }
    _watch();
  }

  @override
  void dispose() {
    _reset();
    WidgetsBinding.instance.removeObserver(this);
    widget.commandPending?.removeListener(_watch);
    widget.correctionFailed?.removeListener(_watch);
    widget.session.removeListener(_watch);
    unawaited(_values?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_eligible || !_timedOut) return const SizedBox.shrink();
    final generation = _generation;
    return NoticeStrip(
      icon: Icons.hourglass_bottom_rounded,
      text: context.text.roomTheVideoIsSlowTo,
      action: Tooltip(
        message: context.text.roomReloadTheVideoOnThis,
        child: OutlinedButton(
          style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: () {
            if (!mounted ||
                generation != _generation ||
                !_eligible ||
                ModalRoute.isCurrentOf(context) == false) {
              return;
            }
            _title = null;
            _watch();
            widget.onRetry();
          },
          child: Text(context.text.roomRetryPlayer),
        ),
      ),
    );
  }
}

/// Lazily mounts YouTube once and keeps its native view for this room.
/// Companion-only viewers never create a WebView. PlayerSync pauses an existing
/// video when companion media is selected; hiding it must not reload its HTML.
class _RoomMedia extends StatefulWidget {
  const _RoomMedia({
    super.key,
    required this.session,
    required this.player,
    required this.showPlayer,
    required this.companion,
    required this.fileId,
    required this.typing,
    required this.app,
    required this.waitingText,
    required this.playerHeight,
    this.tightFile = false,
  });

  final PartySession session;
  final Widget player;
  final bool showPlayer;
  final bool companion;

  /// The room's video file, which plays from this phone.
  final String? fileId;
  final bool typing;

  /// Shown with [waitingText] until the host shares a title.
  final StreamingApp app;
  final String waitingText;
  final double playerHeight;
  final bool tightFile;

  @override
  State<_RoomMedia> createState() => _RoomMediaState();
}

class _RoomMediaState extends State<_RoomMedia> {
  late bool _hasPlayer;

  @override
  void initState() {
    super.initState();
    _hasPlayer = widget.showPlayer;
  }

  @override
  void didUpdateWidget(_RoomMedia oldWidget) {
    super.didUpdateWidget(oldWidget);
    _hasPlayer = _hasPlayer || widget.showPlayer;
  }

  @override
  Widget build(BuildContext context) => Stack(
    alignment: Alignment.topCenter,
    children: [
      // Gives the reactions a size when typing hides everything else.
      const SizedBox(width: double.infinity),
      if (_hasPlayer)
        Offstage(
          key: const ValueKey('youtube-stage'),
          offstage: !widget.showPlayer,
          child: TickerMode(
            enabled: widget.showPlayer,
            child: SizedBox(
              height: widget.playerHeight,
              child: _Stage(session: widget.session, player: widget.player),
            ),
          ),
        ),
      if (widget.companion)
        Offstage(
          key: const ValueKey('companion-stage'),
          offstage: widget.typing,
          child: _card(
            widget.session.isMatch
                ? MatchPanel(session: widget.session)
                : CompanionPanel(
                    session: widget.session,
                    visible: !widget.typing,
                  ),
          ),
        ),
      if (widget.fileId case final fileId?)
        FileStage(
          key: ValueKey(fileId),
          session: widget.session,
          mediaId: fileId,
          playerHeight: widget.playerHeight,
          tight: widget.tightFile,
          typing: widget.typing,
        )
      else if (!widget.showPlayer && !widget.companion && !widget.typing)
        _card(_WaitingCard(app: widget.app, text: widget.waitingText)),
      if (!widget.showPlayer)
        Positioned.fill(
          child: ReactionOverlay(
            reactions: widget.session.reactions,
            maxVisible: 5,
          ),
        ),
    ],
  );

  Widget _card(Widget child) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520),
      child: child,
    ),
  );
}

/// A room in someone's own app, before the host has named a title.
class _WaitingCard extends StatelessWidget {
  const _WaitingCard({required this.app, required this.text});
  final StreamingApp app;
  final String text;

  @override
  Widget build(BuildContext context) => GlassCard(
    radius: 28,
    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
    child: Row(
      children: [
        ExcludeSemantics(child: AppBadge(app, size: 48)),
        const SizedBox(width: 14),
        Expanded(
          child: Text(text, style: Theme.of(context).textTheme.titleMedium),
        ),
      ],
    ),
  );
}

/// The player spans the screen and stays clear of participant chrome.
class _Stage extends StatelessWidget {
  const _Stage({required this.session, required this.player});
  final PartySession session;
  final Widget player;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final empty = session.state.mediaId == null;
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // On a phone the player paints itself above the page, so nothing here
          // can show over it. It stays mounted, loading, until there's a video.
          Offstage(
            offstage: empty,
            child: Center(child: player),
          ),
          if (empty)
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.smart_display_rounded,
                    size: 44,
                    color: theme.colorScheme.outline,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    context.text.roomNothingPlayingYet,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Only an actionable correction gets a separate row. Automatic recovery
/// stays in the header without shifting the stage or chat.
class _SyncCard extends StatelessWidget {
  const _SyncCard({required this.health, required this.onResync});
  final ValueListenable<SyncHealth> health;
  final VoidCallback onResync;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: health,
      builder: (context, h, _) {
        if (h.phase != SyncPhase.stuck || h.drift == null) {
          return const SizedBox.shrink();
        }
        final n = h.secondsBehind;
        return NoticeStrip(
          icon: Icons.sync_problem_rounded,
          text: h.ahead
              ? context.text.syncYouAhead(n)
              : context.text.syncYouBehind(n),
          action: FilledButton(
            style: FilledButton.styleFrom(
              minimumSize: const Size(48, 48),
              padding: const EdgeInsets.symmetric(horizontal: 18),
            ),
            onPressed: onResync,
            child: Text(context.text.roomResyncNow),
          ),
        );
      },
    );
  }
}

/// Voice connection, hang-up and handover. Mute stays by the composer.
class _RoomControls extends StatefulWidget {
  const _RoomControls({
    required this.session,
    required this.voice,
    required this.onPassRemote,
  });
  final PartySession session;

  /// Null when the server has no voice or the room turned it off.
  final CloudflareVoice? voice;
  final VoidCallback onPassRemote;

  @override
  State<_RoomControls> createState() => _RoomControlsState();
}

class _RoomControlsState extends State<_RoomControls> {
  PartySession get session => widget.session;
  CloudflareVoice? get voice => widget.voice;
  VoidCallback get onPassRemote => widget.onPassRemote;
  int _request = 0;
  bool _joining = false;
  bool _cancelling = false;

  Future<void> _joinVoice(CloudflareVoice v) async {
    if (_joining || _cancelling) return;
    final request = ++_request;
    setState(() => _joining = true);
    try {
      await _join(
        context,
        v,
        // A TV's sound would go straight into an open microphone.
        muted: inTvMode(PrefsScope.of(context), session),
        isCurrent: () => mounted && request == _request,
      );
    } finally {
      if (mounted && request == _request) setState(() => _joining = false);
    }
  }

  Future<void> _cancelJoin(CloudflareVoice v) async {
    if (_cancelling) return;
    _request++;
    setState(() => _cancelling = true);
    try {
      await v.leave();
    } finally {
      if (mounted) {
        setState(() {
          _joining = false;
          _cancelling = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = voice;
    if (v == null) return _bar(context, null);
    return ListenableBuilder(
      listenable: v.status,
      builder: (context, _) => _bar(context, v),
    );
  }

  Widget _bar(BuildContext context, CloudflareVoice? v) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final status = v?.status.value ?? VoiceStatus.off;
    final pending = _joining || _cancelling || status == VoiceStatus.joining;
    final inCall = status == VoiceStatus.live;
    final String label;
    if (v == null) {
      label = context.text.commonCountWatching(session.members.length);
    } else if (status == VoiceStatus.failed) {
      label = v.hourlyLimitReached
          ? context.text.roomVoiceHourlyLimitReached
          : context.text.roomVoiceDidntConnect;
    } else {
      // The server's list includes this phone once its mic is live.
      label = context.text.roomVoiceCount(session.voicePeers.length);
    }
    return Container(
      constraints: const BoxConstraints(minHeight: 56),
      alignment: Alignment.center,
      color: SyncRoom.bar(s),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(20, 4, 12, 4),
        child: LayoutBuilder(
          builder: (context, constraints) => OverflowBar(
            alignment: MainAxisAlignment.spaceBetween,
            overflowAlignment: OverflowBarAlignment.center,
            spacing: SyncRoom.gutterSm,
            overflowSpacing: 4,
            children: [
              Tooltip(
                message: status == VoiceStatus.failed
                    ? v?.hourlyLimitReached == true
                          ? _voiceLimitMessage(context, v!)
                          : context.text.roomVoiceDidntConnectTapJoin
                    : '',
                child: pending
                    ? Semantics(
                        liveRegion: true,
                        label: _cancelling
                            ? context.text.roomCancellingVoiceConnection
                            : context.text.roomConnectingToVoice,
                        child: ExcludeSemantics(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const SizedBox.square(
                                dimension: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  _cancelling
                                      ? context.text.roomCancelling
                                      : context.text.roomConnecting,
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                    : inCall && inTvMode(PrefsScope.of(context), session)
                    ? HoldToTalk(v!)
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            v == null
                                ? Icons.groups_rounded
                                : Icons.graphic_eq_rounded,
                            size: 20,
                            color: inCall ? s.secondary : s.onSurfaceVariant,
                          ),
                          const SizedBox(width: 10),
                          Flexible(
                            child: Text(
                              label,
                              style: theme.textTheme.titleSmall?.copyWith(
                                color: inCall
                                    ? s.onSurface
                                    : s.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (session.isHost && session.members.length > 1) ...[
                    if (v != null ||
                        (constraints.maxWidth < 360 &&
                            MediaQuery.textScalerOf(context).scale(14) > 14))
                      Semantics(
                        label: context.text.roomPassRemote,
                        button: true,
                        onTap: onPassRemote,
                        child: ExcludeSemantics(
                          child: GlassIconButton(
                            icon: Icons.swap_horiz_rounded,
                            tooltip: context.text.roomPassRemote,
                            size: 48,
                            onPressed: onPassRemote,
                          ),
                        ),
                      )
                    else
                      Flexible(
                        child: GlassPillButton(
                          label: context.text.roomPassRemote,
                          onPressed: onPassRemote,
                        ),
                      ),
                    if (v != null) const SizedBox(width: 8),
                  ],
                  if (v != null) ...[
                    if (pending)
                      TextButton(
                        style: TextButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                        onPressed: _cancelling ? null : () => _cancelJoin(v),
                        child: Text(context.text.commonCancel),
                      )
                    else if (inCall) ...[
                      GlassIconButton(
                        size: 48,
                        icon: Icons.call_end_rounded,
                        tooltip: context.text.roomLeaveVoice,
                        color: Color.alphaBlend(
                          s.error.withValues(alpha: .18),
                          SyncRoom.bar(s),
                        ),
                        iconColor: s.error,
                        onPressed: v.leave,
                      ),
                    ] else
                      Flexible(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 48),
                          child: GlassPillButton(
                            dense: true,
                            icon: Icons.mic,
                            label: context.text.roomJoinVoice,
                            onPressed: () => _joinVoice(v),
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _voiceLimitMessage(BuildContext context, CloudflareVoice voice) {
  final generic = context.text.voiceHourlyLimit;
  final retry = voice.hourlyRetryAt;
  if (retry == null) return generic;
  const minute = 60000;
  final rounded = DateTime.fromMillisecondsSinceEpoch(
    ((retry.millisecondsSinceEpoch + minute - 1) ~/ minute) * minute,
  );
  final time = MaterialLocalizations.of(context).formatTimeOfDay(
    TimeOfDay.fromDateTime(rounded),
    alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
  );
  return context.text.roomYouveReachedTheHourlyVoice(time);
}

Future<void> _join(
  BuildContext context,
  CloudflareVoice v, {
  required bool muted,
  required bool Function() isCurrent,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    // join() reads muted when it creates the track, before publishing it.
    if (muted || PrefsScope.of(context).joinMuted) {
      await v.setMuted(true);
      if (!context.mounted || !isCurrent()) return;
    }
    await v.join();
  } catch (e) {
    if (!context.mounted || !isCurrent()) return;
    final message = switch (e) {
      ApiException(status: 429) => _voiceLimitMessage(context, v),
      ApiException(status: 403) => context.text.roomVoiceIsUnavailableInThis,
      _ => context.text.roomVoiceDidntConnectCheckYour,
    };
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }
}

/// Quick reactions; each floats up over everyone's chat.
class _Reactions extends StatelessWidget {
  const _Reactions({required this.onReact});
  final ValueChanged<String> onReact;

  static List<(String, String)> _items(AppText text) => [
    ('❤️', text.reactionHeart),
    ('😂', text.reactionLaugh),
    ('🔥', text.reactionFire),
    ('🎉', text.reactionCelebrate),
    ('👍', text.reactionThumbsUp),
  ];

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12),
    child: Center(
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            for (final (emoji, name) in _items(context.text))
              IconButton(
                icon: Text(
                  emoji,
                  textScaler: TextScaler.noScaling,
                  style: const TextStyle(
                    fontSize: 24,
                    height: 1.2,
                    fontFamilyFallback: ['Noto Color Emoji'],
                  ),
                ),
                style: IconButton.styleFrom(
                  minimumSize: const Size.square(48),
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.standard,
                ),
                tooltip: name,
                onPressed: () => onReact(emoji),
              ),
          ],
        ),
      ),
    ),
  );
}

class _ChatList extends StatelessWidget {
  const _ChatList({
    required this.session,
    required this.events,
    this.onMessageAction,
    this.onViewportChanged,
  });
  final PartySession session;
  final List<RoomEvent> events;
  final ValueChanged<ChatMessage>? onMessageAction;
  final ValueChanged<ScrollMetrics>? onViewportChanged;

  Widget _messages(BuildContext context, Widget? child) {
    final timeline = session.roomChat.timeline(events);
    final items = timeline.rows;
    if (items.isEmpty) return const _QuietChat();
    final list = ListView.builder(
      reverse: true,
      padding: const EdgeInsets.fromLTRB(
        SyncRoom.pageMargin,
        SyncRoom.gutterSm,
        SyncRoom.pageMargin,
        SyncRoom.gutterSm,
      ),
      itemCount: items.length,
      findChildIndexCallback: (key) =>
          key is ValueKey<String> ? timeline.indexOfMessage(key.value) : null,
      itemBuilder: (context, i) => switch (items[i]) {
        final ChatMessage m => _Bubble(
          key: ValueKey(m.id),
          message: m,
          session: session,
          onAction: onMessageAction,
        ),
        final RoomEvent e => _EventLine(e.text),
        _ => const SizedBox.shrink(),
      },
    );
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (event) {
        onViewportChanged?.call(event.metrics);
        return false;
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: (event) {
          onViewportChanged?.call(event.metrics);
          return false;
        },
        child: list,
      ),
    );
  }

  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: session.roomChat, builder: _messages);
}

/// Before the first message, say what the empty space is for.
class _QuietChat extends StatelessWidget {
  const _QuietChat();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, box) =>
          box.maxHeight < MediaQuery.textScalerOf(context).scale(56)
          ? const SizedBox.shrink()
          : Center(
              // Large text in a short panel can need a line more.
              child: SingleChildScrollView(
                primary: false,
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      context.text.roomSayHiToTheRoom,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleMedium,
                    ),
                    if (box.maxHeight >
                        MediaQuery.textScalerOf(context).scale(96))
                      Text(
                        context.text.roomMessagesShowHereForEveryone,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    super.key,
    required this.message,
    required this.session,
    this.onAction,
  });
  final ChatMessage message;
  final PartySession session;
  final ValueChanged<ChatMessage>? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final m = message;
    final mine = m.from.id == session.me?.id;
    final time = TimeOfDay.fromDateTime(
      DateTime.fromMillisecondsSinceEpoch(m.at),
    );
    String two(int n) => n.toString().padLeft(2, '0');
    // The name matches the sender's avatar, so a glance is enough.
    final nameColor = mine || s.brightness == Brightness.light
        ? s.primary
        : Kernel.coat(m.from.name)[1];
    final bubble = Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (mine)
            const SizedBox(width: 48)
          else ...[
            InitialsAvatar(
              name: m.from.name,
              size: 32,
              ring: m.from.id == session.hostId ? SyncRoom.mint : null,
            ),
            const SizedBox(width: SyncRoom.gutterSm),
          ],
          Expanded(
            child: Align(
              alignment: mine
                  ? AlignmentDirectional.centerEnd
                  : AlignmentDirectional.centerStart,
              child: Container(
                constraints: const BoxConstraints(maxWidth: 480),
                decoration: BoxDecoration(
                  color: mine ? s.primaryContainer : s.surfaceContainer,
                  borderRadius: BorderRadius.circular(SyncRoom.radiusXl)
                      .copyWith(
                        bottomLeft: mine ? null : const Radius.circular(6),
                        bottomRight: mine ? const Radius.circular(6) : null,
                      ),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 9),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          Flexible(
                            child: Text(
                              mine ? context.text.commonYou : m.from.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontSize: 13,
                                color: nameColor,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '${two(time.hour)}:${two(time.minute)}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: s.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        m.text,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          height: 1.28,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
    final action = onAction;
    return action == null
        ? bubble
        : GestureDetector(
            behavior: HitTestBehavior.opaque,
            onLongPress: () => action(message),
            child: bubble,
          );
  }
}

class _EventLine extends StatelessWidget {
  const _EventLine(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 24),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _LiveMic extends StatelessWidget {
  const _LiveMic(this.voice);
  final CloudflareVoice voice;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([voice.status, voice.muted]),
      builder: (context, _) {
        if (voice.status.value != VoiceStatus.live) {
          return const SizedBox.shrink();
        }
        final muted = voice.muted.value;
        return Padding(
          padding: const EdgeInsetsDirectional.only(end: 8),
          child: GlassIconButton(
            size: 50,
            icon: muted ? Icons.mic_off_rounded : Icons.mic_rounded,
            iconColor: muted ? s.error : s.secondary,
            tooltip: muted ? context.text.roomUnmute : context.text.roomMute,
            onPressed: () => voice.setMuted(!muted),
          ),
        );
      },
    );
  }
}

/// Floating chat input dock at the bottom of the room.
class _ChatDock extends StatelessWidget {
  const _ChatDock({
    required this.controller,
    required this.onSend,
    required this.voice,
    this.onReview,
  });
  final TextEditingController controller;
  final VoidCallback onSend;
  final VoidCallback? onReview;
  final CloudflareVoice? voice;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return TextFieldTapRegion(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        child: Row(
          children: [
            if (voice != null) _LiveMic(voice!),
            Expanded(
              child: Container(
                padding: const EdgeInsets.all(1),
                decoration: BoxDecoration(
                  color: s.surfaceContainer,
                  borderRadius: Glass.pill,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: controller,
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => onSend(),
                        decoration: InputDecoration(
                          hintText: context.text.roomMessageTheCrew,
                          filled: false,
                          isDense: true,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 12,
                          ),
                        ),
                      ),
                    ),
                    if (onReview != null)
                      IconButton(
                        tooltip: context.text.roomReviewMessages,
                        onPressed: onReview,
                        icon: const Icon(Icons.history),
                      ),
                    IconButton(
                      tooltip: context.text.roomSend,
                      style: IconButton.styleFrom(
                        minimumSize: const Size.square(48),
                        padding: EdgeInsets.zero,
                      ),
                      onPressed: onSend,
                      icon: CircleAvatar(
                        radius: 20,
                        backgroundColor: s.primary,
                        foregroundColor: s.onPrimary,
                        child: const Icon(Icons.arrow_upward_rounded, size: 22),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "Pass playback remote": the host picks who controls play, pause and scrub.
class _RemoteSheet extends StatefulWidget {
  const _RemoteSheet({required this.session});
  final PartySession session;

  @override
  State<_RemoteSheet> createState() => _RemoteSheetState();
}

class _RemoteSheetState extends State<_RemoteSheet> {
  PartySession get session => widget.session;
  String? _target;
  String? _unconfirmedTarget;
  int _attempt = 0;
  String? _notice;
  Timer? _deadline;
  StreamSubscription<ServerMessage>? _feedback;

  @override
  void initState() {
    super.initState();
    session.addListener(_changed);
    _feedback = session.client.messages.listen((message) {
      if (message is ServerError && _target != null) _unconfirmed();
    });
  }

  @override
  void dispose() {
    _deadline?.cancel();
    unawaited(_feedback?.cancel());
    session.removeListener(_changed);
    super.dispose();
  }

  void _unconfirmed() {
    if (!mounted || _target == null) return;
    _deadline?.cancel();
    setState(() {
      _unconfirmedTarget = _target;
      _target = null;
      _notice = appText.roomTransferNotConfirmedCheckWho;
    });
  }

  void _changed() {
    final target = _target;
    if (target == null) {
      if (_unconfirmedTarget != null &&
          session.ready &&
          session.hostId == _unconfirmedTarget) {
        _confirmed(_unconfirmedTarget!, closeSheet: false);
      }
      return;
    }
    if (session.ready && session.hostId == target) {
      _confirmed(target, closeSheet: true);
    } else if (!session.ready ||
        !session.isHost ||
        !session.members.any((m) => m.id == target)) {
      _unconfirmed();
    }
  }

  void _confirmed(String target, {required bool closeSheet}) {
    final attempt = _attempt;
    final currentRoute = ModalRoute.isCurrentOf(context) == true;
    _deadline?.cancel();
    setState(() {
      _target = null;
      _unconfirmedTarget = null;
      _notice = null;
    });
    // A late result updates the membership display in place. A covering route
    // must remain open, and an older attempt must not dismiss a newer one.
    if (!closeSheet || !currentRoute) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _attempt == attempt &&
          _target == null &&
          session.ready &&
          session.hostId == target &&
          ModalRoute.isCurrentOf(context) == true) {
        Navigator.of(context).pop();
      }
    });
  }

  void _pass(String id) {
    if (_target != null ||
        !session.ready ||
        !session.isHost ||
        id == session.hostId ||
        !session.members.any((m) => m.id == id)) {
      return;
    }
    setState(() {
      _attempt++;
      _unconfirmedTarget = null;
      _target = id;
      _notice = appText.roomWaitingForConfirmation;
    });
    _deadline = Timer(const Duration(seconds: 10), _unconfirmed);
    session.handOver(id);
    if (!session.ready) _unconfirmed();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) => SheetBody(
        children: [
          SheetHeader(
            context.text.roomPassPlaybackRemote,
            note: context.text.roomChooseWhoControlsPlayPause,
          ),
          if (_notice != null) ...[
            const SizedBox(height: 8),
            Semantics(liveRegion: true, child: Text(_notice!)),
          ],
          const SizedBox(height: 8),
          for (final m in session.members)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  InitialsAvatar(name: m.name, size: 44),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          m.id == session.me?.id
                              ? context.text.commonNameYou(m.name)
                              : m.name,
                          style: theme.textTheme.titleMedium,
                        ),
                        if (m.id == session.hostId)
                          Text(
                            context.text.roomHasTheRemoteNow,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (m.id == session.hostId)
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Icon(
                        Icons.check_circle_rounded,
                        color: scheme.primary,
                      ),
                    )
                  else
                    FilledButton.tonal(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(72, 48),
                      ),
                      onPressed:
                          session.isHost && session.ready && _target == null
                          ? () => _pass(m.id)
                          : null,
                      child: Text(context.text.roomPass),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class SyncStatsSheet extends StatefulWidget {
  const SyncStatsSheet({
    super.key,
    required this.session,
    required this.stats,
    required this.voice,
    required this.localPlaying,
    this.isCurrent,
  });
  final PartySession session;
  final DriftStats stats;
  final VoiceService voice;
  final bool Function() localPlaying;
  final bool Function()? isCurrent;

  @override
  State<SyncStatsSheet> createState() => _StatsSheetState();
}

class _StatsSheetState extends State<SyncStatsSheet> {
  late final Timer _tick;
  bool get _current => mounted && widget.isCurrent?.call() != false;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  bool _copying = false;
  String? _notice;

  String _seconds(double? v) => v == null ? '–' : '${v.toStringAsFixed(3)} s';
  String _ms(int? v) => v == null ? '–' : '$v ms';

  ({
    String status,
    String? primary,
    List<String> details,
    VoiceJoinTimings? stages,
  })
  _voicePresentation({bool forDisplay = false}) {
    final session = widget.session;
    final connected = session.status == ConnectionStatus.connected;
    final voice = widget.voice;
    final peers = session.voicePeers;
    final unmuted = peers.where((peer) => !peer.muted).length;
    final joinMs = voice.lastJoinMs;
    final timings = voice is CloudflareVoice ? voice.lastJoinTimings : null;
    final stages = timings?.totalMs == joinMs ? timings : null;
    final voiceState = voice.status.value;
    return (
      status: [
        if (voice.recovering)
          'transport reconnecting'
        else if (voiceState == VoiceStatus.live && joinMs == null)
          'transport pending'
        else
          voiceState.name,
        if (voice is CloudflareVoice && voice.hourlyLimitReached)
          'hourly voice limit reached. Try joining again later.',
        if (joinMs != null && (!forDisplay || stages == null))
          'last connection in $joinMs ms',
        if (voice.lastRecoveryMs case final ms?) 'last recovery in $ms ms',
        if (connected && session.me != null)
          '${peers.length} on mic, $unmuted unmuted',
      ].join(' · '),
      primary: stages == null
          ? null
          : "${stages.combined ? 'combined' : 'legacy'} · setup ${stages.setupMs} ms · "
                'mic ${stages.captureMs} ms · offer ${stages.offerMs} ms · '
                'publish ${stages.publishMs} ms · transport ${stages.transportMs} ms',
      details: [
        if (stages != null) ...[
          if (stages.audioRoutingMs != null && stages.iceRequestMs != null)
            'setup includes audio routing ${stages.audioRoutingMs} ms and ICE request ${stages.iceRequestMs} ms (parallel)',
          if (stages.iceTokenMs case final elapsed?)
            'ICE request includes token lookup $elapsed ms',
          if (stages.publishTokenMs case final elapsed?)
            'publish includes token lookup $elapsed ms',
          if (stages.iceHeadersMs case final elapsed?)
            'ICE request to headers $elapsed ms',
          if (stages.iceBodyMs case final elapsed?)
            'ICE response body $elapsed ms',
          if (stages.combined) ...[
            if (stages.publishHeadersMs case final elapsed?)
              'publish request to headers $elapsed ms',
            if (stages.publishBodyMs case final elapsed?)
              'publish response body $elapsed ms',
          ],
          if (stages.workerIce case final worker?)
            'ICE request includes Worker auth ${worker.authMs} ms · lookup ${worker.lookupMs} ms · room ${worker.roomMs} ms',
          if (stages.iceGatheringWaitMs != null &&
              stages.iceGatheringTimedOut != null)
            'offer includes ICE gathering wait ${stages.iceGatheringWaitMs} ms (${stages.iceGatheringTimedOut! ? 'timed out' : 'complete'})',
          if (stages.answerApplicationMs case final elapsed?)
            'publish includes answer application $elapsed ms',
          if (stages.workerPublishRoute case final worker?)
            'publish request includes Worker auth ${worker.authMs} ms · lookup ${worker.lookupMs} ms · room ${worker.roomMs} ms (room includes Worker publication phases)',
          if (stages.workerPublish case final worker?)
            'publish includes Worker quota ${worker.quotaMs} ms · session ${worker.sessionMs} ms · ownership ${worker.ownershipMs} ms · tracks ${worker.tracksMs} ms',
        ],
      ],
      stages: stages,
    );
  }

  SyncReport _snapshot() {
    final session = widget.session;
    final clock = session.client.clock;
    final connected = session.status == ConnectionStatus.connected;
    final timed = connected && clock.hasEstimate;
    final voice = _voicePresentation();
    final voiceLine = [
      voice.status,
      ?voice.primary,
      ...voice.details,
    ].join(' · ');
    return SyncReport.capture(
      stats: widget.stats,
      nowMs: DateTime.now().millisecondsSinceEpoch,
      playing:
          timed &&
          session.state.mediaId != null &&
          !isCompanionId(session.state.mediaId) &&
          session.state.playing &&
          widget.localPlaying(),
      role: session.me == null
          ? 'unknown'
          : session.isHost
          ? 'host'
          : 'guest',
      connection: session.status.name,
      voice: voiceLine,
      clockOffsetMs: timed ? clock.offsetMs : null,
      bestRttMs: timed ? clock.bestRttMs : null,
    );
  }

  Future<void> _copy() async {
    if (!_current || _copying || ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    final report = _snapshot().toText();
    setState(() {
      _copying = true;
      _notice = null;
    });
    String notice;
    try {
      await Clipboard.setData(ClipboardData(text: report));
      notice = appText.roomReportCopied;
    } catch (_) {
      notice = appText.roomCouldntCopyTryAgain;
    }
    if (!_current) return;
    setState(() {
      _copying = false;
      _notice = notice;
    });
  }

  Widget _voiceBreakdown(ThemeData theme) {
    final voice = _voicePresentation(forDisplay: true);
    final stages = voice.stages;
    final style = SyncRoom.monoSmall(theme.colorScheme.onSurfaceVariant);
    if (stages == null) return Text(voice.status, style: style);
    final path = stages.combined ? 'combined' : 'legacy';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(voice.status, style: style),
        const SizedBox(height: SyncRoom.gutterSm),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: SyncRoom.gutterSm,
          children: [
            Text(
              appText.roomLastJoinPath(path),
              style: theme.textTheme.titleSmall,
            ),
            Text(
              'Total · ${stages.totalMs} ms',
              style: theme.textTheme.titleSmall,
            ),
          ],
        ),
        const SizedBox(height: 4),
        for (final (label, elapsed) in [
          ('Setup', stages.setupMs),
          ('Microphone', stages.captureMs),
          ('Offer', stages.offerMs),
          ('Publish', stages.publishMs),
          ('Transport', stages.transportMs),
        ])
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(child: Text(label, style: theme.textTheme.bodyMedium)),
                const SizedBox(width: SyncRoom.gutterSm),
                Flexible(
                  child: Text(
                    '$elapsed ms',
                    textAlign: TextAlign.end,
                    style: style,
                  ),
                ),
              ],
            ),
          ),
        if (voice.details.isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(appText.roomTechnicalDetails),
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final detail in voice.details)
                Padding(
                  padding: const EdgeInsets.only(bottom: SyncRoom.gutterSm),
                  child: Text(detail, style: style),
                ),
            ],
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final report = _snapshot();
    final share = report.underGate;
    final guidance = switch ((report.role, report.sampleCount > 0)) {
      ('host', false) => context.text.roomHostReadingsStartWhenThis,
      ('host', true) => context.text.roomHostReadingsDescribeThisPhone,
      (_, false) => context.text.roomDriftReadingsStartWhenThis,
      (_, true) => context.text.roomGuestTarget95thPercentileBelow,
    };
    final rows = <(String, String)>[
      (context.text.roomNow, _seconds(report.currentDrift)),
      (context.text.roomMedian, _seconds(report.median)),
      (
        context.text.room95thPercentile,
        report.p95UnderTarget == true &&
                _seconds(report.p95) == _seconds(SyncReport.targetSeconds)
            ? '<${_seconds(SyncReport.targetSeconds)}'
            : _seconds(report.p95),
      ),
      (context.text.roomWorst, _seconds(report.worst)),
      (
        context.text.roomUnder025S,
        share == null
            ? '–'
            : '${(share * 100).toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '')}%',
      ),
      (context.text.roomCorrections, '${report.corrections}'),
      (context.text.roomSamples, '${report.sampleCount}'),
      (
        context.text.roomSampleSpan,
        _seconds(
          report.sampleSpanMs == null ? null : report.sampleSpanMs! / 1000,
        ),
      ),
      (
        context.text.roomLongestGap,
        _seconds(
          report.longestGapMs == null ? null : report.longestGapMs! / 1000,
        ),
      ),
      (context.text.roomClockOffset, _ms(report.clockOffsetMs)),
      (context.text.roomBestPing, _ms(report.bestRttMs)),
    ];
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetHeader(
              context.text.roomSyncStats,
              note:
                  '${report.role[0].toUpperCase()}${report.role.substring(1)}'
                  ' · ${report.connection}',
            ),
            const SizedBox(height: SyncRoom.gutterMd),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  Text(
                    guidance,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: SyncRoom.gutterMd),
                  for (final (label, value) in rows)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Flexible(
                            child: Text(
                              label,
                              style: theme.textTheme.bodyMedium,
                            ),
                          ),
                          const SizedBox(width: SyncRoom.gutterSm),
                          Flexible(
                            child: Text(
                              value,
                              textAlign: TextAlign.end,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  const Divider(),
                  Text(
                    context.text.roomVoice,
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 4),
                  _voiceBreakdown(theme),
                ],
              ),
            ),
            if (_notice case final notice?)
              Semantics(
                liveRegion: true,
                child: Padding(
                  padding: const EdgeInsets.only(top: SyncRoom.gutterSm),
                  child: Text(notice, style: theme.textTheme.bodyMedium),
                ),
              ),
            const SizedBox(height: SyncRoom.gutterMd),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: SyncRoom.gutterSm,
              runSpacing: SyncRoom.gutterSm,
              children: [
                OutlinedButton(
                  onPressed: _copying || report.sampleCount == 0
                      ? null
                      : () {
                          if (!_current ||
                              ModalRoute.of(context)?.isCurrent == false) {
                            return;
                          }
                          setState(() {
                            widget.stats.clear();
                            _notice = null;
                          });
                        },
                  child: Text(context.text.roomReset),
                ),
                FilledButton.icon(
                  icon: const Icon(Icons.content_copy),
                  label: Text(context.text.roomCopyReport),
                  onPressed: _copying ? null : _copy,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
