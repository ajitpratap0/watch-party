import 'package:material_ui/material_ui.dart';

import '../sync/protocol.dart';
import '../ui/glass.dart';

/// Shown instead of the room once the server closed it to this account.
class RoomClosedView extends StatelessWidget {
  const RoomClosedView({super.key, required this.reason, required this.title});
  final RoomClosure reason;
  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final (icon, heading, body) = switch (reason) {
      RoomClosure.removed => (
        Icons.person_off_outlined,
        'You were removed from this room',
        'The host removed you from “$title”, so you can’t rejoin it.',
      ),
      RoomClosure.ended => (
        Icons.movie_filter_outlined,
        'This room has ended',
        '“$title” is over. Start a new room to keep watching together.',
      ),
      RoomClosure.unavailable => (
        Icons.no_meeting_room_outlined,
        'This room isn’t available',
        'You can’t join “$title”.',
      ),
    };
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
                            Center(
                              child: Container(
                                width: 88,
                                height: 88,
                                decoration: BoxDecoration(
                                  color: s.surfaceContainerHigh,
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(icon, size: 40, color: s.primary),
                              ),
                            ),
                            const SizedBox(height: 24),
                            Semantics(
                              header: true,
                              liveRegion: true,
                              child: Text(
                                heading,
                                textAlign: TextAlign.center,
                                style: theme.textTheme.headlineMedium,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              body,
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
                    label: 'Back',
                    onPressed: () => Navigator.of(context).maybePop(),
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
