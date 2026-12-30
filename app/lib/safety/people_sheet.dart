import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../party/party_session.dart';
import '../sync/protocol.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'block_list.dart';
import 'person_sheet.dart';

/// Everyone in the room, what you can do about each of them, and ending the
/// room for the person who created it.
class PeopleSheet extends StatefulWidget {
  const PeopleSheet({
    super.key,
    required this.api,
    required this.session,
    required this.blocks,
    required this.onPerson,
  });
  final ApiClient api;
  final PartySession session;
  final BlockList blocks;
  final ValueChanged<Member> onPerson;

  @override
  State<PeopleSheet> createState() => _PeopleSheetState();
}

class _PeopleSheetState extends State<PeopleSheet> {
  bool _busy = false;
  String? _error;

  Future<void> _end() async {
    if (_busy) return;
    final ok = await confirmSafety(
      context,
      title: 'End this room?',
      body:
          'Everyone leaves now, and the code and invite link stop working. '
          'You can’t reopen it.',
      action: 'End room',
    );
    if (!ok || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    String? error;
    try {
      await widget.api.endRoom(widget.session.code);
    } catch (_) {
      error = 'Couldn’t end the room. Check your connection and try again.';
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
    });
    if (error == null && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final session = widget.session;
    return SafeArea(
      top: false,
      child: ListenableBuilder(
        listenable: Listenable.merge([session, widget.blocks]),
        builder: (context, _) {
          final me = session.me?.id;
          return ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: SyncRoom.gutterMd),
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: SyncRoom.gutterXl,
                ),
                child: Semantics(
                  header: true,
                  child: Text(
                    'People and safety',
                    style: theme.textTheme.titleLarge,
                  ),
                ),
              ),
              const SizedBox(height: SyncRoom.gutterSm),
              for (final m in session.members)
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: SyncRoom.gutterXl,
                  ),
                  leading: InitialsAvatar(
                    name: m.name,
                    ring: m.id == session.hostId ? SyncRoom.mint : null,
                  ),
                  title: Text(m.id == me ? '${m.name} (you)' : m.name),
                  subtitle: switch ([
                    if (m.id == session.creatorId) 'Created this room',
                    if (m.id == session.hostId) 'Has the remote',
                    if (widget.blocks.contains(m.id)) 'Blocked',
                  ]) {
                    [] => null,
                    final labels => Text(labels.join(' • ')),
                  },
                  trailing: m.id == me ? null : const Icon(Icons.more_vert),
                  onTap: m.id == me ? null : () => widget.onPerson(m),
                ),
              if (me != null && me == session.creatorId) ...[
                const Divider(),
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: SyncRoom.gutterXl,
                  ),
                  enabled: !_busy,
                  leading: Icon(Icons.meeting_room_outlined, color: s.error),
                  title: Text(
                    'End room for everyone',
                    style: TextStyle(color: s.error),
                  ),
                  onTap: _end,
                ),
              ],
              if (_busy) const LinearProgressIndicator(minHeight: 2),
              if (_error case final error?)
                Semantics(
                  liveRegion: true,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: SyncRoom.gutterXl,
                    ),
                    child: HelperText(error, color: s.error),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
