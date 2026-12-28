import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb, mapEquals;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../apps/companion.dart';
import '../apps/streaming_apps.dart';
import '../prefs/app_prefs.dart';
import '../sync/protocol.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'account_room_guard.dart';
import 'companion_time.dart';
import 'companion_time_dialog.dart';
import 'party_session.dart';

/// Companion mode: the title plays in each viewer's own streaming app.
/// SyncRoom gives the link, a shared 3-2-1, the host's clock and an
/// "I'm at 12:34" nudge, while chat and voice carry on.

/// The big countdown text for [remainingMs] until playback starts:
/// "Get ready" while the slack before 3 runs, then "3", "2", "1"; null once
/// it has started (or none is pending).
String? countdownLabel(int remainingMs) {
  if (remainingMs <= 0) return null;
  if (remainingMs > 3000) return 'Get ready';
  return '${(remainingMs / 1000).ceil()}';
}

/// "4s", "1:05" for a span of whole seconds.
String _span(int seconds) {
  if (seconds < 60) return '${seconds}s';
  final m = seconds ~/ 60;
  final s = (seconds % 60).toString().padLeft(2, '0');
  return '$m:$s';
}

/// What to do about being [diffSeconds] off the host (+ = ahead).
String offsetAdvice(double diffSeconds) {
  final n = diffSeconds.round();
  if (n == 0) return 'You’re in sync with the host';
  if (n > 0) return 'You’re ${_span(n)} ahead, pause for ${_span(n)}';
  return 'You’re ${_span(-n)} behind, skip ahead ${_span(-n)}';
}

/// A member chip's offset: "+4s", "−2s", "in sync".
String offsetChip(double diffSeconds) {
  final n = diffSeconds.round();
  if (n == 0) return 'in sync';
  return n > 0 ? '+${_span(n)}' : '−${_span(-n)}';
}

/// How far a report is off the room clock at the moment it was made.
double reportOffset(PositionReport r, PlaybackState room) =>
    r.pos - room.expectedPosition(r.at);

/// Opens a URL outside SyncRoom; true when something opened.
typedef UrlOpener = Future<bool> Function(Uri uri);

Future<bool> _openExternal(Uri uri) async {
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
};

Uri? _storeFor(CompanionApp app, TargetPlatform platform) {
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
);

/// Shown in the room instead of the YouTube player while the room's media
/// is a companion title.
class CompanionPanel extends StatefulWidget {
  const CompanionPanel({
    super.key,
    required this.session,
    this.openUrl = _openExternal,
    this.visible = true,
  });
  final PartySession session;
  final UrlOpener openUrl;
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

