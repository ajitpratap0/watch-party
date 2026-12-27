import 'package:material_ui/material_ui.dart';

import '../theme/syncroom.dart';

/// The same masthead appears before and after sign-in.
class CinemaMark extends StatelessWidget {
  const CinemaMark({super.key});

  @override
  Widget build(BuildContext context) => Row(
    children: [
      const DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(
            colors: [Color(0xffffd69f), Color(0xffff9066)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: Padding(
          padding: EdgeInsets.all(6),
          child: Icon(
            Icons.movie_filter_rounded,
            color: Color(0xff0f0d1b),
            size: 20,
          ),
        ),
      ),
      const SizedBox(width: 9),
      Flexible(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            'SyncRoom',
            maxLines: 1,
            style: Theme.of(context).textTheme.titleLarge?.copyWith(
              fontSize: 21,
              letterSpacing: -.9,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    ],
  );
}

/// Decorative art reserves its space even if the local asset is unavailable.
class CinemaBanner extends StatelessWidget {
  const CinemaBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final surface = Theme.of(context).colorScheme.surface;
    final transparent = surface.withValues(alpha: 0);
    final reduced = MediaQuery.disableAnimationsOf(context);
    final large = MediaQuery.textScalerOf(context).scale(14) > 18;
    final size = MediaQuery.sizeOf(context);
    final limit =
        size.height * (large ? .15 : (size.aspectRatio > 1 ? .20 : .30));
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: limit),
      child: AspectRatio(
        aspectRatio: 1.62,
        child: ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              TweenAnimationBuilder<double>(
                tween: Tween(begin: reduced ? 1 : 1.04, end: 1),
                duration: reduced
                    ? Duration.zero
                    : const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
                builder: (context, scale, child) =>
                    Transform.scale(scale: scale, child: child),
                child: const CinemaArt('assets/images/moonlit.webp'),
              ),
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [surface, transparent, transparent, surface],
                    stops: const [0, .12, .66, 1],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class CinemaArt extends StatelessWidget {
  const CinemaArt(this.path, {super.key});
  final String path;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Image.asset(
      path,
      fit: BoxFit.cover,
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
            fontFamily: SyncRoom.heading,
            fontWeight: FontWeight.bold,
            fontSize: large ? 26 : (welcome ? 35 : 32),
            letterSpacing: -1.3,
            height: 1.12,
          ),
        ),
      ),
    );
  }
}
