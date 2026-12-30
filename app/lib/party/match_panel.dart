import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../apps/companion.dart';
import '../apps/streaming_apps.dart';
import '../prefs/app_prefs.dart';
import '../sync/protocol.dart';
import '../ui/glass.dart';
import 'account_room_guard.dart';
import 'companion_room.dart' show UrlOpener, openOutside, storeFor;
import 'party_session.dart';
import 'spoiler_guard.dart' show spoilerWait;
import 'tv_mode.dart';

/// A live match. Each phone and TV gets the feed at its own delay, so there is
/// no room clock and no countdown here. People say how far behind they are, or
/// line up on one ball, and chat waits for the slower screens.

/// "First", "12s behind", "1:05 behind" or "Not set".
String delayLabel(double? seconds) {
  if (seconds == null) return 'Not set';
  final n = seconds.round();
  if (n == 0) return 'First';
  if (n < 60) return '${n}s behind';
  return '${n ~/ 60}:${(n % 60).toString().padLeft(2, '0')} behind';
}

/// "Priya", "Priya and Rahul", "Priya, Rahul and 2 others".
String _names(List<String> names) => switch (names.length) {
  0 => '',
  1 => names[0],
  2 => '${names[0]} and ${names[1]}',
  3 => '${names[0]}, ${names[1]} and ${names[2]}',
  _ => '${names[0]}, ${names[1]} and ${names.length - 2} others',
};

class MatchPanel extends StatefulWidget {
  const MatchPanel({
    super.key,
    required this.session,
    this.openUrl = openOutside,
  });
  final PartySession session;
  final UrlOpener openUrl;

  @override
  State<MatchPanel> createState() => _MatchPanelState();
}

class _MatchPanelState extends State<MatchPanel> {
  bool _choosingPlace = false;

  /// The steps stay open while they're in use.
  bool _editing = false;

  /// The delay just picked, shown until the room confirms it.
  int? _picked;
  Timer? _send;
  Timer? _expiry;
  String? _tapped;

  /// The over last lined up on, to suggest a later one.
  int _lastOver = 0;

  PartySession get session => widget.session;

  @override
  void initState() {
    super.initState();
    session.addListener(_changed);
    _changed();
  }

