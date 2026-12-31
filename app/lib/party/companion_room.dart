import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb, listEquals, mapEquals;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n.dart';
import '../apps/companion.dart';
import '../apps/streaming_apps.dart';
import '../prefs/app_prefs.dart';
import '../sync/media_sync.dart';
import '../sync/protocol.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'account_room_guard.dart';
import 'auto_sync_card.dart';
import 'companion_time.dart';
import 'companion_time_dialog.dart';
import 'netflix_episode_sheet.dart';
import 'netflix_options.dart';
import 'netflix_title_editor.dart' show netflixShowName;
import 'party_session.dart';
import 'tv_mode.dart';
import 'watch_controls.dart';
import 'watching_together.dart';

/// Companion mode: the title plays in each viewer's own streaming app.
/// SyncRoom gives the link, a shared 3-2-1, the host's clock and an
/// "I'm at 12:34" nudge, while chat and voice carry on.

/// The big countdown text for [remainingMs] until playback starts:
/// "Get ready" while the slack before 3 runs, then "3", "2", "1"; null once
/// it has started (or none is pending).
String? countdownLabel(int remainingMs) {
  if (remainingMs <= 0) return null;
  if (remainingMs > 3000) return appText.companionGetReady;
  return '${(remainingMs / 1000).ceil()}';
}

/// "4s", "1:05" for a span of whole seconds.
String _span(int seconds) {
  if (seconds < 60) return appText.secondsShort(seconds);
  final m = seconds ~/ 60;
  final s = (seconds % 60).toString().padLeft(2, '0');
  return '$m:$s';
}

/// What to do about being [diffSeconds] off the host (+ = ahead).
String offsetAdvice(double diffSeconds) {
  final n = diffSeconds.round();
  if (n == 0) return appText.companionYoureInSyncWithThe;
  if (n > 0) return appText.companionYoureSpanAheadPauseFor(_span(n));
  return appText.companionYoureSpanBehindSkipAhead(_span(-n));
}

/// A member chip's offset: "4s ahead", "2s behind", "in sync".
String offsetChip(double diffSeconds) {
  final n = diffSeconds.round();
  if (n == 0) return appText.companionInSync;
  return n > 0
      ? appText.companionSpanAhead(_span(n))
      : appText.companionSpanBehind(_span(-n));
}

/// How far a report is off the room clock at the moment it was made.
double reportOffset(PositionReport r, PlaybackState room) =>
    r.pos - room.expectedPosition(r.at);

/// Opens a URL outside SyncRoom; true when something opened.
typedef UrlOpener = Future<bool> Function(Uri uri);

/// The default [UrlOpener].
Future<bool> openOutside(Uri uri) async {
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}

// Use the viewer's storefront. Legacy JioCinema rooms share JioHotstar's appId.
const _appleStoreIds = {
  'netflix': '363590051',
  'prime': '545519333',
  'jiohotstar': '934459219',
  'appletv': '1174078549',
  'zee5': '743691886',
  'sonyliv': '587794258',
  'disneyplus': '1446075923',
  'hbomax': '1666653815',
  'willow': '370916083',
  'skygo': '446086440',
  'now': '512266300',
  'kayo': '1434518367',
  'shahid': '879915134',
  'starzplay': '962284784',
  'osnplus': '862390640',
  'cricbuzz': '360466413',
};

/// Where to get [app] when it isn't installed.
Uri? storeFor(CompanionApp app, TargetPlatform platform) {
  if (kIsWeb) return null;
  if (platform == TargetPlatform.android) return Uri.parse(app.storeUrl);
  final id = _appleStoreIds[app.appId];
  if (platform == TargetPlatform.iOS && id != null) {
    return Uri.https('apps.apple.com', '/app/id$id');
  }
  return null;
}

// Chat and voice notifications do not change companion controls.
typedef _PanelInputs = (
  PlaybackState,
  bool,
  bool,
  String?,
  Member?,
  List<Member>,
  bool,
  String?,
);

/// Shown in the room instead of the YouTube player while the room's media
/// is a companion title.
class CompanionPanel extends StatefulWidget {
  const CompanionPanel({
    super.key,
    required this.session,
    this.openUrl = openOutside,
    this.visible = true,
    this.media = const AndroidMediaSync(),
  });
  final PartySession session;
  final UrlOpener openUrl;
  final MediaSync media;
  final bool visible;

  @override
  State<CompanionPanel> createState() => _CompanionPanelState();
}

