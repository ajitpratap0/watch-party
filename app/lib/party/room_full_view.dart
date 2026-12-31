import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../sync/protocol.dart' show maxMembers;
import '../ui/glass.dart';
import '../ui/kernel.dart';

/// Shown instead of the room when the server turned us away because the
/// party already has [maxMembers] people. The client doesn't retry on its own.
class RoomFullView extends StatelessWidget {
  const RoomFullView({super.key, required this.title, this.onBack});
  final String title;

  /// Leave the room screen; defaults to popping the route.
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final roomy = MediaQuery.sizeOf(context).height >= 600;
    return Scaffold(
      body: AmbientSafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: Center(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (roomy) ...[
                              const Center(child: _FullRow()),
                              const SizedBox(height: 24),
                            ],
                            Semantics(
                              header: true,
                              liveRegion: true,
                              child: Text(
                                context.text.roomFullThisPartyIsFull,
                                textAlign: TextAlign.center,
                                style: theme.textTheme.headlineMedium,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              context.text.roomFullThereAreNoSeatsLeft(
                                title,
                                maxMembers,
                              ),
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: s.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  PrimaryPill(
                    label: context.text.commonBack,
                    onPressed: onBack ?? () => Navigator.of(context).maybePop(),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A row of seats, all taken.
class _FullRow extends StatelessWidget {
  const _FullRow();

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox(
      width: 208,
      height: 64,
      child: Stack(
        children: [
          for (final (i, coat) in Kernel.coats.take(4).indexed)
            Positioned(
              left: i * 48,
              child: CustomPaint(
                size: const Size.square(64),
                painter: KernelPainter(
                  colors: coat,
                  gap: Theme.of(context).colorScheme.surface,
                ),
              ),
            ),
        ],
      ),
    ),
  );
}
