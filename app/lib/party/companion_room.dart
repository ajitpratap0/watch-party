import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../apps/companion.dart';
import '../apps/streaming_apps.dart';
import '../sync/protocol.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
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

/// Shown in the room instead of the YouTube player while the room's media
/// is a companion title.
class CompanionPanel extends StatefulWidget {
  const CompanionPanel({
    super.key,
    required this.session,
    this.openUrl = _openExternal,
  });
  final PartySession session;
  final UrlOpener openUrl;

  @override
  State<CompanionPanel> createState() => _CompanionPanelState();
}

class _CompanionPanelState extends State<CompanionPanel> {
  late final Timer _tick;

  /// The stepper reads as the room clock plus this many seconds: the
  /// viewer nudges it until it matches their app, and that is the offset.
  int _delta = 0;

  /// The state version of the countdown we watched, for the "Go!" beat.
  int? _countdownVersion;
  String? _mediaId;
  String? _mediaTitle;

  PartySession get session => widget.session;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  Future<void> _open(CompanionApp app) async {
    final s = session.state;
    final messenger = ScaffoldMessenger.of(context);
    if (await widget.openUrl(app.launchUri(s.mediaId!, s.mediaTitle))) return;
    if (await widget.openUrl(Uri.parse(app.storeUrl))) return;
    messenger.showSnackBar(
      SnackBar(content: Text('Couldn’t open ${app.name} on this device')),
    );
  }

  double _mine(double room) => (room + _delta) < 0 ? 0 : room + _delta;

  void _report(double room) => session.reportPosition(_mine(room));

  void _countdown(double room) {
    session.countdown(_mine(room));
    setState(() => _delta = 0);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final state = session.state;
    if (_mediaId != state.mediaId || _mediaTitle != state.mediaTitle) {
      _mediaId = state.mediaId;
      _mediaTitle = state.mediaTitle;
      _delta = 0;
      _countdownVersion = null;
    }
    final app = CompanionApp.forMediaId(state.mediaId)!;
    final badge = StreamingApp.byId(app.appId) ?? StreamingApp.youtube;
    final now = session.serverNow();
    final room = state.expectedPosition(now);
    final remaining = state.countdownRemaining(now);
    if (remaining > 0) _countdownVersion = state.version;
    final justStarted =
        _countdownVersion == state.version &&
        remaining == 0 &&
        state.playing &&
        now - state.refTime < 1500;
    final big = countdownLabel(remaining) ?? (justStarted ? 'Play!' : null);
    final title = state.mediaTitle ?? app.name;

    final reports = [
      for (final m in session.members)
        if (session.positionReports[m.id] case final r?) (m, r),
    ];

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
              GlassPillButton(
                label: 'Open in ${app.name}',
                icon: Icons.open_in_new,
                dense: true,
                onPressed: () => _open(app),
              ),
            ],
          ),
          const SizedBox(height: SyncRoom.gutterSm),
          Semantics(
            liveRegion: big != null,
            child: SizedBox(
              height: 64,
              child: Center(
                child: big != null
                    ? Text(
                        big,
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
                            formatClock(room),
                            key: const ValueKey('host-clock'),
                            style: SyncRoom.monoSmall(s.onSurface)
                                .copyWith(fontSize: 30, height: 1.1),
                          ),
                          Text(
                            state.playing ? 'HOST • PLAYING' : 'HOST • PAUSED',
                            style: SyncRoom.monoSmall(
                              state.playing ? s.secondary : s.onSurfaceVariant,
                            ).copyWith(fontSize: 10),
                          ),
                        ],
                      ),
              ),
            ),
          ),
          const SizedBox(height: SyncRoom.gutterSm),
          _Stepper(
            value: _mine(room),
            onStep: (d) => setState(() => _delta += d),
            onSend: () => _report(room),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              offsetAdvice(_delta.toDouble()),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: _delta == 0 ? s.secondary : s.tertiary,
              ),
            ),
          ),
          if (session.isHost) ...[
            const SizedBox(height: SyncRoom.gutterSm),
            Row(
              children: [
                Expanded(
                  child: PrimaryPill(
                    label: 'Start 3-2-1 from ${formatClock(_mine(room))}',
                    icon: Icons.timer,
                    onPressed: remaining > 0 ? null : () => _countdown(room),
                  ),
                ),
                if (state.playing && remaining == 0) ...[
                  const SizedBox(width: SyncRoom.gutterSm),
                  GlassIconButton(
                    icon: Icons.pause,
                    tooltip: 'Pause for everyone',
                    onPressed: () => session.pause(room),
                  ),
                ],
              ],
            ),
          ],
          if (reports.isNotEmpty) ...[
            const SizedBox(height: SyncRoom.gutterSm),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final (m, r) in reports)
                  StatusPill(
                    '${m.id == session.me?.id ? 'You' : m.name} '
                    '${offsetChip(reportOffset(r, state))}',
                    tone: reportOffset(r, state).round() == 0
                        ? PillTone.mint
                        : PillTone.warn,
                    mono: false,
                  ),
              ],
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
    required this.onSend,
  });
  final double value;
  final ValueChanged<int> onStep;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    Widget step(int d) => SizedBox(
      width: 40,
      child: TextButton(
        style: TextButton.styleFrom(
          padding: EdgeInsets.zero,
          minimumSize: const Size(36, 36),
        ),
        onPressed: () => onStep(d),
        child: Text(d > 0 ? '+$d' : '−${-d}'),
      ),
    );
    return Row(
      children: [
        step(-10),
        step(-1),
        Expanded(
          child: Text(
            formatClock(value),
            key: const ValueKey('my-clock'),
            textAlign: TextAlign.center,
            style: SyncRoom.monoSmall(s.onSurface).copyWith(fontSize: 18),
          ),
        ),
        step(1),
        step(10),
        const SizedBox(width: 4),
        GlassPillButton(label: 'I’m here', dense: true, onPressed: onSend),
      ],
    );
  }
}