  @override
  void didUpdateWidget(MatchPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session == session) return;
    oldWidget.session.removeListener(_changed);
    _send?.cancel();
    _picked = null;
    _tapped = null;
    session.addListener(_changed);
    _changed();
  }

  @override
  void dispose() {
    session.removeListener(_changed);
    _send?.cancel();
    _expiry?.cancel();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    if (_send?.isActive != true &&
        (!session.ready || _picked == session.myDelay?.round())) {
      _picked = null;
    }
    _expiry?.cancel();
    final line = session.lineUp;
    if (line != null) {
      _lastOver = line.over;
      _editing = false;
      _expiry = Timer(
        Duration(milliseconds: line.until - session.serverNow() + 1),
        () => setState(() {}),
      );
    }
    if (!session.ready || line?.id != _tapped) _tapped = null;
    setState(() {});
  }

  /// Steps are sent together, a moment after the last one.
  void _step(int by) {
    final now = _picked ?? session.myDelay?.round() ?? 0;
    _editing = true;
    setState(() => _picked = (now + by).clamp(0, maxMatchDelay));
    _send?.cancel();
    _send = Timer(const Duration(milliseconds: 600), () {
      if (mounted) session.setMyDelay(_picked?.toDouble());
    });
  }

  void _tap(LineUp line) {
    if (_tapped == line.id) return;
    _send?.cancel();
    _picked = null;
    session.tapLineUp();
    setState(() => _tapped = line.id);
  }

  Future<void> _open(CompanionApp app) async {
    final store = storeFor(app, Theme.of(context).platform);
    final state = session.state;
    if (await widget.openUrl(app.launchUri(state.mediaId!, state.mediaTitle))) {
      return;
    }
    if (store != null && await widget.openUrl(store)) return;
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Couldn’t open ${app.name} on this device')),
    );
  }

  void _choosePlace(WatchPlace place) {
    setState(() => _choosingPlace = false);
    // The TV's sound shares the room with this phone's microphone.
    if (place.isBigScreen) unawaited(session.voice?.setMuted(true));
    unawaited(PrefsScope.of(context).setWatchPlace(place));
  }

  /// People in voice whose screens are far enough ahead to call a wicket early.
  List<String> _aheadInVoice(double mine) {
    final speaking = {for (final p in session.voicePeers) p.userId};
    return [
      for (final m in session.members)
        if (m.id != session.me?.id &&
            speaking.contains(m.id) &&
            session.matchDelays[m.id] != null &&
            spoilerWait(mine, session.matchDelays[m.id]) > 0)
          m.name,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final app = CompanionApp.forMediaId(session.state.mediaId);
    if (app == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final place = PrefsScope.of(context).watchPlace;
    final choosing = _choosingPlace || place == null;
    final count = session.members.length;
    final line = session.lineUp;
    const gap = SizedBox(height: 14);

    final header = Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 10, 6, 10),
      child: Row(
        children: [
          ExcludeSemantics(
            child: AppBadge(StreamingApp.forRoom(app.appId), size: 40),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    session.state.mediaTitle ?? app.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium,
                  ),
                  Text(
                    session.ready
                        ? 'Live match · $count watching'
                        : 'Reconnecting…',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: s.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (!choosing)
            IconButton(
              tooltip: 'Change where you’re watching',
              onPressed: () => setState(() => _choosingPlace = true),
              color: s.onSurfaceVariant,
              icon: Icon(place.icon, size: 22),
            ),
        ],
      ),
    );

    return ClipRRect(
      borderRadius: BorderRadius.circular(28),
      child: Material(
        color: Glass.fill(s),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ColoredBox(color: s.surfaceContainer, child: header),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: line != null
                    ? _lineUp(theme, line)
                    : [
                        if (choosing) ...[
                          WatchPlacePrompt(
                            selected: place,
                            onSelected: _choosePlace,
                          ),
                          gap,
                        ],
                        ..._delay(theme),
                        if (place?.isBigScreen != true &&
                            app != CompanionApp.unknown) ...[
                          gap,
                          Center(
                            child: GlassPillButton(
                              icon: Icons.open_in_new_rounded,
                              label: 'Open ${app.name}',
                              onPressed: session.ready
                                  ? () => _open(app)
                                  : null,
                            ),
                          ),
                        ],
                      ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _delay(ThemeData theme) {
    final s = theme.colorScheme;
    final mine = _picked?.toDouble() ?? session.myDelay;
    final others = [
      for (final m in session.members)
        if (m.id != session.me?.id) m,
    ];
    final ahead = mine == null ? const <String>[] : _aheadInVoice(mine);
    final editing = _editing || mine == null;
    final wait = session.longestWait.ceil();
    final quiet = theme.textTheme.bodyMedium?.copyWith(
      color: s.onSurfaceVariant,
    );
    return [
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        runSpacing: 8,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Your screen',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: s.onSurfaceVariant,
                ),
              ),
              Semantics(
                liveRegion: true,
                child: Text(
                  delayLabel(mine),
                  key: const ValueKey('my-delay'),
                  style: theme.textTheme.headlineMedium,
                ),
              ),
            ],
          ),
          if (mine != null)
            GlassPillButton(
              icon: _editing ? Icons.check_rounded : Icons.tune_rounded,
              label: _editing ? 'Done' : 'Change',
              onPressed: () => setState(() => _editing = !_editing),
            ),
        ],
      ),
      const SizedBox(height: 4),
      Text(
        mine == null
            ? 'Screens show a match seconds apart. Line up, or set your delay, so chat can’t spoil a wicket.'
            : wait > 0
            ? 'Chat and reactions from people ahead of you can wait up to $wait seconds.'
            : 'Nobody here is ahead of you, so chat shows at once.',
        style: quiet,
      ),
      // Once it's set, the space belongs to the chat.
      if (editing) ...[
        const SizedBox(height: 14),
        PrimaryPill(
          label: 'Line up screens',
          icon: Icons.sports_cricket_rounded,
          onPressed: session.ready && others.isNotEmpty
              ? () => _startLineUp(context)
              : null,
        ),
        const SizedBox(height: 10),
        TimeSteps(
          onStep: session.ready ? _step : (_) {},
          semantics: 'your delay',
        ),
      ],
      if (others.isEmpty && editing)
        const HelperText('You can line up once a friend joins.'),
      if (others.isNotEmpty) ...[
        const SizedBox(height: 14),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final m in others)
              _PersonDelay(name: m.name, delay: session.matchDelays[m.id]),
          ],
        ),
      ],
      if (ahead.isNotEmpty) ...[
        const SizedBox(height: 14),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.record_voice_over_outlined, size: 20, color: s.tertiary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Voice is live. ${_names(ahead)} may react before you see it.',
                style: theme.textTheme.bodyMedium,
              ),
            ),
          ],
        ),
      ],
    ];
  }

  List<Widget> _lineUp(ThemeData theme, LineUp line) {
    final quiet = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final me = session.me?.id;
    final tapped = _tapped == line.id || line.tapped.contains(me);
    final waiting = [
      for (final m in session.members)
        if (m.id != me && !line.tapped.contains(m.id)) m.name,
    ];
    return [
      Semantics(
        header: true,
        liveRegion: true,
        child: Text(
          'Over ${line.over}, first ball',
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineSmall,
        ),
      ),
      const SizedBox(height: 4),
      Text(
        !tapped
            ? 'Tap the moment it’s bowled on your own screen. Don’t go by what others say.'
            : waiting.isEmpty
            ? 'Got it.'
            : 'Got it. Still to tap: ${waiting.join(', ')}',
        textAlign: TextAlign.center,
        style: quiet,
      ),
      if (!tapped) ...[
        const SizedBox(height: 14),
        SizedBox(
          height: 88,
          child: FilledButton(
            key: const ValueKey('line-up-tap'),
            onPressed: session.ready ? () => _tap(line) : null,
            child: Text(
              'It’s bowled',
              style: theme.textTheme.titleLarge?.copyWith(
                color: theme.colorScheme.onPrimary,
              ),
            ),
          ),
        ),
      ],
      if (line.by == me || session.isHost) ...[
        const SizedBox(height: 8),
        TextButton(
          onPressed: session.ready ? session.stopLineUp : null,
          child: Text(tapped ? 'Finish without them' : 'Cancel'),
        ),
      ],
    ];
  }

  Future<void> _startLineUp(BuildContext context) async {
    // Closing the sheet gives focus back to the chat box, and its keyboard
    // would cover the button everyone is about to tap.
    FocusManager.instance.primaryFocus?.unfocus();
    final prefs = PrefsScope.of(context);
    final generation = prefs.accountGeneration;
    final source = session;
    final over = await showModalBottomSheet<int>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (_) => AccountRoomGuard(
        prefs: prefs,
        generation: generation,
        builder: (_, _) =>
            _LineUpSheet(first: (_lastOver % maxOver + 1).clamp(1, maxOver)),
      ),
    );
    if (over != null && mounted && source == session) source.startLineUp(over);
  }
}