class _CompanionPanelState extends State<CompanionPanel>
    with WidgetsBindingObserver {
  Timer? _tick;
  late StreamSubscription<ServerMessage> _clockUpdates;
  int? _scheduledOffset;
  DialogRoute<void>? _editor;
  late AppPrefs _prefs;
  int? _generation;
  bool Function()? _editorCurrent;
  late _PanelInputs _inputs;
  Map<String, PositionReport> _reports = const {};
  bool _foreground = true;
  bool _manual = false;
  bool _choosingPlace = false;
  PlaybackState? _pendingControl;
  Timer? _controlTimeout;
  Map<String, String> _readiness = const {};
  List<PauseRequest> _requests = const [];

  /// The stepper reads as the room clock plus this many seconds: the
  /// viewer nudges it until it matches their app, and that is the offset.
  double _delta = 0;

  /// The host's chosen countdown, kept while they step the time.
  int _delay = countdownMs;

  /// The state version of the countdown we watched, for the "Go!" beat.
  int? _countdownVersion;
  PlaybackState? _previousState;
  final _reportsBeforeReconnect = Set<PositionReport>.identity();

  PartySession get session => widget.session;

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    _foreground =
        binding.lifecycleState == null ||
        binding.lifecycleState == AppLifecycleState.resumed;
    binding.addObserver(this);
    _listen();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _prefs = PrefsScope.of(context);
    _generation ??= _prefs.accountGeneration;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (_foreground == foreground) return;
    _tick?.cancel();
    setState(() => _foreground = foreground);
    _countdownVersion = null;
    if (foreground &&
        CompanionApp.forMediaId(session.state.mediaId)?.appId == 'netflix') {
      session.refreshCompanionClock();
    }
  }

  @override
  void didUpdateWidget(CompanionPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != session) {
      oldWidget.session.removeListener(_sessionChanged);
      unawaited(_clockUpdates.cancel());
      _invalidateEditor();
      _previousState = null;
      _generation = _prefs.accountGeneration;
      _countdownVersion = null;
      _manual = false;
      _controlTimeout?.cancel();
      _pendingControl = null;
      _reportsBeforeReconnect.clear();
      _listen();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    session.removeListener(_sessionChanged);
    unawaited(_clockUpdates.cancel());
    _invalidateEditor();
    _tick?.cancel();
    _controlTimeout?.cancel();
    super.dispose();
  }

  _PanelInputs get _currentInputs => (
    session.state,
    session.ready,
    session.clockReady,
    session.hostId,
    session.me,
    session.members,
    session.watchTogether,
    session.lastChangeBy,
  );

  void _listen() {
    _inputs = _currentInputs;
    _reports = Map.of(session.positionReports);
    _readiness = Map.of(session.watchReadiness);
    _requests = List.of(session.pauseRequests);
    _rememberReportsBeforeReconnect();
    session.addListener(_sessionChanged);
    // The room only rebuilds for its first clock estimate. A later, better
    // sample can move a countdown beat before our scheduled wake-up.
    _clockUpdates = session.client.messages.listen((message) {
      if (message is Pong &&
          _tick?.isActive == true &&
          _scheduledOffset != session.client.clock.offsetMs) {
        setState(() {});
      }
    });
  }

  void _sessionChanged() {
    final inputs = _currentInputs;
    if (inputs == _inputs &&
        mapEquals(_reports, session.positionReports) &&
        mapEquals(_readiness, session.watchReadiness) &&
        listEquals(_requests, session.pauseRequests)) {
      return;
    }
    _inputs = inputs;
    _reports = Map.of(session.positionReports);
    _readiness = Map.of(session.watchReadiness);
    _requests = List.of(session.pauseRequests);
    _rememberReportsBeforeReconnect();
    if (_editorCurrent?.call() == false) _invalidateEditor();
    setState(() {});
  }

  // Invalidate synchronously, even when a disconnect and welcome arrive in
  // the same frame. Remove only the route we own, never a covering route.
  void _invalidateEditor() {
    final route = _editor;
    if (route == null) return;
    _editor = null;
    _editorCurrent = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  void _rememberReportsBeforeReconnect() {
    _reportsBeforeReconnect.removeWhere(
      (report) => !session.positionReports.values.contains(report),
    );
    if (!session.ready) {
      _reportsBeforeReconnect.addAll(session.positionReports.values);
    }
    if (!session.ready || !session.clockReady) {
      _countdownVersion = null;
    }
  }

  Future<void> _open(CompanionApp app) async {
    final room = session;
    final initial = room.state;
    final mediaId = initial.mediaId;
    if (mediaId == null || CompanionApp.forMediaId(mediaId) != app) return;
    bool sameTitle() =>
        room == session &&
        room.ready &&
        room.isCurrent?.call() != false &&
        room.state.mediaId == mediaId &&
        room.state.mediaTitle == initial.mediaTitle;

    if (!sameTitle()) return;
    if (app == CompanionApp.unknown) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(appText.companionUpdateThisAppToOpen)),
      );
      return;
    }
    final store = storeFor(app, Theme.of(context).platform);
    final title = initial.mediaTitle;
    final query = app.appId == 'netflix' && title != null
        ? netflixShowName(title)
        : title;
    if (await widget.openUrl(app.launchUri(mediaId, query))) {
      return;
    }
    if (!mounted || !sameTitle()) return;
    if (store != null && await widget.openUrl(store)) return;
    if (!mounted || !sameTitle()) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(appText.commonCouldntOpenAppOnThis(app.name))),
    );
  }

  void _choosePlace(WatchPlace place) {
    setState(() => _choosingPlace = false);
    // Whatever was said before, the TV's sound now shares the room with us.
    if (place.isBigScreen) unawaited(session.voice?.setMuted(true));
    unawaited(_prefs.setWatchPlace(place));
  }

  double _mine(double room) {
    final value = room + _delta;
    if (value < 0) return 0;
    // Subtracting then adding a fractional room position can land a fraction
    // of a microsecond below the intended whole second. formatClock floors.
    final whole = value.roundToDouble();
    return (value - whole).abs() < 0.0000001 ? whole : value;
  }

  bool _positionReady(PartySession source, PlaybackState snapshot) =>
      mounted &&
      source == session &&
      source.isCurrent?.call() != false &&
      _prefs.roomsAllowed &&
      _generation == _prefs.accountGeneration &&
      source.ready &&
      (_foreground || snapshot.mediaId?.startsWith('nf:') != true) &&
      identical(source.state, snapshot) &&
      (!snapshot.playing || source.clockReady);

  double _readPosition(PartySession source, PlaybackState snapshot) =>
      snapshot.playing
      ? snapshot.expectedPosition(source.serverNow())
      : snapshot.position;

  void _edit(PartySession source, PlaybackState snapshot) {
    if (_editor != null || !_positionReady(source, snapshot)) return;
    final host = source.hostId;
    final viewer = source.me?.id;
    final prefs = _prefs;
    final generation = _generation!;
    bool valid() {
      final latest = source.state;
      if (!_positionReady(source, latest) ||
          source.hostId != host ||
          source.me?.id != viewer ||
          latest.playing != snapshot.playing) {
        return false;
      }
      return identical(latest, snapshot) ||
          sameCompanionPosition(
            snapshot,
            latest,
            latest.playing ? source.serverNow() : latest.refTime,
          );
    }

    late final DialogRoute<void> route;
    route = DialogRoute<void>(
      context: context,
      builder: (_) => AccountRoomGuard(
        prefs: prefs,
        generation: generation,
        builder: (dialogContext, current) => CompanionTimeDialog(
          onConfirm: (seconds) {
            if (!current() || !route.isCurrent) return;
            if (identical(_editor, route) && valid()) {
              final room = _readPosition(source, source.state);
              setState(() => _delta = seconds - room);
            }
            Navigator.of(dialogContext).pop();
          },
        ),
      ),
    );
    _editor = route;
    _editorCurrent = valid;
    unawaited(
      Navigator.of(context).push(route).whenComplete(() {
        if (identical(_editor, route)) {
          _editor = null;
          _editorCurrent = null;
        }
      }),
    );
  }

  void _report(PartySession source, PlaybackState snapshot) {
    if (!_positionReady(source, snapshot)) return;
    final position = _mine(_readPosition(source, snapshot));
    if (position <= maxCompanionSeconds) source.reportPosition(position);
  }

  void _pause(
    PartySession source,
    PlaybackState snapshot, {
    bool cancelCountdown = false,
  }) {
    if (!_positionReady(source, snapshot) || !source.isHost) return;
    final now = source.serverNow();
    if ((snapshot.countdownRemaining(now) > 0) == cancelCountdown &&
        _beginControl(source, snapshot)) {
      source.pause(snapshot.expectedPosition(now));
    }
  }

  // A second tap can arrive before the next frame disables the button.
  // Wait for an authoritative update, a disconnect or a retry timeout.
  bool _beginControl(PartySession source, PlaybackState snapshot) {
    if (!_positionReady(source, snapshot) || !source.isHost) return false;
    if (snapshot.mediaId?.startsWith('nf:') != true) return true;
    if (identical(_pendingControl, snapshot)) return false;
    _controlTimeout?.cancel();
    setState(() => _pendingControl = snapshot);
    _controlTimeout = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _pendingControl = null);
    });
    return true;
  }

  void _countdown(PartySession source, PlaybackState snapshot) {
    if (!_positionReady(source, snapshot) || !source.isHost) return;
    final now = snapshot.playing ? source.serverNow() : snapshot.refTime;
    if (snapshot.countdownRemaining(now) > 0) return;
    final position = _mine(snapshot.expectedPosition(now));
    if (position <= maxCompanionSeconds && _beginControl(source, snapshot)) {
      source.countdown(position);
    }
    // Keep the adjustment until an authoritative playback update rebases it.
  }

  // One wake-up at the next visible change, with no polling while idle.
  void _scheduleRefresh({
    required bool visible,
    required bool together,
    required PlaybackState state,
    required int now,
    required int? reportTime,
    required Iterable<PositionReport> reports,
    required bool justStarted,
  }) {
    _tick?.cancel();
    _tick = null;
    if (!visible) return;
    int? delay;
    void schedule(int ms) {
      if (ms > 0 && (delay == null || ms < delay!)) delay = ms;
    }

    if (session.ready && session.clockReady && state.playing) {
      final remaining = state.countdownRemaining(now);
      if (remaining > 0) {
        schedule(
          !together && remaining > 3000
              ? remaining - 3000
              : (remaining - 1) % 1000 + 1,
        );
      } else {
        if (justStarted) {
          schedule((together ? 1000 : 1500) - (now - state.refTime));
        }
        final room = state.expectedPosition(now);
        if (state.rate > 0) {
          void nextSecond(double value) {
            // A fractional manual adjustment can cross a different boundary.
            final ms = (value.floor() + 1 - value) * 1000 / state.rate;
            schedule((ms - 1e-7).ceil().clamp(1, 0x7fffffff));
          }

          if (!justStarted) nextSecond(room);
          nextSecond(_mine(room));
        }
      }
    }
    if (reportTime != null) {
      for (final report in reports) {
        final age = reportTime - report.at;
        final interval = age >= 3600000 ? 60000 : 1000;
        schedule(age < 0 ? -age : interval - age % interval);
      }
    }
    if (delay case final ms?) {
      _scheduledOffset = session.client.clock.offsetMs;
      _tick = Timer(Duration(milliseconds: ms), () {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final source = session;
    final state = source.state;
    final netflix = state.mediaId?.startsWith('nf:') == true;
    final together = netflix && source.watchTogether;
    final calibrated =
        source.ready && source.clockReady && (!netflix || _foreground);
    if (!source.ready || !source.isHost || !identical(_pendingControl, state)) {
      _pendingControl = null;
    }
    // A paused position is fixed. A playing one needs a measured server clock;
    // until then retain only the authoritative snapshot, never local wall time.
    final reportTime = source.clockReady ? source.serverNow() : null;
    final now = calibrated ? reportTime! : state.refTime;
    if (_previousState == null ||
        !sameCompanionPosition(_previousState!, state, now)) {
      _delta = 0;
      _delay = countdownMs;
      _countdownVersion = null;
    }
    _previousState = state;
    final app = CompanionApp.forMediaId(state.mediaId);
    if (app == null) {
      _tick?.cancel();
      return const SizedBox.shrink();
    }
    final badge = StreamingApp.forRoom(app.appId);
    final room = state.expectedPosition(now);
    final remaining = calibrated ? state.countdownRemaining(now) : 0;
    // A sheet or a trip out of the app can hide the cue. A returning viewer
    // must have actually seen this version counting down to get a Play beat.
    final visible =
        _foreground &&
        widget.visible &&
        (ModalRoute.isCurrentOf(context) ?? true);
    if (!calibrated || !visible) _countdownVersion = null;
    if (remaining > 0 && visible) _countdownVersion = state.version;
    final justStarted =
        calibrated &&
        _countdownVersion == state.version &&
        remaining == 0 &&
        state.playing &&
        now - state.refTime < (together ? 1000 : 1500);
    final big = together && remaining > 0
        ? '${(remaining / 1000).ceil()}'
        : countdownLabel(remaining) ??
              (justStarted ? context.text.companionPlay : null);
    final title = state.mediaTitle ?? app.name;
    final place = _prefs.watchPlace;
    final tv = place?.isBigScreen == true;
    // "your TV" or "your laptop": where this viewer presses play.
    final screen = place == WatchPlace.laptop
        ? context.text.companionYourLaptop
        : context.text.companionYourTv;
    final player = tv ? screen : app.name;
    final playIn = tv
        ? context.text.companionOnScreen(screen)
        : context.text.companionInApp(app.name);
    final manual = _manual;
    final adjust = !netflix || manual || tv;
    final adjustment = _delta;
    final canAct = _positionReady(source, state);
    final canControl = canAct && source.isHost && _pendingControl == null;
    final canEdit = canControl && remaining == 0;
    final actor = source.members
        .where((m) => m.id == source.lastChangeBy)
        .firstOrNull;
    final status = state.playing && !calibrated
        ? context.text.commonMatchingClocks
        : state.playing
        ? context.text.companionPlaying
        : together
        ? watchStatus(source)
        : actor != null && actor.id != source.me?.id
        ? context.text.roomTimeSetBy(actor.name)
        : context.text.commonPaused;

    String advice() {
      if (state.playing && !calibrated) {
        return context.text.companionWaitingForTheRoomClock;
      }
      if (remaining > 0) {
        if (together) {
          return context.text.companionPressPlayAtTimeLocal(
            watchDeadline(source),
            player,
            formatClock(room),
          );
        }
        return context.text.companionPressPlayWhereWhenThe(playIn);
      }
      if (justStarted) return context.text.companionPressPlayWhereNow(playIn);
      if (adjust && _mine(room) > maxCompanionSeconds) {
        return context.text.companionChooseATimeUpTo;
      }
      if (adjust && _delta.round() != 0) return offsetAdvice(_delta);
      if (together && !state.playing && !adjust) {
        final mine = source.watchReadiness[source.me?.id];
        if (mine == 'ready') {
          return context.text.companionPressPlayInNetflixWhen;
        }
        if (mine == 'wait') {
          return context.text.companionPauseNetflixHereWhenYoure;
        }
        final changed = actor != null && actor.id != source.me?.id
            ? '${context.text.roomTimeSetBy(actor.name)}. '
            : '';
        return '$changed${context.text.roomPauseAndCheckIn}';
      }
      if (netflix && !adjust && session.isHost) {
        return state.playing
            ? context.text.companionEveryoneControlsTheirOwnNetflix
            : context.text.companionPauseNetflixAtPositionThen(
                formatClock(room),
              );
      }
      if (session.isHost) {
        return tv && state.playing
            ? context.text.companionMatchImAtToScreen(screen)
            : tv
            ? context.text.companionMatchImAtToScreenThen(screen)
            : context.text.companionMatchYourTimeThenCount;
      }
      return state.playing
          ? context.text.companionMatchPlayerToTheHost(player)
          : context.text.companionPausePlayerAtPositionWait(
              player,
              formatClock(room),
            );
    }

    final reports = [
      for (final m in session.members)
        if (session.positionReports[m.id] case final r?) (m, r),
    ];
    _scheduleRefresh(
      visible: visible,
      together: together,
      state: state,
      now: now,
      reportTime: reportTime,
      reports: reports.map((pair) => pair.$2),
      justStarted: justStarted,
    );
    final ready = _positionReady(source, state);
    final canShare = ready && _mine(room) <= maxCompanionSeconds;
    final reportLabel = session.positionReports.containsKey(session.me?.id)
        ? context.text.companionShareAgain
        : context.text.companionImHere;

    Widget reportChip(Member member, PositionReport report) {
      final ageMs = reportTime == null ? -1 : reportTime - report.at;
      final seconds = ageMs ~/ 1000;
      final String age;
      if (seconds < 1) {
        age = context.text.commonJustNow;
      } else if (seconds < 60) {
        age = context.text.companionSecondsSAgo(seconds);
      } else if (seconds < 3600) {
        age = context.text.companionMinutesMSecondsSAgo(
          seconds ~/ 60,
          seconds % 60,
        );
      } else {
        age = context.text.companionHoursHMinutesMAgo(
          seconds ~/ 3600,
          (seconds % 3600) ~/ 60,
        );
      }
      final beforeReconnect = _reportsBeforeReconnect.contains(report);
      final old = ageMs < 0 || ageMs >= 30000 || beforeReconnect;
      final when = ageMs < 0
          ? context.text.companionReportTimeUnavailable
          : beforeReconnect
          ? context.text.companionBeforeReconnectAge(age)
          : old
          ? context.text.companionOlderReportAge(age)
          : context.text.companionReportedAge(age);
      final offset = reportOffset(report, session.clockForReport(report));
      final label =
          '${member.id == session.me?.id ? context.text.commonYou : member.name} '
          '${offsetChip(offset)}';
      return _ReportChip(
        name: member.name,
        label: label,
        when: when,
        color: old
            ? s.onSurfaceVariant
            : offset.round() == 0
            ? s.secondary
            : s.tertiary,
      );
    }

    final clock = Text(
      formatClock(room),
      key: const ValueKey('host-clock'),
      style: SyncRoom.clock(s.onSurface, size: tv ? 72 : 56),
    );
    final choosing = _choosingPlace || (place == null && big == null);
    final options = !source.ready
        ? null
        : () {
            if (!mounted ||
                session != source ||
                !identical(source.state, state)) {
              return;
            }
            showNetflixOptions(
              context,
              source,
              openUrl: widget.openUrl,
              store: storeFor(app, Theme.of(context).platform),
            );
          };
    Widget stepper(ValueChanged<int> onStep) {
      final onEdit = ready ? () => _edit(source, state) : null;
      final onSend = canShare ? () => _report(source, state) : null;
      return tv
          ? TvPosition(
              value: _mine(room),
              onStep: onStep,
              onEdit: onEdit,
              onSend: onSend,
            )
          : _Stepper(
              service: app.name,
              value: _mine(room),
              onStep: onStep,
              onEdit: onEdit,
              onSend: onSend,
              reportLabel: reportLabel,
            );
    }

    final open = !source.ready
        ? null
        : () {
            if (mounted &&
                session == source &&
                identical(source.state, state)) {
              _open(app);
            }
          };
    final paused = !state.playing;
    // Someone who only follows the host has one thing to do: open the app.
    final openFirst = !tv && !source.isHost && !together && remaining == 0;
    final tiles = [
      if (!tv && !openFirst)
        ActionTile(
          icon: Icons.open_in_new_rounded,
          label: context.text.commonOpenApp(app.name),
          onTap: open,
        ),
      if (netflix && !tv)
        ActionTile(
          icon: _manual ? Icons.expand_less_rounded : Icons.schedule_rounded,
          label: _manual
              ? context.text.companionHideMyTime
              : context.text.companionMyTime,
          onTap: () => setState(() => _manual = !_manual),
        ),
      if (netflix &&
          !source.isHost &&
          (!together || remaining == 0 && !justStarted))
        ActionTile(
          icon: Icons.fast_forward_rounded,
          label: context.text.companionCatchUp,
          onTap: !canAct
              ? null
              : () {
                  if (_positionReady(source, state) && !source.isHost) {
                    showCompanionCatchUp(context, source);
                  }
                },
        ),
      if (netflix && source.isHost)
        ActionTile(
          icon: Icons.movie_outlined,
          label: context.text.commonChangeTitle,
          onTap: source.ready && _pendingControl == null
              ? () {
                  if (mounted &&
                      session == source &&
                      source.isHost &&
                      identical(source.state, state)) {
                    showNetflixEpisodeSheet(context, source);
                  }
                }
              : null,
        ),
    ];
    final count = source.members.length;
    final counting = big != null;
    // Text over the countdown's violet needs more light than a caption.
    final quiet = counting ? const Color(0xFFE6DCFF) : s.onSurfaceVariant;

    final header = Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 10, 6, 10),
      child: Row(
        children: [
          ExcludeSemantics(child: AppBadge(badge, size: 40)),
          const SizedBox(width: 12),
          Expanded(
            child: Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(12),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => showWatchingTogether(context, source),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium,
                      ),
                      Text(
                        !source.ready
                            ? context.text.commonReconnecting
                            : tv
                            ? context.text.companionPlayingOnScreen(screen)
                            : context.text.companionCountWatchingOnApp(
                                count,
                                app.name,
                              ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: quiet,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (place != null && !choosing)
            IconButton(
              tooltip: context.text.commonChangeWhereYoureWatching,
              onPressed: () => setState(() => _choosingPlace = true),
              color: quiet,
              icon: Icon(place.icon, size: 22),
            ),
          if (netflix)
            IconButton(
              tooltip: context.text.companionNetflixOptions,
              onPressed: options,
              color: quiet,
              icon: const Icon(Icons.more_horiz_rounded),
            ),
        ],
      ),
    );

    final Widget reading;
    if (big != null) {
      reading = Text(
        big,
        semanticsLabel: justStarted
            ? context.text.companionPlayWhereNow(playIn)
            : together
            ? context.text.companionCountdownStartedPlayAtTime(
                watchDeadline(source),
              )
            : null,
        key: const ValueKey('countdown'),
        style: SyncRoom.clock(
          Colors.white,
          size: int.tryParse(big) == null ? 64 : 120,
        ).copyWith(fontWeight: FontWeight.w700),
      );
    } else {
      final setTime = netflix && source.isHost;
      reading = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            liveRegion: true,
            child: _Status(
              status,
              color: state.playing && calibrated
                  ? s.secondary
                  : s.onSurfaceVariant,
            ),
          ),
          if (setTime)
            Tooltip(
              message: context.text.commonSetStartingTime,
              child: TextButton(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                onPressed: !canEdit
                    ? null
                    : () {
                        if (_positionReady(source, state) && source.isHost) {
                          showCompanionStartTime(context, source);
                        }
                      },
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Balances the pencil, so the time itself is centred.
                    const SizedBox(width: 26),
                    Flexible(
                      child: FittedBox(fit: BoxFit.scaleDown, child: clock),
                    ),
                    const SizedBox(width: 8),
                    Icon(
                      Icons.edit_outlined,
                      size: 18,
                      color: canEdit ? s.primary : s.outline,
                    ),
                  ],
                ),
              ),
            )
          else
            FittedBox(fit: BoxFit.scaleDown, child: clock),
        ],
      );
    }

    const gap = SizedBox(height: 14);
    final timeRows = [
      if (adjust) ...[
        gap,
        stepper((d) {
          if (!mounted ||
              source != session ||
              !identical(state, source.state)) {
            return;
          }
          final live = state.playing && ready && _positionReady(source, state)
              ? _readPosition(source, state)
              : room;
          final target = _mine(live) + d;
          if (target < 0 || (target > maxCompanionSeconds && d > 0)) return;
          setState(() => _delta = target - live);
        }),
        if (_mine(room) > maxReportPosition)
          HelperText(context.text.companionTimesCantGoPast48),
      ],
    ];
    final controls = [
      if (together &&
          remaining == 0 &&
          !justStarted &&
          (!state.playing || calibrated)) ...[
        gap,
        WatchControls(
          key: ValueKey((
            source,
            state,
            source.hostId,
            source.me?.id,
            adjust,
            _delta,
          )),
          session: source,
          position: adjust ? _mine(room) : room,
          readPosition: () {
            final live = _readPosition(source, state);
            return adjust ? _mine(live) : live;
          },
          manual: adjust,
          delay: _delay,
          onDelay: (ms) => setState(() => _delay = ms),
          canAct: () =>
              _positionReady(source, state) &&
              _manual == manual &&
              _prefs.watchPlace == place &&
              _delta == adjustment &&
              source.clockReady &&
              _pendingControl == null,
          beginControl: () => _beginControl(source, state),
        ),
      ] else if (session.isHost && (!together || remaining > 0)) ...[
        gap,
        if (netflix && remaining > 0)
          Center(
            child: FilledButton.tonal(
              style: FilledButton.styleFrom(
                backgroundColor: Colors.white.withValues(alpha: .18),
                foregroundColor: Colors.white,
              ),
              onPressed: canControl
                  ? () => _pause(source, state, cancelCountdown: true)
                  : null,
              child: Text(context.text.companionCancelCountdown),
            ),
          )
        else if (netflix && state.playing && !adjust)
          FilledButton.tonalIcon(
            onPressed: canControl ? () => _pause(source, state) : null,
            icon: const Icon(Icons.pause_rounded, size: 20),
            label: Text(context.text.commonPauseForEveryone),
          )
        else
          Row(
            children: [
              Expanded(
                child: PrimaryPill(
                  label: _mine(room).floor() == 0
                      ? context.text.companionStart321
                      : context.text.companionStart321From(
                          formatClock(_mine(room)),
                        ),
                  icon: Icons.timer_outlined,
                  onPressed: !canEdit || !canShare
                      ? null
                      : () => _countdown(source, state),
                ),
              ),
              if (state.playing && remaining == 0) ...[
                const SizedBox(width: 10),
                GlassIconButton(
                  icon: Icons.pause_rounded,
                  tooltip: context.text.commonPauseForEveryone,
                  size: 52,
                  onPressed: canControl ? () => _pause(source, state) : null,
                ),
              ],
            ],
          ),
      ] else if (openFirst) ...[
        gap,
        if (paused || !netflix)
          PrimaryPill(
            label: context.text.commonOpenApp(app.name),
            icon: Icons.open_in_new_rounded,
            onPressed: open,
          )
        else
          FilledButton.tonalIcon(
            onPressed: open,
            icon: const Icon(Icons.open_in_new_rounded, size: 20),
            label: Text(context.text.commonOpenApp(app.name)),
          ),
      ],
    ];
    // On a TV the clock and time rows fill the screen. While it plays, pausing
    // comes first: it's what someone reaches for in a hurry.
    final controlsFirst = tv && state.playing && remaining == 0;
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (choosing) ...[
          WatchPlacePrompt(selected: place, onSelected: _choosePlace),
          gap,
        ],
        Center(
          child: counting
              ? FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Semantics(liveRegion: true, child: reading),
                )
              : reading,
        ),
        Padding(
          padding: EdgeInsets.only(top: counting ? 8 : 4),
          child: Text(
            advice(),
            textAlign: TextAlign.center,
            style: counting
                ? theme.textTheme.titleMedium
                : theme.textTheme.bodyMedium?.copyWith(
                    color: s.onSurfaceVariant,
                  ),
          ),
        ),
        if (controlsFirst) ...controls,
        ...timeRows,
        if (!controlsFirst) ...controls,
        // While it counts there is nothing else worth tapping.
        if (tiles.isNotEmpty && !(counting && together)) ...[
          const SizedBox(height: 10),
          if (tiles.length == 1)
            GlassPillButton(
              icon: tiles.single.icon,
              label: tiles.single.label,
              onPressed: tiles.single.onTap,
            )
          else
            ActionTiles(tiles),
        ],
        // On a TV or laptop, this phone's own app isn't what they're watching.
        // The key keeps it following while the rows around it come and go.
        if (!tv && widget.media.supports(app))
          AutoSyncCard(
            key: const ValueKey('auto-sync'),
            session: source,
            media: widget.media,
            app: app,
            offer: !counting,
          ),
        if (reports.isNotEmpty && !counting) ...[
          gap,
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [for (final (m, r) in reports) reportChip(m, r)],
          ),
        ],
      ],
    );
    return KeepAwake(
      enabled: tv && _foreground && keepsScreenAwake(state, room),
      child: AnimatedContainer(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 250),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(28),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: counting
                ? const [Color(0xFF4A22CC), Color(0xFF7A35EE)]
                : [Glass.fill(s), Glass.fill(s)],
          ),
        ),
        child: Material(
          color: Colors.transparent,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ColoredBox(
                color: counting ? Colors.transparent : s.surfaceContainer,
                child: header,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
                child: body,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Playing" or "Paused", with a dot that says it at a glance.
class _Status extends StatelessWidget {
  const _Status(this.text, {required this.color});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      DecoratedBox(
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        child: const SizedBox.square(dimension: 7),
      ),
      const SizedBox(width: 6),
      Flexible(
        child: Text(
          text,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: color, fontWeight: FontWeight.w700),
        ),
      ),
    ],
  );
}

