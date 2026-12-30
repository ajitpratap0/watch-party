import 'package:material_ui/material_ui.dart';

import '../prefs/app_prefs.dart';
import '../ui/glass.dart';
import 'account_room_guard.dart';
import 'party_session.dart';

/// Who is in the room, who hosts, and who has checked in.
Future<void> showWatchingTogether(
  BuildContext context,
  PartySession session,
) async {
  final prefs = PrefsScope.of(context);
  final generation = prefs.accountGeneration;
  await showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    sheetAnimationStyle: MediaQuery.disableAnimationsOf(context)
        ? AnimationStyle.noAnimation
        : null,
    builder: (_) => AccountRoomGuard(
      prefs: prefs,
      generation: generation,
      builder: (_, _) => ListenableBuilder(
        listenable: session,
        builder: (sheet, _) => SheetBody(
          children: [
            SheetHeader(
              'Watching together',
              onClose: () {
                if (sheet.mounted && ModalRoute.of(sheet)?.isCurrent == true) {
                  Navigator.of(sheet).maybePop();
                }
              },
            ),
            const SizedBox(height: 4),
            if (!session.ready)
              const Text('Reconnecting…')
            else
              for (final person in session.members)
                ListRow(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  leading: InitialsAvatar(name: person.name, size: 44),
                  title: person.name,
                  subtitle: [
                    if (person.id == session.me?.id) 'You',
                    person.id == session.hostId ? 'Host' : 'Guest',
                    if (session.watchTogether &&
                        session.clockReady &&
                        !session.state.playing)
                      switch (session.watchReadiness[person.id]) {
                        'ready' => 'Ready',
                        'wait' => 'Needs time',
                        _ => 'Not checked in',
                      },
                  ].join(' · '),
                ),
          ],
        ),
      ),
    ),
  );
}
