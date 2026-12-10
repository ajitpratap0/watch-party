import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../party/room_flow.dart';
import '../prefs/app_prefs.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';

/// Figma "Friends & Crew Activity". There is no friends list on the server
/// yet, so "Watching live now" shows your recent rooms, and inviting means
/// sharing a room code.
class FriendsScreen extends StatelessWidget {
  const FriendsScreen({super.key, required this.api, required this.userName});
  final ApiClient api;
  final String userName;

  static String inviteText(String from) =>
      '${from.trim().isEmpty ? 'I' : from.trim()} '
      'want${from.trim().isEmpty ? '' : 's'} to watch with you on SyncRoom. '
      'Get the app, tap Jump in, and enter the room code I send you.';

  @override
  Widget build(BuildContext context) {
    final prefs = PrefsScope.of(context);
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final rooms = prefs.recentRooms;
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        SyncRoom.pageMargin,
        SyncRoom.gutterLg,
        SyncRoom.pageMargin,
        120,
      ),
      children: [
        const SectionHeader('Your crew', large: true),
        const SizedBox(height: SyncRoom.gutterSm),
        SectionHeader(
          'Rooms you’ve watched in',
          trailing: MonoLabel('${rooms.length} ROOMS'),
        ),
        if (rooms.isEmpty)
          GlassCard(
            padding: const EdgeInsets.all(SyncRoom.gutterLg),
            child: Text(
              'Rooms you start or join show up here, so you can hop back '
              'in with one tap.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: s.onSurfaceVariant,
              ),
            ),
          ),
        for (final r in rooms)
          Padding(
            padding: const EdgeInsets.only(bottom: SyncRoom.gutterSm),
            child: GlassCard(
              child: Row(
                children: [
                  InitialsAvatar(name: r.title, size: 48, ring: s.secondary),
                  const SizedBox(width: SyncRoom.gutterMd),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          r.title,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium,
                        ),
                        Text(
                          'Room ${r.code}',
                          style: SyncRoom.monoSmall(s.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 40),
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                    ),
                    onPressed: () async {
                      final messenger = ScaffoldMessenger.of(context);
                      final error = await RoomFlow.join(context, api, r.code);
                      if (error != null) {
                        messenger.showSnackBar(SnackBar(content: Text(error)));
                      }
                    },
                    child: const Text('Join'),
                  ),
                ],
              ),
            ),
          ),
        const SizedBox(height: SyncRoom.section),
        const SectionHeader('Friends', trailing: MonoLabel('SOON')),
        GlassCard(
          padding: const EdgeInsets.all(SyncRoom.gutterLg),
          child: Text(
            'Friend lists and live activity are on the way. Until then, '
            'start a room and send your crew the code.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: s.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(height: SyncRoom.gutterSm),
        GlassCard(
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Add family & friends',
                      style: theme.textTheme.titleMedium,
                    ),
                    Text(
                      'Share your SyncRoom invite',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: s.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              GlassPillButton(
                dense: true,
                icon: Icons.content_copy,
                label: 'Copy invite',
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: inviteText(userName)));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Invite copied')),
                  );
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}
