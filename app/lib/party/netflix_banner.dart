import 'package:material_ui/material_ui.dart';

import '../prefs/app_prefs.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'account_room_guard.dart';
import 'party_session.dart';

/// Use our room artwork. A title link supplies no artwork or viewing history.
class NetflixBanner extends StatelessWidget {
  const NetflixBanner({
    super.key,
    required this.session,
    required this.title,
    required this.onOptions,
  });

  final PartySession session;
  final String title;
  final VoidCallback? onOptions;

  Future<void> _people(BuildContext context) async {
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
          builder: (sheet, _) => SafeArea(
            top: false,
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Watching together',
                    style: Theme.of(sheet).textTheme.titleLarge,
                  ),
                  if (!session.ready)
                    const Text('Reconnecting…')
                  else
                    for (final person in session.members)
                      ListTile(
                        leading: InitialsAvatar(name: person.name),
                        title: Text(person.name),
                        subtitle: Text(
                          [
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
                      ),
                  TextButton(
                    onPressed: () {
                      if (sheet.mounted &&
                          ModalRoute.of(sheet)?.isCurrent == true) {
                        Navigator.of(sheet).maybePop();
                      }
                    },
                    child: const Text('Done'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final count = session.members.length;
    const tint = Color(0xDA1C1346);
    return Stack(
      alignment: Alignment.bottomCenter,
      children: [
        Positioned.fill(
          child: ExcludeSemantics(
            child: Image.asset(
              'assets/images/rooftop-cinema.jpg',
              fit: BoxFit.cover,
              alignment: Alignment.topCenter,
            ),
          ),
        ),
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.transparent,
                  const Color(0xDB120B30),
                  theme.colorScheme.surfaceContainerLow,
                ],
                stops: const [0.26, 0.80, 1],
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    child: TextButton.icon(
                      onPressed: () => _people(context),
                      style: TextButton.styleFrom(
                        backgroundColor: tint,
                        foregroundColor: Colors.white,
                        shape: const StadiumBorder(),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                      ),
                      icon: const Icon(Icons.people_alt_rounded, size: 18),
                      label: Text(
                        !session.ready
                            ? 'Reconnecting…'
                            : count == 1
                            ? '1 in room'
                            : '$count together',
                      ),
                    ),
                  ),

                  GlassIconButton(
                    tooltip: 'Netflix options',
                    icon: Icons.more_horiz,
                    size: 48,
                    color: tint,
                    iconColor: Colors.white,
                    onPressed: onOptions,
                  ),
                ],
              ),
              const SizedBox(height: 36),
              Container(
                decoration: BoxDecoration(
                  color:
                      theme.brightness == Brightness.light ||
                          MediaQuery.highContrastOf(context)
                      ? theme.colorScheme.surfaceContainerLow
                      : Colors.transparent,
                  borderRadius: const BorderRadius.all(
                    Radius.circular(SyncRoom.radiusXl),
                  ),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                child: Semantics(
                  header: true,
                  child: Text(
                    title,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.headlineSmall,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
