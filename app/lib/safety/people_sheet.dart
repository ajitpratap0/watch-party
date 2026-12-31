import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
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
  static const _rowPadding = EdgeInsets.symmetric(vertical: 8);
  bool _busy = false;
  String? _error;

  Future<void> _end() async {
    if (_busy) return;
    final ok = await confirmSafety(
      context,
      title: appText.peopleEndThisRoom,
      body: appText.peopleEveryoneLeavesNowAndThe,
      action: appText.peopleEndRoom,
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
      error = appText.peopleCouldntEndTheRoomCheck;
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
    return ListenableBuilder(
      listenable: Listenable.merge([session, widget.blocks]),
      builder: (context, _) {
        final me = session.me?.id;
        return SheetBody(
          children: [
            SheetHeader(
              context.text.commonPeopleAndSafety,
              note: context.text.peopleTapSomeoneToReportBlock,
            ),
            const SizedBox(height: SyncRoom.gutterSm),
            for (final m in session.members)
              ListRow(
                padding: _rowPadding,
                leading: InitialsAvatar(name: m.name, size: 46),
                title: m.id == me ? context.text.commonNameYou(m.name) : m.name,
                subtitle: switch ([
                  if (m.id == session.creatorId)
                    context.text.peopleCreatedThisRoom,
                  if (m.id == session.hostId) context.text.peopleHasTheRemote,
                  if (widget.blocks.contains(m.id)) context.text.peopleBlocked,
                ]) {
                  [] => null,
                  final labels => labels.join(' · '),
                },
                trailing: m.id == me
                    ? null
                    : Icon(
                        Icons.chevron_right_rounded,
                        color: s.onSurfaceVariant,
                      ),
                onTap: m.id == me ? null : () => widget.onPerson(m),
              ),
            if (me != null && me == session.creatorId) ...[
              const SizedBox(height: SyncRoom.gutterMd),
              DangerButton(
                label: context.text.peopleEndRoomForEveryone,
                icon: Icons.meeting_room_outlined,
                onPressed: _busy ? null : _end,
              ),
            ],
            if (_busy) const LinearProgressIndicator(minHeight: 2),
            if (_error case final error?)
              Semantics(
                liveRegion: true,
                child: HelperText(error, color: s.error),
              ),
          ],
        );
      },
    );
  }
}
