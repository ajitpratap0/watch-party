import 'package:material_ui/material_ui.dart';

/// The popcorn outline from the logo, reused wherever the app shows a person.
///
/// The proportions follow `docs/icon/yapcorn_icon.py`, evened out so that an
/// initial sits in the middle at small sizes.
abstract final class Kernel {
  static final Path _unit = () {
    var path = Path();
    for (final (x, y, r) in const [
      (.50, .27, .27),
      (.25, .47, .25),
      (.75, .47, .25),
      (.33, .74, .25),
      (.67, .74, .25),
      (.50, .52, .27),
    ]) {
      path = Path.combine(
        PathOperation.union,
        path,
        Path()..addOval(Rect.fromCircle(center: Offset(x, y), radius: r)),
      );
    }
    return path;
  }();

  static Path path(Rect rect) => _unit.transform(
    (Matrix4.translationValues(
      rect.left,
      rect.top,
      0,
    )..scaleByDouble(rect.width, rect.height, 1, 1)).storage,
  );

  /// Text on any kernel, the colour of the faces in the logo.
  static const ink = Color(0xFF2A1247);

  static const _coats = [
    [Color(0xFFFFFFFF), Color(0xFFFFF1D6), Color(0xFFFFD8A0)],
    [Color(0xFFFFB3C6), Color(0xFFFF8DB6), Color(0xFFFF7480)],
    [Color(0xFFF0E0FF), Color(0xFFD9B0FF), Color(0xFFB98AFF)],
    [Color(0xFFFFE0D1), Color(0xFFFFB59A), Color(0xFFFF8F7A)],
  ];

  /// The same name always gets the same coat, on every phone.
  static List<Color> coat(String name) =>
      _coats[name.trim().runes.fold(0, (sum, r) => sum + r) % _coats.length];
}

/// Paints one kernel, with an optional ring for hosts and people on voice.
class KernelPainter extends CustomPainter {
  const KernelPainter({required this.colors, this.ring, required this.gap});
  final List<Color> colors;
  final Color? ring;

  /// Drawn around the kernel so that overlapping people stay distinct.
  final Color gap;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    final edge = (size.shortestSide * .055).clamp(1.5, 4.0);
    final outer = Kernel.path(bounds);
    final mark = ring;
    if (mark != null) {
      canvas.drawPath(outer, Paint()..color = mark);
      canvas.drawPath(Kernel.path(bounds.deflate(edge)), Paint()..color = gap);
    } else {
      canvas.drawPath(outer, Paint()..color = gap);
    }
    final body = bounds.deflate(mark == null ? edge : edge * 2);
    canvas.drawPath(
      Kernel.path(body),
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-.3, -.45),
          radius: .95,
          colors: colors,
          stops: const [0, .45, 1],
        ).createShader(body),
    );
  }

  @override
  bool shouldRepaint(KernelPainter old) =>
      old.colors != colors || old.ring != ring || old.gap != gap;
}
