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
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Material(
                color: s.surfaceContainer,
                borderRadius: BorderRadius.circular(SyncRoom.radius2xl),
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: CircleAvatar(
                          radius: 36,
                          backgroundColor: s.primary.withValues(alpha: .12),
                          child: Icon(
                            Icons.event_seat_rounded,
                            size: 32,
                            color: s.primary,
                          ),
                        ),
                      ),
                      const SizedBox(height: 18),
                      Semantics(
                        header: true,
                        liveRegion: true,
                        child: Text(
                          'This party is full ($maxMembers people max)',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.headlineSmall,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'There are no seats left in “$title”. Go back and reopen the invite when someone leaves.',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: s.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 22),
                      PrimaryPill(
                        label: 'Back',
                        icon: Icons.arrow_back_rounded,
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
