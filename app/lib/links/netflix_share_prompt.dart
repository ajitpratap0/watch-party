import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../apps/streaming_apps.dart';
import '../prefs/app_prefs.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'netflix_shares.dart';

/// An incoming share never pushes over a screen or interrupts a room.
class NetflixSharePrompt extends StatelessWidget {
  const NetflixSharePrompt({super.key, required this.onReview, this.account});
  final ValueChanged<String> onReview;
  final String? account;

  @override
  Widget build(BuildContext context) {
    final inbox = NetflixShareScope.of(context);
    final draft = inbox?.pending;
    if (inbox == null || draft == null) return const SizedBox.shrink();
    final prefs = PrefsScope.of(context);
    if (!prefs.roomsAllowed ||
        (account != null && prefs.pendingCreation.account != account)) {
      return const SizedBox.shrink();
    }
    final generation = prefs.accountGeneration;
    bool take() =>
        context.mounted &&
        ModalRoute.of(context)?.isCurrent == true &&
        prefs.accountGeneration == generation &&
        inbox.consume(draft);

    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        SyncRoom.pageMargin,
        4,
        SyncRoom.pageMargin,
        8,
      ),
      child: GlassCard(
        color: Glass.raised(theme.colorScheme),
        padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
        child: Row(
          children: [
            const ExcludeSemantics(
              child: AppBadge(StreamingApp.netflix, size: 32),
            ),
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: TextButton(
                  style: TextButton.styleFrom(alignment: Alignment.centerLeft),
                  onPressed: () {
                    if (take()) onReview(draft.ref);
                  },
                  child: Text(context.text.commonReviewNetflixLink),
                ),
              ),
            ),
            IconButton(
              tooltip: context.text.netflixSharePromptDismissNetflixLink,
              onPressed: take,
              icon: const Icon(Icons.close_rounded, size: 20),
            ),
          ],
        ),
      ),
    );
  }
}
