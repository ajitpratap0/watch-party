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
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(icon, size: 48, color: s.primary),
                  const SizedBox(height: 18),
                  Semantics(
                    header: true,
                    liveRegion: true,
                    child: Text(
                      heading,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineSmall,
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
                  const SizedBox(height: 22),
                  PrimaryPill(
                    label: 'Back',
                    icon: Icons.arrow_back_rounded,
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
