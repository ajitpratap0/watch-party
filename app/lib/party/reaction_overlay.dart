import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../sync/protocol.dart' show ReactionReceived;
import '../sync/protocol.dart' as protocol show reactions;

/// Floating emoji over the player: each incoming reaction rises from the
/// bottom and fades out. With reduce motion on (system "remove animations"),
/// reactions appear in place and fade, without moving.
///
/// Purely decorative: it ignores touches and is hidden from screen readers.
class ReactionOverlay extends StatefulWidget {
  const ReactionOverlay({
    super.key,
    required this.reactions,
    this.duration = const Duration(milliseconds: 2400),
    this.maxVisible = 24,
  });

  final Stream<ReactionReceived> reactions;

  /// How long one emoji stays up.
  final Duration duration;

  /// Most emoji on screen at once; the oldest go first in a flood.
  final int maxVisible;

  @override
  State<ReactionOverlay> createState() => ReactionOverlayState();
}

class _Floater {
  _Floater(this.id, this.emoji, this.controller, this.x, this.phase);
  final int id;
  final String emoji;
  final AnimationController controller;

  /// Horizontal start, 0..1 of the width.
  final double x;

  /// Sway offset, so neighbours don't move in lockstep.
  final double phase;
}

class ReactionOverlayState extends State<ReactionOverlay>
    with TickerProviderStateMixin {
  final _floaters = <_Floater>[];
  final _random = math.Random();
  StreamSubscription<ReactionReceived>? _sub;
  bool _reduceMotion = false;
  int _nextId = 0;

  /// Emoji currently on screen (for tests).
  @visibleForTesting
  List<String> get visible => [for (final f in _floaters) f.emoji];

  @override
  void initState() {
    super.initState();
    _sub = widget.reactions.listen(_add);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
  }

  @override
  void didUpdateWidget(ReactionOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reactions != widget.reactions) {
      _sub?.cancel();
      _sub = widget.reactions.listen(_add);
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    for (final f in _floaters) {
      f.controller.dispose();
    }
    super.dispose();
  }

  void _add(ReactionReceived r) {
    if (!mounted || !protocol.reactions.contains(r.emoji)) return;
    while (_floaters.length >= widget.maxVisible) {
      _floaters.removeAt(0).controller.dispose();
    }
    final controller = AnimationController(
      vsync: this,
      // Without motion there's nothing to watch rise; a shorter blink will do.
      duration: _reduceMotion ? widget.duration * 0.6 : widget.duration,
    );
    final f = _Floater(
      _nextId++,
      r.emoji,
      controller,
      0.15 + _random.nextDouble() * 0.7,
      _random.nextDouble() * math.pi * 2,
    );
    setState(() => _floaters.add(f));
    controller.forward().whenComplete(() {
      if (!mounted || !_floaters.remove(f)) return;
      controller.dispose();
      setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ExcludeSemantics(
        child: LayoutBuilder(
          builder: (context, box) => Stack(
            clipBehavior: Clip.hardEdge,
            children: [
              for (final f in _floaters)
                AnimatedBuilder(
                  key: ValueKey(f.id),
                  animation: f.controller,
                  builder: (context, child) =>
                      _place(f, f.controller.value, box, child!),
                  child: Text(
                    f.emoji,
                    style: const TextStyle(fontSize: 28, height: 1),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _place(_Floater f, double t, BoxConstraints box, Widget child) {
    const size = 32.0;
    // Fade in over the first 15%, hold, fade out over the last 40%.
    final opacity = t < 0.15
        ? t / 0.15
        : t > 0.6
        ? (1 - (t - 0.6) / 0.4)
        : 1.0;
    final left = (box.maxWidth - size) * f.x;
    if (_reduceMotion) {
      return Positioned(
        left: left,
        bottom: box.maxHeight * 0.2,
        child: Opacity(opacity: opacity.clamp(0, 1), child: child),
      );
    }
    final rise = Curves.easeOutCubic.transform(t) * box.maxHeight * 0.75;
    final sway = math.sin(t * math.pi * 3 + f.phase) * 10;
    final scale = t < 0.15 ? 0.6 + 0.4 * (t / 0.15) : 1.0;
    return Positioned(
      left: left + sway,
      bottom: 8 + rise,
      child: Opacity(
        opacity: opacity.clamp(0, 1),
        child: Transform.scale(scale: scale, child: child),
      ),
    );
  }
}
