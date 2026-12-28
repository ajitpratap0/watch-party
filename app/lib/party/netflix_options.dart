import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../apps/companion.dart';
import '../prefs/app_prefs.dart';
import 'account_room_guard.dart';
import 'netflix_title_editor.dart';
import 'party_session.dart';

/// A successful handoff may still land on the wrong profile or episode.
Future<void> showNetflixOptions(
  BuildContext context,
  PartySession session, {
  required Future<bool> Function(Uri) openUrl,
  required Uri? store,
}) async {
  final initial = session.state;
  if (!session.ready ||
      CompanionApp.forMediaId(initial.mediaId)?.appId != 'netflix') {
    return;
  }
  final prefs = PrefsScope.of(context);
  final generation = prefs.accountGeneration;
  final label = initial.mediaTitle?.trim() ?? '';
  final title = netflixShowName(label);
  final search = Uri.https('www.netflix.com', '/search', {'q': title});
  bool busy = false;
  String? message;

  Widget buildOptions(
    BuildContext sheet,
    StateSetter update,
    bool Function() accountCurrent,
  ) {
    bool current() =>
        context.mounted &&
        accountCurrent() &&
        session.ready &&
        session.state.mediaId == initial.mediaId &&
        session.state.mediaTitle == initial.mediaTitle;
    bool active() =>
        sheet.mounted && ModalRoute.of(sheet)?.isCurrent == true && current();

    Future<void> perform({Uri? destination}) async {
      if (busy || !active()) return;
      update(() {
        busy = true;
        message = null;
      });
      bool success;
      try {
        if (destination == null) {
          await Clipboard.setData(ClipboardData(text: title));
          success = true;
        } else {
          success = await openUrl(destination);
        }
      } catch (_) {
        success = false;
      }
      busy = false;
      if (!sheet.mounted || !active()) return;
      if (destination != null && success) {
        Navigator.of(sheet).pop();
        return;
      }
      update(() {
        message = destination != null
            ? 'Couldn’t open the link. Try opening Netflix manually.'
            : success
            ? 'Title copied'
            : 'Couldn’t copy the title.';
      });
    }

    Widget action(String text, IconData icon, {Uri? destination}) => ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon),
      title: Text(text),
      onTap: busy ? null : () => perform(destination: destination),
    );

    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (current()) ...[
              Semantics(
                header: true,
                child: Text(
                  label.isEmpty ? 'Netflix' : label,
                  style: Theme.of(sheet).textTheme.titleLarge,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Choose your Netflix profile and check the episode before pressing play.',
              ),
              const SizedBox(height: 12),
              if (title.isNotEmpty) ...[
                action('Search by title', Icons.search, destination: search),
                action('Copy title', Icons.copy_rounded),
              ],
              if (store != null)
                action(
                  store.host == 'apps.apple.com'
                      ? 'Open App Store'
                      : 'Open Google Play',
                  Icons.open_in_new,
                  destination: store,
                ),
              if (message != null)
                Semantics(liveRegion: true, child: Text(message!)),
            ] else
              const Text('Return to the room to check the current title.'),
            TextButton(
              onPressed: () => Navigator.of(sheet).pop(),
              child: const Text('Close'),
            ),
          ],
        ),
      ),
    );
  }

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    sheetAnimationStyle: MediaQuery.disableAnimationsOf(context)
        ? AnimationStyle.noAnimation
        : null,
    builder: (_) => AccountRoomGuard(
      prefs: prefs,
      generation: generation,
      builder: (_, accountCurrent) => ListenableBuilder(
        listenable: session,
        builder: (_, _) => StatefulBuilder(
          builder: (sheet, update) =>
              buildOptions(sheet, update, accountCurrent),
        ),
      ),
    ),
  );
}
