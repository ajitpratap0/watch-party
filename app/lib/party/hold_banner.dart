import 'package:material_ui/material_ui.dart';

import '../theme/syncroom.dart';
import 'party_session.dart';

/// Says who the paused room is waiting for. The phone can tell that a video
/// has stopped, but not for certain that an ad is the reason.
class HoldBanner extends StatelessWidget {
  const HoldBanner({super.key, required this.session});
  final PartySession session;

  @override
  Widget build(BuildContext context) {
    final waiting = session.heldFor;
    if (waiting.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final others = [
      for (final m in session.members)
        if (m.id != session.me?.id && waiting.contains(m.id)) m.name,
    ];
    final text = switch (others) {
      [] => 'Everyone is waiting for your ad or video to finish loading',
      [final name] => 'Waiting for $name’s ad or video to load',
      _ => 'Waiting for ${others.length} people’s ads or videos to load',
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: SyncRoom.pageMargin),
      child: Row(
        children: [
          Icon(Icons.hourglass_top_rounded, size: 20, color: s.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: Text(
                text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium,
              ),
            ),
          ),
          if (session.isHost && others.isNotEmpty)
            TextButton(
              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
              onPressed: () => session.play(session.state.position),
              child: const Text('Don’t wait'),
            ),
        ],
      ),
    );
  }
}
