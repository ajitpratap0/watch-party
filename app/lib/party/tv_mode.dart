import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../apps/companion.dart';
import '../files/local_video.dart';
import '../prefs/app_prefs.dart';
import '../sync/protocol.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import '../voice/voice_service.dart';
import 'party_session.dart';

/// TV mode: the title plays on a TV or laptop and this phone is the room.
/// It shows a clock to read across a sofa, one tap to say where you are, and
/// push-to-talk so the TV's sound stays out of the call.

/// True while the room's title (or the one it is waiting for) plays outside
/// Yapcorn on this viewer's TV or laptop. YouTube and people's own files
/// always play on the phone.
bool inTvMode(AppPrefs prefs, PartySession session) {
  if (prefs.watchPlace?.isBigScreen != true) return false;
  final mediaId = session.state.mediaId;
  return mediaId == null
      ? CompanionApp.forAppId(session.appId ?? '') != null
      : isCompanionId(mediaId) && !isFileId(mediaId);
}

/// Past this point a running clock is more likely forgotten than watched.
const _awakeLimitSeconds = 5 * 3600;

/// Whether the clock needs the screen on: only while the title is running.
bool keepsScreenAwake(PlaybackState state, double position) =>
    state.playing && position < _awakeLimitSeconds;

/// "Where are you watching?", asked once and changeable from the room.
class WatchPlacePrompt extends StatelessWidget {
  const WatchPlacePrompt({
    super.key,
    required this.selected,
    required this.onSelected,
  });
  final WatchPlace? selected;
  final ValueChanged<WatchPlace> onSelected;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Semantics(
        header: true,
        child: Text(
          context.text.tvWhereAreYouWatching,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleSmall,
        ),
      ),
      const SizedBox(height: 6),
      Wrap(
        alignment: WrapAlignment.center,
        spacing: 8,
        children: [
          for (final place in WatchPlace.values)
            ChoiceChip(
              avatar: Icon(place.icon, size: 18),
              showCheckmark: false,
              label: Text(place.label),
              selected: place == selected,
              onSelected: (_) => onSelected(place),
            ),
        ],
      ),
    ],
  );
}

/// The four nudges that line a time up with the streaming app.
class TimeSteps extends StatelessWidget {
  const TimeSteps({super.key, required this.onStep, required this.semantics});
  final ValueChanged<int> onStep;

  /// What the steps change, such as "your time".
  final String semantics;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      for (final (i, d) in const [-10, -1, 1, 10].indexed) ...[
        if (i > 0) const SizedBox(width: 8),
        Expanded(
          child: TextButton(
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size.square(48),
              backgroundColor: Theme.of(context)
                  .colorScheme
                  .surfaceContainerHigh,
              foregroundColor: Theme.of(context).colorScheme.onSurface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
            onPressed: () => onStep(d),
            child: Text(
              d > 0 ? '+$d' : '−${-d}',
              semanticsLabel: d > 0
                  ? context.text.stepAdd(d, semantics)
                  : context.text.stepSubtract(-d, semantics),
            ),
          ),
        ),
      ],
    ],
  );
}

/// One tap shares the time shown; the steps line it up with the big screen.
class TvPosition extends StatelessWidget {
  const TvPosition({
    super.key,
    required this.value,
    required this.onStep,
    required this.onEdit,
    required this.onSend,
  });
  final double value;
  final ValueChanged<int> onStep;
  final VoidCallback? onEdit;
  final VoidCallback? onSend;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: FilledButton.tonal(
                key: const ValueKey('tv-report'),
                onPressed: onSend,
                child: Text(
                  context.text.tvImAtPosition(formatClock(value)),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
            ),
            const SizedBox(width: 10),
            GlassIconButton(
              icon: Icons.edit_outlined,
              tooltip: context.text.tvTypeYourTime,
              size: 52,
              onPressed: onEdit,
            ),
          ],
        ),
        const SizedBox(height: 10),
        TimeSteps(onStep: onStep, semantics: context.text.tvYourTime),
      ],
    );
  }
}

