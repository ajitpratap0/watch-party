import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../api/api_client.dart';
import '../sync/protocol.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'block_list.dart';
import 'report_sheet.dart';

/// Ask before something others will notice. True only when confirmed.
Future<bool> confirmSafety(
  BuildContext context, {
  required String title,
  required String body,
  required String action,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.text.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

/// Report, block or remove one person. Used in a room, for a long-pressed
/// chat [message], and from Friends.
class PersonSheet extends StatefulWidget {
  const PersonSheet({
    super.key,
    required this.api,
    required this.blocks,
    required this.person,
    this.roomCode,
    this.message,
    this.canRemove,
  });
  final ApiClient api;
  final BlockList blocks;
  final Member person;
  final String? roomCode;
  final String? message;

  /// Whether this account may remove [person] from [roomCode] right now.
  final bool Function()? canRemove;

  @override
  State<PersonSheet> createState() => _PersonSheetState();
}

class _PersonSheetState extends State<PersonSheet> {
  bool _busy = false;
  bool _removed = false;
  String? _notice;
  Member get _person => widget.person;

  Future<void> _run(Future<void> Function() action, String done) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    String notice = done;
    try {
      await action();
    } catch (e) {
      notice = switch (e) {
        ApiException(status: 403) => appText.personOnlyTheHostCanRemove,
        ApiException(status: 404) => appText.commonThatAccountNoLongerExists,
        ApiException(status: 409) => appText.personYourBlockedListIsFull,
        ApiException(status: 410) => appText.personThisRoomHasEnded,
        _ => appText.personThatDidntWorkCheckYour,
      };
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _notice = notice;
    });
  }

  Future<void> _report(String? message) async {
    final sent = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => ReportSheet(
        api: widget.api,
        person: _person,
        roomCode: widget.roomCode,
        message: message,
      ),
    );
    if (mounted && sent == true) {
      setState(() => _notice = appText.personReportSentThankYou);
    }
  }

  Future<void> _block() async {
    final ok = await confirmSafety(
      context,
      title: appText.personBlockName(_person.name),
      body: appText.personYouWontSeeTheirMessages,
      action: appText.personBlock,
    );
    if (!ok || !mounted) return;
    await _run(
      () => widget.blocks.block(_person, roomCode: widget.roomCode),
      appText.personNameIsBlocked(_person.name),
    );
  }

  Future<void> _remove() async {
    final ok = await confirmSafety(
      context,
      title: appText.commonRemoveName(_person.name),
      body: appText.personTheyLeaveNowAndCant,
      action: appText.commonRemove,
    );
    if (!ok || !mounted) return;
    await _run(() async {
      await widget.api.removeFromRoom(widget.roomCode!, _person.id);
      _removed = true;
    }, appText.personNameWasRemoved(_person.name));
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.blocks,
      builder: (context, _) {
        final blocked = widget.blocks.contains(_person.id);
        Widget action(IconData icon, String label, VoidCallback onTap) =>
            ListRow(
              leading: IconTile(icon),
              title: label,
              onTap: _busy ? null : onTap,
            );
        return SheetBody(
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InitialsAvatar(name: _person.name, size: 46),
                const SizedBox(width: 14),
                Expanded(child: SheetHeader(_person.name)),
              ],
            ),
            const SizedBox(height: SyncRoom.gutterLg),
            if (_busy) const LinearProgressIndicator(minHeight: 2),
            if (_notice case final notice?)
              Semantics(
                liveRegion: true,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: SyncRoom.gutterMd),
                  child: Text(notice),
                ),
              ),
            GroupCard(
              indent: 70,
              children: [
                if (widget.message case final message?)
                  action(
                    Icons.flag_outlined,
                    context.text.personReportThisMessage,
                    () => _report(message),
                  ),
                action(
                  Icons.person_search_outlined,
                  context.text.commonReportName(_person.name),
                  () => _report(null),
                ),
                if (blocked)
                  action(
                    Icons.lock_open_rounded,
                    context.text.commonUnblockName(_person.name),
                    () => _run(
                      () => widget.blocks.unblock(_person.id),
                      context.text.personNameIsUnblocked(_person.name),
                    ),
                  )
                else
                  action(
                    Icons.block_rounded,
                    context.text.personBlockNameAction(_person.name),
                    _block,
                  ),
                if (!_removed && (widget.canRemove?.call() ?? false))
                  action(
                    Icons.person_remove_outlined,
                    context.text.personRemoveFromRoom,
                    _remove,
                  ),
              ],
            ),
          ],
        );
      },
    );
  }
}
