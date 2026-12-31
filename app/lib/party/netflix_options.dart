import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../apps/companion.dart';
import '../prefs/app_prefs.dart';
import '../ui/glass.dart';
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
            ? context.text.netflixOptionsCouldntOpenTheLinkTry
            : success
            ? context.text.netflixOptionsTitleCopied
            : context.text.netflixOptionsCouldntCopyTheTitle;
      });
    }

    Widget action(String text, IconData icon, {Uri? destination}) => ListRow(
      padding: const EdgeInsets.symmetric(vertical: 8),
      leading: IconTile(icon),
      title: text,
      trailing: Icon(
        destination == null ? null : Icons.chevron_right_rounded,
        color: Theme.of(sheet).colorScheme.onSurfaceVariant,
      ),
      onTap: busy ? null : () => perform(destination: destination),
    );

    return SheetBody(
      children: [
        if (current()) ...[
          SheetHeader(
            label.isEmpty ? 'Netflix' : label,
            note: context.text.netflixOptionsChooseYourNetflixProfileAnd,
          ),
          const SizedBox(height: 10),
          if (title.isNotEmpty) ...[
            action(
              context.text.netflixOptionsSearchByTitle,
              Icons.search_rounded,
              destination: search,
            ),
            action(
              context.text.netflixOptionsCopyTitle,
              Icons.content_copy_rounded,
            ),
          ],
          if (store != null)
            action(
              store.host == 'apps.apple.com'
                  ? context.text.netflixOptionsOpenAppStore
                  : context.text.netflixOptionsOpenGooglePlay,
              Icons.shop_outlined,
              destination: store,
            ),
          if (message != null)
            Semantics(liveRegion: true, child: HelperText(message!)),
        ] else
          SheetHeader(
            'Netflix',
            note: context.text.netflixOptionsReturnToTheRoomTo,
          ),
      ],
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
