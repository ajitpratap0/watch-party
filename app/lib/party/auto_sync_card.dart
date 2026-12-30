import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../apps/companion.dart';
import '../prefs/app_prefs.dart';
import '../sync/media_sync.dart';
import 'auto_sync.dart';
import 'party_session.dart';

/// Turns auto-sync on for this phone and says what it's doing. Owns the
/// [AutoSync] for as long as the room shows this streaming app.
class AutoSyncCard extends StatefulWidget {
  const AutoSyncCard({
    super.key,
    required this.session,
    required this.media,
    required this.app,
    this.offer = true,
  });

  /// Whether to show the way to turn it on. Not worth a tap mid-countdown.
  final bool offer;
  final PartySession session;
  final MediaSync media;
  final CompanionApp app;

  @override
  State<AutoSyncCard> createState() => _AutoSyncCardState();
}

class _AutoSyncCardState extends State<AutoSyncCard>
    with WidgetsBindingObserver {
  late AppPrefs _prefs;
  AutoSync? _sync;

  /// Null while unknown.
  bool? _access;
  int _check = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _prefs = PrefsScope.of(context);
    unawaited(_refresh());
  }

  @override
  void didUpdateWidget(AutoSyncCard old) {
    super.didUpdateWidget(old);
    if (old.session != widget.session ||
        old.media != widget.media ||
        old.app != widget.app) {
      _stop();
      unawaited(_refresh());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from Settings, where access may have been given or withdrawn.
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stop();
    super.dispose();
  }

  void _stop() {
    _sync?.dispose();
    _sync = null;
  }

  Future<void> _refresh() async {
    final check = ++_check;
    if (!_prefs.autoSync) {
      if (_sync != null) setState(_stop);
      return;
    }
    final access = await widget.media.hasAccess();
    if (!mounted || check != _check || !_prefs.autoSync) return;
    setState(() {
      _access = access;
      if (!access) {
        _stop();
      } else {
        _sync ??= AutoSync(
          widget.session,
          widget.media,
          widget.app,
          onAccessLost: () {
            if (!mounted) return;
            setState(() {
              _stop();
              _access = false;
            });
          },
        );
      }
    });
  }

  Future<void> _turnOn() async {
    final name = widget.app.name;
    final agreed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text('Follow $name on this phone?'),
        content: Text(
          'The room can then pause and play $name here. If you’re the host, '
          'pausing or skipping in $name does the same for everyone. Guests '
          'share their position in the title with the room.\n\n'
          'Android allows this only with notification access. Yapcorn '
          'doesn’t read your notifications. It checks play, pause and time '
          'in the streaming apps it supports.\n\n'
          'Your phone will warn that this access can include your messages. '
          'On Xiaomi, Redmi and POCO phones it’s a full-screen warning with a '
          'box to tick. If you’d rather not, the countdown works without it.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Not now'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    if (agreed != true || !mounted) return;
    await _prefs.setAutoSync(true);
    if (!mounted) return;
    final access = await widget.media.hasAccess();
    if (!mounted) return;
    if (!access) await _openSettings();
    if (mounted) await _refresh();
  }

  Future<void> _openSettings() async {
    if (await widget.media.openSettings() || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Open Settings and search for “notification access”'),
      ),
    );
  }

  Future<void> _turnOff() async {
    await _prefs.setAutoSync(false);
    if (mounted) await _refresh();
  }

  String _describe(AutoSync sync) {
    final name = widget.app.name;
    final host = widget.session.isHost;
    if (sync.unresponsive && sync.status == AutoSyncStatus.mismatch) {
      return '$name didn’t respond. Use its own controls.';
    }
    return switch (sync.status) {
      AutoSyncStatus.waiting => 'Open the title in $name to begin.',
      AutoSyncStatus.holding => 'Waiting for $name. It may be showing an ad.',
      AutoSyncStatus.noPosition => '$name isn’t sharing its position.',
      AutoSyncStatus.ready =>
        host
            ? '$name is ready. Start the countdown.'
            : '$name is ready. It starts with the countdown.',
      AutoSyncStatus.inSync =>
        host ? 'The room is following your $name.' : 'In sync with the room.',
      AutoSyncStatus.drifted =>
        host ? 'Moving the room to you…' : '${describeDrift(sync.drift!)}.',
      AutoSyncStatus.farApart =>
        'You and the room are far apart. Check that it’s the same episode.',
      AutoSyncStatus.live =>
        'This looks like live TV. Pause and play are shared, times aren’t.',
      AutoSyncStatus.jumping => 'Catching up with the room…',
      AutoSyncStatus.mismatch =>
        widget.session.state.playing
            ? 'The room is playing. Your $name is paused.'
            : 'The room is paused. Your $name is playing.',
    };
  }

  /// Mint in step, butter when it needs a look, quiet otherwise.
  Color _tone(AutoSync sync, ColorScheme s) => switch (sync.status) {
    AutoSyncStatus.inSync => s.secondary,
    AutoSyncStatus.holding ||
    AutoSyncStatus.noPosition ||
    AutoSyncStatus.drifted ||
    AutoSyncStatus.farApart ||
    AutoSyncStatus.mismatch => s.tertiary,
    AutoSyncStatus.waiting ||
    AutoSyncStatus.ready ||
    AutoSyncStatus.live ||
    AutoSyncStatus.jumping => s.onSurface,
  };

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final sync = _sync;
    if (!_prefs.autoSync) {
      if (!widget.offer) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Center(
          child: TextButton.icon(
            onPressed: _turnOn,
            icon: const Icon(Icons.sync_rounded, size: 18),
            label: Text(
              'Follow my ${widget.app.name}',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }
    if (sync == null) {
      if (_access == null) return const SizedBox.shrink();
      return _status(
        'Notification access is off, so the room can’t follow '
        '${widget.app.name}.',
        s.tertiary,
        icon: Icons.sync_disabled_rounded,
        action: FilledButton.tonal(
          onPressed: _openSettings,
          child: const Text('Settings'),
        ),
      );
    }
    return ListenableBuilder(
      listenable: Listenable.merge([sync, widget.session]),
      builder: (context, _) => _status(
        _describe(sync),
        _tone(sync, s),
        action:
            !widget.session.isHost &&
                sync.canJump &&
                (sync.status == AutoSyncStatus.drifted ||
                    sync.status == AutoSyncStatus.farApart ||
                    sync.status == AutoSyncStatus.mismatch)
            ? FilledButton.tonal(
                onPressed: sync.jump,
                child: const Text('Jump to the room'),
              )
            : null,
      ),
    );
  }

  Widget _status(
    String text,
    Color tone, {
    IconData icon = Icons.sync_rounded,
    Widget? action,
  }) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHigh.withValues(alpha: .6),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 14, 8, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(icon, size: 20, color: tone),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        text,
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: tone,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
              ),
              // The thing to do sits first when the two need a line each.
              OverflowBar(
                alignment: action == null
                    ? MainAxisAlignment.end
                    : MainAxisAlignment.spaceBetween,
                overflowAlignment: OverflowBarAlignment.end,
                overflowDirection: VerticalDirection.up,
                spacing: 4,
                children: [
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: theme.colorScheme.onSurfaceVariant,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: _turnOff,
                    child: Text('Stop following ${widget.app.name}'),
                  ),
                  ?action,
                ],
              ),
              const SizedBox(height: 4),
            ],
          ),
        ),
      ),
    );
  }
}