  /// The stepper reads as the room clock plus this many seconds: the
  /// viewer nudges it until it matches their app, and that is the offset.
  double _delta = 0;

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
    super.dispose();
  }

  _PanelInputs get _currentInputs => (
    session.state,
    session.ready,
    session.clockReady,
    session.hostId,
    session.me,
    session.members,
  );

  void _listen() {
    _inputs = _currentInputs;
    _reports = Map.of(session.positionReports);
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
    if (inputs == _inputs && mapEquals(_reports, session.positionReports)) {
      return;
    }
    _inputs = inputs;
    _reports = Map.of(session.positionReports);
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
  }

  Future<void> _open(CompanionApp app) async {
    final room = session;
    final initial = room.state;
    final mediaId = initial.mediaId;
    if (mediaId == null || CompanionApp.forMediaId(mediaId) != app) return;
    bool sameTitle() =>
        room == session &&
        room.state.mediaId == mediaId &&
        room.state.mediaTitle == initial.mediaTitle;

    final store = _storeFor(app, Theme.of(context).platform);
    if (await widget.openUrl(app.launchUri(mediaId, initial.mediaTitle))) {
      return;
    }
    if (!mounted || !sameTitle()) return;
    if (store != null && await widget.openUrl(store)) return;
    if (!mounted || !sameTitle()) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Couldn’t open ${app.name} on this device')),
    );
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
      _prefs.roomsAllowed &&
      _generation == _prefs.accountGeneration &&
      source.ready &&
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

  void _pause(PartySession source, PlaybackState snapshot) {
    if (!_positionReady(source, snapshot) || !source.isHost) return;
    final now = source.serverNow();
    if (snapshot.countdownRemaining(now) == 0) {
      source.pause(snapshot.expectedPosition(now));
    }
  }

  void _countdown(PartySession source, PlaybackState snapshot) {
    if (!_positionReady(source, snapshot) || !source.isHost) return;
    final now = snapshot.playing ? source.serverNow() : snapshot.refTime;
    if (snapshot.countdownRemaining(now) > 0) return;
    final position = _mine(snapshot.expectedPosition(now));
    if (position <= maxCompanionSeconds) source.countdown(position);
    // Keep the adjustment until an authoritative playback update rebases it.
  }

  // One wake-up at the next visible change, with no polling while idle.
  void _scheduleRefresh({
    required bool visible,
    required PlaybackState state,
    required int now,
    required int? reportTime,
    required Iterable<PositionReport> reports,
    required bool justStarted,
  }) {
    _tick?.cancel();
    _tick = null;
    if (!visible || !_foreground) return;
    int? delay;
    void schedule(int ms) {
      if (ms > 0 && (delay == null || ms < delay!)) delay = ms;
    }

    if (session.ready && session.clockReady && state.playing) {
      final remaining = state.countdownRemaining(now);
      if (remaining > 0) {
        schedule(
          remaining > 3000 ? remaining - 3000 : (remaining - 1) % 1000 + 1,
        );
      } else {
        if (justStarted) schedule(1500 - (now - state.refTime));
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
    final calibrated = source.ready && source.clockReady;
    // A paused position is fixed. A playing one needs a measured server clock;
    // until then retain only the authoritative snapshot, never local wall time.
    final reportTime = source.clockReady ? source.serverNow() : null;
    final now = calibrated ? reportTime! : state.refTime;
    if (_previousState == null ||
        !sameCompanionPosition(_previousState!, state, now)) {
      _delta = 0;
      _countdownVersion = null;
    }
    _previousState = state;
    final app = CompanionApp.forMediaId(state.mediaId);
    if (app == null) {
      _tick?.cancel();
      return const SizedBox.shrink();
    }
    final badge = StreamingApp.byId(app.appId) ?? StreamingApp.youtube;
    final room = state.expectedPosition(now);
    final remaining = calibrated ? state.countdownRemaining(now) : 0;
    if (!calibrated) _countdownVersion = null;
    if (remaining > 0) _countdownVersion = state.version;
    final justStarted =
        calibrated &&
        _countdownVersion == state.version &&
        remaining == 0 &&
        state.playing &&
        now - state.refTime < 1500;
    final big = countdownLabel(remaining) ?? (justStarted ? 'Play!' : null);
    final title = state.mediaTitle ?? app.name;

    String advice() {
      if (state.playing && !calibrated) {
        return 'Waiting for the room clock before matching playback.';
      }
      if (remaining > 0) {
        return 'Press play in ${app.name} when the countdown ends.';
      }
      if (justStarted) return 'Press play in ${app.name} now.';
      if (_mine(room) > maxCompanionSeconds) {
        return 'Choose a manual time up to 48:00:00.';
      }
      if (_delta.round() != 0) return offsetAdvice(_delta);
      if (session.isHost) {
        return 'Match your manual time to ${app.name} before starting the countdown.';
      }
      return state.playing
          ? 'Match ${app.name} to the host clock.'
          : 'Pause ${app.name} at ${formatClock(room)}. Wait for the countdown.';
    }

    final reports = [
      for (final m in session.members)
        if (session.positionReports[m.id] case final r?) (m, r),
    ];
    _scheduleRefresh(
      visible: (ModalRoute.isCurrentOf(context) ?? true) && widget.visible,
      state: state,
      now: now,
      reportTime: reportTime,
      reports: reports.map((pair) => pair.$2),
      justStarted: justStarted,
    );
    final ready = _positionReady(source, state);
    final canShare = ready && _mine(room) <= maxCompanionSeconds;
    final reportLabel = session.positionReports.containsKey(session.me?.id)
        ? 'Refresh my report'
        : 'I’m here';

    Widget reportChip(Member member, PositionReport report) {
      final ageMs = reportTime == null ? -1 : reportTime - report.at;
      final seconds = ageMs ~/ 1000;
      final String age;
      if (seconds < 1) {
        age = 'just now';
      } else if (seconds < 60) {
        age = '${seconds}s ago';
      } else if (seconds < 3600) {
        age = '${seconds ~/ 60}m ${seconds % 60}s ago';
      } else {
        age = '${seconds ~/ 3600}h ${(seconds % 3600) ~/ 60}m ago';
      }
      final beforeReconnect = _reportsBeforeReconnect.contains(report);
      final old = ageMs < 0 || ageMs >= 30000 || beforeReconnect;
      final when = ageMs < 0
          ? 'Report time unavailable'
          : beforeReconnect
          ? 'Before reconnect · $age'
          : old
          ? 'Older report · $age'
          : 'Reported $age';
      final offset = reportOffset(report, session.clockForReport(report));
      final label =
          '${member.id == session.me?.id ? 'You' : member.name} '
          '${offsetChip(offset)}';
      return Semantics(
        container: true,
        label: '$label, $when',
        excludeSemantics: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            StatusPill(
              label,
              tone: old
                  ? PillTone.neutral
                  : offset.round() == 0
                  ? PillTone.mint
                  : PillTone.warn,
              mono: false,
            ),
            Text(
              when,
              style: theme.textTheme.bodySmall?.copyWith(
                color: s.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }

    return GlassCard(
      padding: const EdgeInsets.all(SyncRoom.gutterMd),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              AppBadge(badge, size: 36),
              const SizedBox(width: SyncRoom.gutterSm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium,
                    ),
                    Text(
                      'Everyone watches in ${app.name}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: s.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => _open(app),
              child: Text('Open in ${app.name}', textAlign: TextAlign.center),
            ),
          ),
          Semantics(
            liveRegion: big != null,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 64),
              child: Center(
                child: big != null
                    ? Text(
                        big,
                        semanticsLabel: justStarted
                            ? 'Play in ${app.name} now'
                            : null,
                        key: const ValueKey('countdown'),
                        style: theme.textTheme.displaySmall?.copyWith(
                          color: s.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      )
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Room clock',
                            style: theme.textTheme.labelMedium,
                          ),
                          Text(
                            formatClock(room),
                            key: const ValueKey('host-clock'),
                            style: SyncRoom.monoSmall(s.onSurface)
                                .copyWith(fontSize: 30, height: 1.1),
                          ),
                          Text(
                            state.playing && !calibrated
                                ? 'Calibrating clock…'
                                : state.playing
                                ? 'HOST • PLAYING'
                                : 'HOST • PAUSED',
                            style: SyncRoom.monoSmall(
                              state.playing ? s.secondary : s.onSurfaceVariant,
                            ).copyWith(fontSize: 10),
                          ),
                        ],
                      ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(
              advice(),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: big != null ? s.primary : s.onSurface,
              ),
            ),
          ),
          const Divider(),
          _Stepper(
            value: _mine(room),
            onEdit: ready ? () => _edit(source, state) : null,
            onStep: (d) {
              if (!mounted ||
                  source != session ||
                  !identical(state, source.state)) {
                return;
              }
              final live =
                  state.playing && ready && _positionReady(source, state)
                  ? _readPosition(source, state)
                  : room;
              final target = _mine(live) + d;
              if (target < 0 || (target > maxCompanionSeconds && d > 0)) return;
              setState(() => _delta = target - live);
            },
            reportLabel: reportLabel,
            onSend: canShare ? () => _report(source, state) : null,
          ),
          if (session.isHost) ...[
            const SizedBox(height: SyncRoom.gutterSm),
            Row(
              children: [
                Expanded(
                  child: PrimaryPill(
                    label: 'Start 3-2-1 from ${formatClock(_mine(room))}',
                    icon: Icons.timer,
                    onPressed: !canShare || remaining > 0
                        ? null
                        : () => _countdown(source, state),
                  ),
                ),
                if (state.playing && remaining == 0) ...[
                  const SizedBox(width: SyncRoom.gutterSm),
                  GlassIconButton(
                    icon: Icons.pause,
                    tooltip: 'Pause room clock',
                    size: 48,
                    onPressed: _positionReady(source, state)
                        ? () => _pause(source, state)
                        : null,
                  ),
                ],
              ],
            ),
          ],
          if (reports.isNotEmpty) ...[
            const SizedBox(height: SyncRoom.gutterSm),
            Text(
              'Manual snapshots. Match your streaming app, then use '
              '$reportLabel to share your position.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [for (final (m, r) in reports) reportChip(m, r)],
            ),
          ],
        ],
      ),
    );
  }
}

