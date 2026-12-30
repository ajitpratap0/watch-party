import 'package:material_ui/material_ui.dart';

import '../prefs/app_prefs.dart';
import '../ui/glass.dart';

/// Keep an owned overlay's route while removing its ended account's content.
class AccountRoomGuard extends StatelessWidget {
  const AccountRoomGuard({
    super.key,
    required this.prefs,
    required this.generation,
    required this.builder,
  });

  final AppPrefs prefs;
  final int generation;
  final Widget Function(BuildContext, bool Function()) builder;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: prefs,
    builder: (context, _) {
      bool current() =>
          context.mounted &&
          prefs.roomsAllowed &&
          prefs.accountGeneration == generation;
      if (current()) return builder(context, current);
      return Material(
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Your account changed. Reopen the room to continue.',
                ),
                TextButton(
                  onPressed: () {
                    if (context.mounted &&
                        ModalRoute.of(context)?.isCurrent == true) {
                      Navigator.of(context).maybePop();
                    }
                  },
                  child: const Text('Close'),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// Deny an entry dispatched before an account change, including before mount.
class AccountEndedRoom extends StatelessWidget {
  const AccountEndedRoom({super.key});

  @override
  Widget build(BuildContext context) => const Scaffold(
    body: Column(
      children: [
        SafeArea(bottom: false, child: BackTitle('Watch party')),
        Expanded(
          child: Center(
            child: Text('Your account changed. Reopen the room to join.'),
          ),
        ),
      ],
    ),
  );
}
