import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../sync/protocol.dart' show ReactionReceived;
import '../sync/protocol.dart' as protocol show reactions;

/// Reactions rise through side lanes above the caption area. With reduce motion on,
/// reactions appear in place and fade, without moving.
///
/// Purely decorative: it ignores touches and is hidden from screen readers.
class ReactionOverlay extends StatefulWidget {
  const ReactionOverlay({
    super.key,
    required this.reactions,
    this.duration = const Duration(milliseconds: 1600),
    this.maxVisible = 24,
  }) : assert(maxVisible > 0);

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

  /// Side lane, 0..1 of the width.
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
      for (final f in _floaters) {
        f.controller.dispose();
      }
      _floaters.clear();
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
      // System animation compression must not turn a still reaction into a flash.
      animationBehavior: AnimationBehavior.preserve,
      duration: _reduceMotion ? widget.duration * 0.6 : widget.duration,
    );
    final f = _Floater(
      _nextId++,
      r.emoji,
      controller,
      (_nextId.isEven ? 0.03 : 0.87) + _random.nextDouble() * 0.10,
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
                Positioned(
                  key: ValueKey(f.id),
                  left: math.max(0, box.maxWidth - 32) * f.x,
                  bottom: box.maxHeight * .35,
                  child: AnimatedBuilder(
                    animation: f.controller,
                    builder: (context, child) =>
                        _place(f, f.controller.value, box, child!),
                    child: Text(
                      f.emoji,
                      textScaler: TextScaler.noScaling,
                      style: const TextStyle(fontSize: 28, height: 1),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _place(_Floater f, double t, BoxConstraints box, Widget child) {
    final opacity = t < .1
        ? t / .1
        : t > .65
        ? (1 - t) / .35
        : 1.0;
    final faded = Opacity(opacity: opacity.clamp(0, 1), child: child);
    if (_reduceMotion) return faded;
    final travel = math.min(80.0, math.max(0.0, box.maxHeight * .6 - 32));
    return Transform.translate(
      offset: Offset(
        math.sin(t * math.pi * 2 + f.phase) * 4,
        -Curves.easeOutCubic.transform(t) * travel,
      ),
      child: faded,
    );
  }
}
