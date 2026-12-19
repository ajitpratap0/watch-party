import 'package:material_ui/material_ui.dart';

import '../sync/protocol.dart' show maxMembers;
import '../theme/syncroom.dart';
import '../ui/glass.dart';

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
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: AmbientBackdrop(
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.all(SyncRoom.gutterXl),
                child: GlassCard(
                  padding: const EdgeInsets.all(SyncRoom.gutterXl),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.group_off, size: 48, color: s.primary),
                      const SizedBox(height: SyncRoom.gutterLg),
                      Text(
                        'This party is full ($maxMembers people max)',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.titleLarge,
                      ),
                      const SizedBox(height: SyncRoom.gutterSm),
                      Text(
                        '“$title” already has everyone it can fit. Try again '
                        'once someone leaves, or start your own party.',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: s.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: SyncRoom.gutterLg),
                      PrimaryPill(
                        label: 'Back',
                        icon: Icons.arrow_back,
                        onPressed:
                            onBack ?? () => Navigator.of(context).maybePop(),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
