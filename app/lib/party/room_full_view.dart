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
                  radius: SyncRoom.radius2xl,
                  padding: const EdgeInsets.all(SyncRoom.gutterXl),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 72,
                        height: 72,
                        decoration: BoxDecoration(
                          color: s.primary.withValues(alpha: 0.10),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.group_off,
                          size: 32,
                          color: s.primary,
                        ),
                      ),
                      const SizedBox(height: SyncRoom.gutterLg),
                      Text(
                        'This party is full ($maxMembers people max)',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineSmall,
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
                      SizedBox(
                        width: double.infinity,
                        child: PrimaryPill(
                          label: 'Back',
                          icon: Icons.arrow_back,
                          onPressed:
                              onBack ?? () => Navigator.of(context).maybePop(),
                        ),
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
