import 'package:material_ui/material_ui.dart';

/// Local, decorative artwork. Room actions remain available if decoding fails.
class CinemaBanner extends StatelessWidget {
  const CinemaBanner({super.key, this.maxHeight = 192});

  final double maxHeight;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    height: (MediaQuery.sizeOf(context).width * 0.46).clamp(120, maxHeight),
    child: Image.asset(
      'assets/images/rooftop-cinema.jpg',
      excludeFromSemantics: true,
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        child: const Center(child: Icon(Icons.theaters_outlined, size: 48)),
      ),
    ),
  );
}
