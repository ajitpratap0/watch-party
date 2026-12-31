import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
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
                Text(context.text.accountRoomGuardYourAccountChangedReopenThe),
                TextButton(
                  onPressed: () {
                    if (context.mounted &&
                        ModalRoute.of(context)?.isCurrent == true) {
                      Navigator.of(context).maybePop();
                    }
                  },
                  child: Text(context.text.commonClose),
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
  Widget build(BuildContext context) => Scaffold(
    body: Column(
      children: [
        SafeArea(
          bottom: false,
          child: BackTitle(context.text.commonWatchParty),
        ),
        Expanded(
          child: Center(
            child: Text(
              context.text.accountRoomGuardYourAccountChangedReopenTheRoom,
            ),
          ),
        ),
      ],
    ),
  );
}
