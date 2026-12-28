import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../apps/companion.dart';
import '../apps/streaming_apps.dart';
import '../sync/protocol.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'companion_time.dart';
import 'netflix_banner.dart';
import 'netflix_episode_sheet.dart';
import 'netflix_options.dart';
import 'netflix_title_editor.dart' show netflixShowName;
import 'party_session.dart';
import 'watch_controls.dart';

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

/// Shown in the room instead of the YouTube player while the room's media
/// is a companion title.
class CompanionPanel extends StatefulWidget {
  const CompanionPanel({
    super.key,
    required this.session,
    this.stageVisible = true,
    this.openUrl = _openExternal,
  });
  final PartySession session;
  final bool stageVisible;
  final UrlOpener openUrl;

  @override
  State<CompanionPanel> createState() => _CompanionPanelState();
}

class _CompanionPanelState extends State<CompanionPanel>
    with WidgetsBindingObserver {
  bool _manual = false;
  bool _away = false;
  PlaybackState? _pendingControl;
  Timer? _controlTimeout;
  Timer? _deadlineTimer;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _away = true;
      _countdownVersion = null;
      _deadlineTimer?.cancel();
    } else if (_away) {
      _away = false;
      if (CompanionApp.forMediaId(session.state.mediaId)?.appId == 'netflix') {
        session.refreshCompanionClock();
      }
    }
  }

  late final Timer _tick;

  /// The stepper reads as the room clock plus this many seconds: the
  /// viewer nudges it until it matches their app, and that is the offset.
  int _delta = 0;

  /// The state version of the countdown we watched, for the "Go!" beat.
  int? _countdownVersion;
  PlaybackState? _previousState;
  final _reportsBeforeReconnect = Set<PositionReport>.identity();

  PartySession get session => widget.session;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    session.addListener(_rememberReportsBeforeReconnect);
    _rememberReportsBeforeReconnect();
    _tick = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didUpdateWidget(CompanionPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != session) {
      oldWidget.session.removeListener(_rememberReportsBeforeReconnect);
      _countdownVersion = null;
      _deadlineTimer?.cancel();
      _previousState = null;
      _manual = false;
      _pendingControl = null;
      _reportsBeforeReconnect.clear();
      session.addListener(_rememberReportsBeforeReconnect);
      _rememberReportsBeforeReconnect();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controlTimeout?.cancel();
    _deadlineTimer?.cancel();
    session.removeListener(_rememberReportsBeforeReconnect);
    _tick.cancel();
    super.dispose();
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
      _deadlineTimer?.cancel();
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
    final store = _storeFor(app, Theme.of(context).platform);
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
      SnackBar(content: Text('Couldn’t open ${app.name} on this device')),
    );
  }

  double _mine(double room) => (room + _delta) < 0 ? 0 : room + _delta;

  bool _positionReady(PartySession source, PlaybackState snapshot) =>
      mounted &&
      source == session &&
      source.ready &&
      (!_away || snapshot.mediaId?.startsWith('nf:') != true) &&
      identical(source.state, snapshot) &&
      (!snapshot.playing || source.clockReady);

  void _report(double room, PartySession source, PlaybackState snapshot) {
    if (_positionReady(source, snapshot)) {
      source.reportPosition(_mine(room));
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

  void _pause(double room, PartySession source, PlaybackState snapshot) {
    if (_beginControl(source, snapshot)) source.pause(room);
  }

  void _countdown(double room, PartySession source, PlaybackState snapshot) {
    if (!_beginControl(source, snapshot)) return;
    source.countdown(_mine(room));
    // A write can fail synchronously or be lost before the server accepts it.
    // Keep the adjustment until the authoritative playback update rebases it.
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
        source.ready && source.clockReady && (!netflix || !_away);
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
      _countdownVersion = null;
    }
    _previousState = state;
    final app = CompanionApp.forMediaId(state.mediaId)!;
    final badge = StreamingApp.byId(app.appId) ?? StreamingApp.youtube;
    final room = state.expectedPosition(now);
    final remaining = calibrated ? state.countdownRemaining(now) : 0;
    // A sheet or a trip out of the app can hide the cue. A returning viewer
    // must have actually seen this version counting down to get a Play beat.
    final visible =
        !together ||
        (widget.stageVisible && ModalRoute.of(context)?.isCurrent == true);
    if (!calibrated || !visible) _countdownVersion = null;
    if (remaining > 0 && visible) _countdownVersion = state.version;
    // The regular 200ms clock tick can miss the precise end of a countdown.
    // This wake-up only requests a fresh reading of the calibrated clock.
    if (together &&
        visible &&
        remaining > 0 &&
        remaining <= 250 &&
        _deadlineTimer?.isActive != true) {
      _deadlineTimer = Timer(Duration(milliseconds: remaining), () {
        if (mounted) setState(() {});
      });
    }
    final justStarted =
        calibrated &&
        _countdownVersion == state.version &&
        remaining == 0 &&
        state.playing &&
        now - state.refTime < (together ? 1000 : 1500);
    final big = together && remaining > 0
        ? '${(remaining / 1000).ceil()}'
        : countdownLabel(remaining) ?? (justStarted ? 'Play!' : null);
    final title = state.mediaTitle ?? app.name;
    final adjust = !netflix || _manual;
    final canAct = _positionReady(source, state);
    final canControl = canAct && source.isHost && _pendingControl == null;
    final canEdit = canControl && remaining == 0;
    final actor = source.members
        .where((m) => m.id == source.lastChangeBy)
        .firstOrNull;
    final status = state.playing && !calibrated
        ? 'Calibrating clock…'
        : !netflix
        ? (state.playing ? 'HOST • PLAYING' : 'HOST • PAUSED')
        : state.playing
        ? 'Room clock running'
        : together
        ? watchStatus(source)
        : actor != null && actor.id != source.me?.id
        ? '${actor.name} set the room time'
        : 'Room clock paused';

    String advice() {
      if (state.playing && !calibrated) {
        return 'Waiting for the room clock before matching playback.';
      }
      if (remaining > 0) {
        if (together) {
          return 'Press play at ${watchDeadline(source)} local time.\n'
              'Keep Netflix paused at ${formatClock(room)} until then.';
        }
        return 'Press play in ${app.name} when the countdown ends.';
      }
      if (justStarted) return 'Press play in ${app.name} now.';
      if (_delta != 0 && (!together || adjust)) {
        return offsetAdvice(_delta.toDouble());
      }
      if (together && !state.playing && !adjust) {
        final mine = source.watchReadiness[source.me?.id];
        if (mine == 'ready') {
          return 'Press play in Netflix when the countdown ends.';
        }
        if (mine == 'wait') return 'Pause Netflix here when you’re ready.';
        final changed = actor != null && actor.id != source.me?.id
            ? '${actor.name} set the room time. '
            : '';
        return '${changed}Pause Netflix here, then check in.';
      }
      if (netflix && !adjust && session.isHost) {
        return state.playing
            ? 'Everyone controls their own Netflix player.'
            : 'Pause Netflix at ${formatClock(room)}, then count everyone in.';
      }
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

    final clock = Text(
      formatClock(room),
      key: const ValueKey('host-clock'),
      style: SyncRoom.monoSmall(s.onSurface).copyWith(
        fontSize: netflix ? 36 : 30,
        height: 1.1,
        letterSpacing: netflix ? -1 : null,
      ),
    );
    final watch = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!netflix) ...[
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
        ],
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
                          : together
                          ? 'Countdown started. Play at ${watchDeadline(source)} local time.'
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
                        if (!netflix)
                          Text(
                            'Room clock',
                            style: theme.textTheme.labelMedium,
                          ),
                        if (netflix)
                          Semantics(
                            liveRegion: true,
                            child: Text(
                              status,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.labelLarge?.copyWith(
                                color: s.secondary,
                              ),
                            ),
                          ),
                        if (netflix && source.isHost)
                          Tooltip(
                            message: 'Set starting time',
                            child: TextButton(
                              onPressed: !canEdit
                                  ? null
                                  : () {
                                      if (_positionReady(source, state) &&
                                          source.isHost) {
                                        showCompanionStartTime(context, source);
                                      }
                                    },
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: clock,
                                    ),
                                  ),
                                  const Icon(Icons.chevron_right_rounded),
                                ],
                              ),
                            ),
                          )
                        else
                          FittedBox(fit: BoxFit.scaleDown, child: clock),
                        if (!netflix)
                          Text(
                            status,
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
        if (netflix)
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6,
            children: [
              TextButton.icon(
                onPressed: !source.ready
                    ? null
                    : () {
                        if (mounted &&
                            session == source &&
                            identical(source.state, state)) {
                          _open(app);
                        }
                      },
                icon: const Icon(Icons.open_in_new_rounded, size: 17),
                label: const Text('Open in Netflix'),
              ),
              if (!source.isHost &&
                  (!together || remaining == 0 && !justStarted))
                FilledButton.tonal(
                  style: together && !state.playing
                      ? FilledButton.styleFrom(
                          backgroundColor: Colors.transparent,
                          foregroundColor: s.primary,
                        )
                      : null,
                  onPressed: !canAct
                      ? null
                      : () {
                          if (_positionReady(source, state) && !source.isHost) {
                            showCompanionCatchUp(context, source);
                          }
                        },
                  child: const Text('Catch up'),
                ),
            ],
          ),
        if (adjust) ...[
          const Divider(),
          _Stepper(
            value: _mine(room),
            onStep: (d) => setState(() => _delta += d),
            reportLabel: reportLabel,
            onSend:
                _positionReady(source, state) &&
                    _mine(room) <= maxReportPosition
                ? () => _report(room, source, state)
                : null,
          ),
          if (_mine(room) > maxReportPosition)
            const Text(
              'Reports are limited to 48:00:00. Adjust your manual time.',
              textAlign: TextAlign.center,
            ),
        ],
        if (together &&
            remaining == 0 &&
            !justStarted &&
            (!state.playing || calibrated))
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
            manual: adjust,
            canAct: () =>
                _positionReady(source, state) &&
                source.clockReady &&
                _pendingControl == null,
            beginControl: () => _beginControl(source, state),
          )
        else if (session.isHost && (!together || remaining > 0)) ...[
          const SizedBox(height: SyncRoom.gutterSm),
          if (netflix && remaining > 0)
            OutlinedButton(
              onPressed: canControl
                  ? () {
                      if (source.clockReady &&
                          state.countdownRemaining(source.serverNow()) > 0) {
                        _pause(room, source, state);
                      }
                    }
                  : null,
              child: const Text('Cancel countdown'),
            )
          else if (netflix && state.playing && !adjust)
            Tooltip(
              message: 'Pause room clock',
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: s.onSurface,
                  foregroundColor: s.surface,
                  shape: const StadiumBorder(),
                ),
                onPressed: canControl
                    ? () => _pause(room, source, state)
                    : null,
                icon: const Icon(Icons.pause_rounded),
                label: const Text('Pause room clock'),
              ),
            )
          else
            Row(
              children: [
                Expanded(
                  child: PrimaryPill(
                    label: 'Start 3-2-1 from ${formatClock(_mine(room))}',
                    icon: Icons.timer,
                    onPressed: !canEdit
                        ? null
                        : () => _countdown(room, source, state),
                  ),
                ),
                if (state.playing && remaining == 0) ...[
                  const SizedBox(width: SyncRoom.gutterSm),
                  GlassIconButton(
                    icon: Icons.pause,
                    tooltip: 'Pause room clock',
                    size: 48,
                    onPressed: canControl
                        ? () => _pause(room, source, state)
                        : null,
                  ),
                ],
              ],
            ),
        ],
        if (netflix)
          Wrap(
            alignment: WrapAlignment.center,
            children: [
              TextButton(
                onPressed: () => setState(() => _manual = !_manual),
                child: Text(_manual ? 'Hide manual time' : 'Manual time'),
              ),
              if (source.isHost)
                TextButton(
                  onPressed: source.ready && _pendingControl == null
                      ? () {
                          if (mounted &&
                              session == source &&
                              source.isHost &&
                              identical(source.state, state)) {
                            showNetflixEpisodeSheet(context, source);
                          }
                        }
                      : null,
                  child: const Text('Change episode'),
                ),
            ],
          ),
        if (reports.isNotEmpty) ...[
          const SizedBox(height: SyncRoom.gutterSm),
          Text(
            netflix && !adjust
                ? 'Manual reports · Open Manual time to compare.'
                : 'Manual snapshots. Match your streaming app, then use '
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
    );
    if (!netflix) return GlassCard(child: watch);
    return GlassCard(
      padding: EdgeInsets.zero,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          NetflixBanner(
            session: source,
            title: title,
            onOptions: !source.ready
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
                      store: _storeFor(app, Theme.of(context).platform),
                    );
                  },
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            child: watch,
          ),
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
    required this.onSend,
    required this.reportLabel,
  });
  final double value;
  final ValueChanged<int> onStep;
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
        Text(
          formatClock(value),
          key: const ValueKey('my-clock'),
          textAlign: TextAlign.center,
          style: SyncRoom.monoSmall(s.onSurface).copyWith(fontSize: 18),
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