/// "I'm at [−10][−1] 12:34 [+1][+10] [Send]".
class _Stepper extends StatelessWidget {
  const _Stepper({
    required this.value,
    required this.onStep,
    required this.onEdit,
    required this.onSend,
    required this.reportLabel,
  });
  final double value;
  final ValueChanged<int> onStep;
  final VoidCallback? onEdit;
  final VoidCallback? onSend;
  final String reportLabel;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    Widget step(int d) => ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      child: TextButton(
        style: TextButton.styleFrom(
          padding: EdgeInsets.zero,
          minimumSize: const Size(36, 36),
        ),
        onPressed: () => onStep(d),
        child: Text(
          d > 0 ? '+$d' : '−${-d}',
          semanticsLabel:
              "${d > 0 ? 'Add' : 'Subtract'} ${d.abs()} "
              "${d.abs() == 1 ? 'second' : 'seconds'} "
              "${d > 0 ? 'to' : 'from'} your manual time",
        ),
      ),
    );
    return Column(
      children: [
        Text(
          'Your manual time',
          style: Theme.of(context).textTheme.labelMedium,
        ),
        Tooltip(
          message: 'Edit manual time',
          child: TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: onEdit,
            child: Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6,
              children: [
                Text(
                  formatClock(value),
                  key: const ValueKey('my-clock'),
                  textAlign: TextAlign.center,
                  style: SyncRoom.monoSmall(s.onSurface).copyWith(fontSize: 18),
                ),
                const Icon(Icons.edit_outlined, size: 18),
              ],
            ),
          ),
        ),
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 4,
          runSpacing: 4,
          children: [
            step(-10),
            step(-1),
            step(1),
            step(10),
            Semantics(
              container: true,
              label: reportLabel,
              hint: 'Share your adjusted position in the streaming app',
              button: true,
              enabled: onSend != null,
              onTap: onSend,
              excludeSemantics: true,
              child: GlassPillButton(label: reportLabel, onPressed: onSend),
            ),
          ],
        ),
      ],
    );
  }
}