/// Hold to open the microphone, let go to close it. The regular mute button
/// still leaves it open; this then becomes the way to close it.
class HoldToTalk extends StatefulWidget {
  const HoldToTalk(this.voice, {super.key});
  final CloudflareVoice voice;

  @override
  State<HoldToTalk> createState() => _HoldToTalkState();
}

class _HoldToTalkState extends State<HoldToTalk> with WidgetsBindingObserver {
  int? _pointer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _release();
  }

  @override
  void didUpdateWidget(HoldToTalk oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.voice != widget.voice) _closeLater(oldWidget.voice);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _closeLater(widget.voice);
    super.dispose();
  }

  // The pointer-up will never reach a removed button, and listeners cannot be
  // notified while the tree is being torn down.
  void _closeLater(CloudflareVoice voice) {
    if (_pointer == null) return;
    _pointer = null;
    scheduleMicrotask(() => unawaited(voice.setMuted(true)));
  }

  void _press(int pointer) {
    if (_pointer != null) return;
    setState(() => _pointer = pointer);
    unawaited(widget.voice.setMuted(false));
  }

  void _release([int? pointer]) {
    if (_pointer == null || (pointer != null && pointer != _pointer)) return;
    setState(() => _pointer = null);
    unawaited(widget.voice.setMuted(true));
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: widget.voice.muted,
    builder: (context, muted, _) {
      final s = Theme.of(context).colorScheme;
      final held = _pointer != null;
      final label = held
          ? context.text.tvTalking
          : muted
          ? context.text.tvHoldToTalk
          : context.text.tvTapToMute;
      final color = muted ? s.onSurface : s.onSecondary;
      // Screen readers cannot hold, so activating it switches the mic instead.
      return Semantics(
        container: true,
        button: true,
        label: muted
            ? context.text.tvTurnMicrophoneOn
            : context.text.tvTurnMicrophoneOff,
        onTap: () => unawaited(widget.voice.setMuted(!muted)),
        excludeSemantics: true,
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (event) => _press(event.pointer),
          onPointerUp: (event) => _release(event.pointer),
          onPointerCancel: (event) => _release(event.pointer),
          child: Container(
            key: const ValueKey('hold-to-talk'),
            constraints: const BoxConstraints(minHeight: 48, minWidth: 148),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: BoxDecoration(
              color: muted ? s.surfaceContainerHigh : s.secondary,
              borderRadius: Glass.pill,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.mic_rounded, size: 20, color: color),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    label,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.labelLarge
                        ?.copyWith(color: color),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// Holds the phone's screen on while [enabled] and mounted. The native side
/// clears it with the activity, so a crash cannot leave it set.
class KeepAwake extends StatefulWidget {
  const KeepAwake({super.key, required this.enabled, required this.child});
  final bool enabled;
  final Widget child;

  @visibleForTesting
  static const channel = MethodChannel('app.watchparty/keep_awake');

  @override
  State<KeepAwake> createState() => _KeepAwakeState();
}

class _KeepAwakeState extends State<KeepAwake> {
  // Two rooms can overlap during navigation. One leaving must not turn the
  // other's screen off.
  static final _holders = <_KeepAwakeState>{};

  void _set(bool on) {
    final before = _holders.isNotEmpty;
    on ? _holders.add(this) : _holders.remove(this);
    if (before != _holders.isNotEmpty) unawaited(_send(_holders.isNotEmpty));
  }

  static Future<void> _send(bool on) async {
    try {
      await KeepAwake.channel.invokeMethod<void>('set', on);
    } on MissingPluginException {
      // Desktop, web and tests have no native side.
    } on PlatformException {
      // The room works without it; the screen follows the phone's timeout.
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.enabled) _set(true);
  }

  @override
  void didUpdateWidget(KeepAwake oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled != widget.enabled) _set(widget.enabled);
  }

  @override
  void dispose() {
    _set(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
