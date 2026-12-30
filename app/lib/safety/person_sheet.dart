import 'package:material_ui/material_ui.dart';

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
            child: const Text('Cancel'),
          ),
          TextButton(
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
        ApiException(status: 403) => 'Only the host can remove people.',
        ApiException(status: 404) => 'That account no longer exists.',
        ApiException(status: 409) =>
          'Your blocked list is full. Unblock someone first.',
        ApiException(status: 410) => 'This room has ended.',
        _ => 'That didn’t work. Check your connection and try again.',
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
      setState(() => _notice = 'Report sent. Thank you.');
    }
  }

  Future<void> _block() async {
    final ok = await confirmSafety(
      context,
      title: 'Block ${_person.name}?',
      body:
          'You won’t see their messages or reactions, or hear them. You’ll stop '
          'being friends, and they can’t join rooms you create. They aren’t '
          'told. In someone else’s room they can still see and hear you.',
      action: 'Block',
    );
    if (!ok || !mounted) return;
    await _run(
      () => widget.blocks.block(_person, roomCode: widget.roomCode),
      '${_person.name} is blocked.',
    );
  }

  Future<void> _remove() async {
    final ok = await confirmSafety(
      context,
      title: 'Remove ${_person.name}?',
      body: 'They leave now and can’t rejoin this room with this account.',
      action: 'Remove',
    );
    if (!ok || !mounted) return;
    await _run(
      () => widget.api.removeFromRoom(widget.roomCode!, _person.id),
      '${_person.name} was removed.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      top: false,
      child: ListenableBuilder(
        listenable: widget.blocks,
        builder: (context, _) {
          final blocked = widget.blocks.contains(_person.id);
          Widget action(IconData icon, String label, VoidCallback onTap) =>
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: SyncRoom.gutterXl,
                ),
                enabled: !_busy,
                leading: Icon(icon),
                title: Text(label),
                onTap: onTap,
              );
          return ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: SyncRoom.gutterMd),
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: SyncRoom.gutterXl,
                ),
                child: Row(
                  children: [
                    InitialsAvatar(name: _person.name),
                    const SizedBox(width: SyncRoom.gutterMd),
                    Expanded(
                      child: Text(
                        _person.name,
                        style: theme.textTheme.titleLarge,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: SyncRoom.gutterSm),
              if (_busy) const LinearProgressIndicator(minHeight: 2),
              if (_notice case final notice?)
                Semantics(
                  liveRegion: true,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: SyncRoom.gutterXl,
                      vertical: SyncRoom.gutterSm,
                    ),
                    child: Text(notice),
                  ),
                ),
              if (widget.message case final message?)
                action(
                  Icons.flag_outlined,
                  'Report this message',
                  () => _report(message),
                ),
              action(
                Icons.person_search_outlined,
                'Report ${_person.name}',
                () => _report(null),
              ),
              if (blocked)
                action(
                  Icons.lock_open_rounded,
                  'Unblock ${_person.name}',
                  () => _run(
                    () => widget.blocks.unblock(_person.id),
                    '${_person.name} is unblocked.',
                  ),
                )
              else
                action(Icons.block_rounded, 'Block ${_person.name}', _block),
              if (widget.canRemove?.call() ?? false)
                action(
                  Icons.person_remove_outlined,
                  'Remove from room',
                  _remove,
                ),
            ],
          );
        },
      ),
    );
  }
}
