import 'package:material_ui/material_ui.dart';

import '../apps/companion.dart';
import '../prefs/app_prefs.dart';
import '../theme/syncroom.dart';
import 'account_room_guard.dart';
import 'party_session.dart';

class MomentsButton extends StatelessWidget {
  const MomentsButton({super.key, required this.session});
  final PartySession session;

  void _open(BuildContext context) {
    if (!session.ready) return;
    final prefs = PrefsScope.of(context);
    final generation = prefs.accountGeneration;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : null,
      builder: (_) => AccountRoomGuard(
        prefs: prefs,
        generation: generation,
        builder: (_, current) =>
            _MomentsSheet(session: session, current: current),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'Private moments',
    icon: const Icon(Icons.bookmark_border),
    onPressed: session.ready ? () => _open(context) : null,
  );
}

class _MomentsSheet extends StatefulWidget {
  const _MomentsSheet({required this.session, required this.current});
  final PartySession session;
  final bool Function() current;

  @override
  State<_MomentsSheet> createState() => _MomentsSheetState();
}

class _MomentsSheetState extends State<_MomentsSheet> {
  bool _unavailable = false;

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final moments = session.moments!;
    return SafeArea(
      child: ListenableBuilder(
        listenable: Listenable.merge([session, moments]),
        builder: (context, _) => ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(20),
          children: [
            Text(
              'Private moments',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(
              isCompanionId(session.state.mediaId)
                  ? 'Room estimates may differ from your streaming app.'
                  : 'Times are approximate.',
            ),
            const Text('Only on this device until you leave or change titles.'),
            const SizedBox(height: 12),
            FilledButton.icon(
              icon: const Icon(Icons.bookmark_add_outlined),
              label: const Text('Mark this moment'),
              onPressed: !session.ready || session.state.mediaId == null
                  ? null
                  : () {
                      if (!mounted ||
                          !widget.current() ||
                          ModalRoute.isCurrentOf(context) != true) {
                        return;
                      }
                      final saved = session.markMoment();
                      setState(() => _unavailable = !saved);
                    },
            ),
            if (_unavailable)
              Semantics(
                liveRegion: true,
                child: const Text(
                  'Room time unavailable. Try again after syncing.',
                ),
              ),
            if (moments.markers.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 16),
                child: Text('No moments yet.'),
              ),
            for (final marker in moments.markers.reversed)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  marker.viewers == 0 ? Icons.bookmark : Icons.groups_outlined,
                ),
                title: Text(formatClock(marker.seconds.toDouble())),
                subtitle: Text(
                  marker.viewers == 0
                      ? 'Your bookmark'
                      : 'Suggested · ${marker.viewers} viewers reacted',
                ),
              ),
          ],
        ),
      ),
    );
  }
}
