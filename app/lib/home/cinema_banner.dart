import 'package:material_ui/material_ui.dart';

import '../theme/syncroom.dart';

/// The same masthead appears before and after sign-in.
class CinemaMark extends StatelessWidget {
  const CinemaMark({super.key, this.compact = false});

  /// The picture alone, for the side bar.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final size = compact ? 44.0 : 36.0;
    final mark = ClipRRect(
      borderRadius: BorderRadius.circular(size * .3),
      child: Image.asset(
        'assets/images/yapcorn-mark.png',
        width: size,
        height: size,
        semanticLabel: compact ? 'Yapcorn' : null,
        excludeFromSemantics: !compact,
        errorBuilder: (_, _, _) => SizedBox.square(dimension: size),
      ),
    );
    if (compact) return mark;
    return Row(
      children: [
        mark,
        const SizedBox(width: 10),
        Flexible(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              'Yapcorn',
              maxLines: 1,
              style: Theme.of(context).textTheme.headlineSmall
                  ?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
        ),
      ],
    );
  }
}

/// Decorative art reserves its space even if the local asset is unavailable.
class CinemaBanner extends StatelessWidget {
  const CinemaBanner({super.key, this.framed = false});

  /// On wide screens the picture is a card. On phones it melts into the page.
  final bool framed;

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final large = MediaQuery.textScalerOf(context).scale(14) > 18;
    final size = MediaQuery.sizeOf(context);
    final limit =
        size.height *
        (large
            ? .15
            : framed
            ? .46
            : (size.aspectRatio > 1 ? .20 : .235));
    final art = TweenAnimationBuilder<double>(
      tween: Tween(begin: reduced ? 1 : 1.04, end: 1),
      duration: reduced ? Duration.zero : const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      builder: (context, scale, child) =>
          Transform.scale(scale: scale, child: child),
      child: const CinemaArt(
        'assets/images/friends-night.webp',
        alignment: Alignment(0, .2),
      ),
    );
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: limit),
      child: AspectRatio(
        aspectRatio: framed ? 1.4 : 1.62,
        child: framed
            ? ClipRRect(
                borderRadius: BorderRadius.circular(SyncRoom.radius3xl),
                child: art,
              )
            : ClipRect(
                // Fade the artwork itself so the light behind the header
                // runs on.
                child: ShaderMask(
                  blendMode: BlendMode.dstIn,
                  shaderCallback: (bounds) => const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      Colors.black,
                      Colors.black,
                      Colors.transparent,
                    ],
                    stops: [0, .3, .62, 1],
                  ).createShader(bounds),
                  child: art,
                ),
              ),
      ),
    );
  }
}

class CinemaArt extends StatelessWidget {
  const CinemaArt(this.path, {super.key, this.alignment = Alignment.center});
  final String path;
  final Alignment alignment;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Image.asset(
      path,
      fit: BoxFit.cover,
      alignment: alignment,
      errorBuilder: (_, _, _) => ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        child: const Center(child: Icon(Icons.theaters_outlined, size: 40)),
      ),
    ),
  );
}

/// Paint-only entrance. The title remains readable throughout, with actions
/// already in their final positions.
class CinemaTitle extends StatelessWidget {
  const CinemaTitle(this.text, {super.key, this.welcome = false});
  final String text;
  final bool welcome;

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final large = MediaQuery.textScalerOf(context).scale(14) > 18;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: reduced ? 0 : 5, end: 0),
      duration: reduced ? Duration.zero : const Duration(milliseconds: 225),
      curve: const Interval(.2, 1, curve: Curves.easeOutCubic),
      builder: (_, dy, child) =>
          Transform.translate(offset: Offset(0, dy), child: child),
      child: Semantics(
        header: true,
        child: Text(
          text,
          style: Theme.of(context).textTheme.headlineLarge?.copyWith(
            fontSize: large ? 26 : (welcome ? 34 : 30),
            height: 1.18,
          ),
        ),
      ),
    );
  }
}