/// The line-up's button while the keyboard hides [MatchPanel]. It sits above
/// the message box, so a friend's line-up doesn't cost anyone their draft.
class LineUpBar extends StatefulWidget {
  const LineUpBar({super.key, required this.session});
  final PartySession session;

  @override
  State<LineUpBar> createState() => _LineUpBarState();
}

class _LineUpBarState extends State<LineUpBar> {
  String? _tapped;
  Timer? _expiry;

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_changed);
    _changed();
  }

  @override
  void didUpdateWidget(LineUpBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session == widget.session) return;
    oldWidget.session.removeListener(_changed);
    widget.session.addListener(_changed);
    _changed();
  }

  @override
  void dispose() {
    widget.session.removeListener(_changed);
    _expiry?.cancel();
    super.dispose();
  }

  void _changed() {
    final session = widget.session;
    final line = session.lineUp;
    _expiry?.cancel();
    if (line != null) {
      _expiry = Timer(
        Duration(milliseconds: line.until - session.serverNow() + 1),
        () => setState(() {}),
      );
    }
    // A tap lost with the connection can be made again.
    if (!session.ready) _tapped = null;
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final line = session.lineUp;
    if (line == null ||
        line.id == _tapped ||
        line.tapped.contains(session.me?.id)) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    return TextFieldTapRegion(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 12, 0),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Text(
                  'Over ${line.over}, first ball',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall,
                ),
              ),
            ),
            const SizedBox(width: 12),
            FilledButton(
              key: const ValueKey('line-up-bar-tap'),
              style: FilledButton.styleFrom(minimumSize: const Size(140, 52)),
              onPressed: session.ready
                  ? () {
                      session.tapLineUp();
                      setState(() => _tapped = line.id);
                    }
                  : null,
              child: const Text('It’s bowled'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Which over everyone will tap on.
class _LineUpSheet extends StatefulWidget {
  const _LineUpSheet({required this.first});
  final int first;

  @override
  State<_LineUpSheet> createState() => _LineUpSheetState();
}

class _LineUpSheetState extends State<_LineUpSheet> {
  late int _over = widget.first;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget step(int by, IconData icon, String tooltip) => GlassIconButton(
      icon: icon,
      tooltip: tooltip,
      size: 52,
      onPressed: _over + by < 1 || _over + by > maxOver
          ? null
          : () => setState(() => _over += by),
    );
    return SheetBody(
      children: [
        SheetHeader(
          'Line up screens',
          note:
              'Everyone taps when they see the same ball. Pick an over that '
              'hasn’t started on anyone’s screen.',
          onClose: () => Navigator.maybePop(context),
        ),
        const SizedBox(height: 18),
        Row(
          children: [
            step(-1, Icons.remove_rounded, 'Earlier over'),
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Text(
                  'Over $_over',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.headlineMedium,
                ),
              ),
            ),
            step(1, Icons.add_rounded, 'Later over'),
          ],
        ),
        const SizedBox(height: 14),
        const HelperText(
          'This is close, not exact. Feeds drift, so line up again after a break or if someone reloads.',
        ),
        const SizedBox(height: 18),
        PrimaryPill(
          label: 'Ask everyone to tap',
          onPressed: () => Navigator.pop(context, _over),
        ),
      ],
    );
  }
}

class _PersonDelay extends StatelessWidget {
  const _PersonDelay({required this.name, required this.delay});
  final String name;
  final double? delay;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(6, 6, 14, 6),
      decoration: BoxDecoration(
        color: s.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(22),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ExcludeSemantics(child: InitialsAvatar(name: name, size: 32)),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              '$name · ${delayLabel(delay)}',
              style: theme.textTheme.labelMedium?.copyWith(
                color: delay == null ? s.onSurfaceVariant : s.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