/// Where someone said they were, and how long ago they said it.
class _ReportChip extends StatelessWidget {
  const _ReportChip({
    required this.name,
    required this.label,
    required this.when,
    required this.color,
  });
  final String name;
  final String label;
  final String when;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    return Semantics(
      container: true,
      label: '$label, $when',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsetsDirectional.fromSTEB(6, 6, 14, 6),
        decoration: BoxDecoration(
          color: s.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(22),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            InitialsAvatar(name: name, size: 32),
            const SizedBox(width: 8),
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: theme.textTheme.labelMedium?.copyWith(color: color),
                  ),
                  Text(
                    when,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: s.onSurfaceVariant,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Nudge the time until it matches the streaming app, then share it.
class _Stepper extends StatelessWidget {
  const _Stepper({
    required this.service,
    required this.value,
    required this.onStep,
    required this.onEdit,
    required this.onSend,
    required this.reportLabel,
  });
  final String service;
  final double value;
  final ValueChanged<int> onStep;
  final VoidCallback? onEdit;
  final VoidCallback? onSend;
  final String reportLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final time = Tooltip(
      message: context.text.companionEditManualTime,
      child: InkWell(
        onTap: onEdit,
        borderRadius: BorderRadius.circular(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                context.text.companionYourTimeInService(service),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: s.onSurfaceVariant,
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        formatClock(value),
                        key: const ValueKey('my-clock'),
                        style: SyncRoom.clock(s.onSurface, size: 26),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(Icons.edit_outlined, size: 18, color: s.primary),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    final send = Semantics(
      container: true,
      label: reportLabel,
      hint: context.text.companionShareYourAdjustedPositionIn,
      button: true,
      enabled: onSend != null,
      onTap: onSend,
      excludeSemantics: true,
      child: GlassPillButton(label: reportLabel, onPressed: onSend),
    );
    return _Inset(
      child: LayoutBuilder(
        builder: (context, bounds) {
          final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (bounds.maxWidth >= 260 * scale)
                Row(
                  children: [
                    Expanded(child: time),
                    const SizedBox(width: 12),
                    send,
                  ],
                )
              else ...[
                time,
                const SizedBox(height: 8),
                send,
              ],
              const SizedBox(height: 10),
              TimeSteps(
                onStep: onStep,
                semantics: context.text.companionYourManualTime,
              ),
            ],
          );
        },
      ),
    );
  }
}

/// A well inside a card for controls that belong together.
class _Inset extends StatelessWidget {
  const _Inset({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surface.withValues(alpha: .6),
    borderRadius: BorderRadius.circular(22),
    child: Padding(padding: const EdgeInsets.all(14), child: child),
  );
}
