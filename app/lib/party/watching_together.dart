import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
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
              context.text.readinessWatchingTogether,
              onClose: () {
                if (sheet.mounted && ModalRoute.of(sheet)?.isCurrent == true) {
                  Navigator.of(sheet).maybePop();
                }
              },
            ),
            const SizedBox(height: 4),
            if (!session.ready)
              Text(context.text.commonReconnecting)
            else
              for (final person in session.members)
                ListRow(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  leading: InitialsAvatar(name: person.name, size: 44),
                  title: person.name,
                  subtitle: [
                    if (person.id == session.me?.id) context.text.commonYou,
                    person.id == session.hostId
                        ? context.text.readinessHost
                        : context.text.commonGuest,
                    if (session.watchTogether &&
                        session.clockReady &&
                        !session.state.playing)
                      switch (session.watchReadiness[person.id]) {
                        'ready' => context.text.readinessReady,
                        'wait' => context.text.readinessNeedsTime,
                        _ => context.text.readinessNotCheckedIn,
                      },
                  ].join(' · '),
                ),
          ],
        ),
      ),
    ),
  );
}
