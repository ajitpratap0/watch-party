import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../party/account_room_guard.dart';
import '../party/room_flow.dart';
import '../prefs/app_prefs.dart';
import '../safety/block_list.dart';
import '../safety/person_sheet.dart';
import '../sync/protocol.dart' show Member;
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'friend_models.dart';
import 'friends_repository.dart';

/// Home and Friends edit the same account-scoped shortcuts. Reuse the
/// confirmation so removing a shortcut always has the same meaning.
void showRoomHistory(BuildContext context) {
  final prefs = PrefsScope.of(context);
  final generation = prefs.accountGeneration;
  showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (context) => SafeArea(
      top: false,
      child: ListenableBuilder(
        listenable: prefs,
        builder: (context, _) {
          final rooms = generation == prefs.accountGeneration
              ? prefs.recentRooms
              : const <RecentRoom>[];
          return ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            children: [
              const SectionHeader('Recent rooms'),
              if (rooms.isEmpty) const Text('No recent rooms on this phone.'),
              for (final room in rooms)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(prefs.recentRoomLabel(room)),
                  trailing: IconButton(
                    tooltip: 'Forget ${prefs.recentRoomLabel(room)}',
                    onPressed: () =>
                        _forgetShortcut(context, prefs, room, generation),
                    icon: const Icon(Icons.bookmark_remove_outlined),
                  ),
                ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Done'),
              ),
            ],
          );
        },
      ),
    ),
  );
}

Future<void> _forgetShortcut(
  BuildContext context,
  AppPrefs prefs,
  RecentRoom room,
  int generation,
) async {
  if (prefs.accountGeneration != generation) return;
  final label = prefs.recentRoomLabel(room);
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AccountRoomGuard(
      prefs: prefs,
      generation: generation,
      builder: (context, current) {
        void finish(bool forget) {
          if (current() && ModalRoute.of(context)?.isCurrent == true) {
            Navigator.pop(context, forget);
          }
        }

        return AlertDialog(
          scrollable: true,
          title: Text('Forget $label?'),
          content: const Text(
            'Remove this shortcut from Home and Friends on this phone. '
            'The room stays available to people with its code. '
            'Joining it again adds it back.',
          ),
          actions: [
            TextButton(
              onPressed: () => finish(false),
              child: const Text('Keep'),
            ),
            TextButton(
              onPressed: () => finish(true),
              child: const Text('Forget'),
            ),
          ],
        );
      },
    ),
  );
  if (!context.mounted || prefs.accountGeneration != generation || ok != true) {
    return;
  }
  await prefs.forgetRoom(room.code);
}

/// Friends & crew activity: your friend code, requests, friends with
/// what they're watching right now, and rooms you've been in.
class FriendsScreen extends StatefulWidget {
  const FriendsScreen({
    super.key,
    required this.api,
    required this.userName,
    this.repository,
    this.active = true,
    this.selectionIsCurrent,
  });
  final ApiClient api;
  final String userName;

  /// Whether Friends is the selected tab. Leaving cancels pending joins.
  final bool active;
  final bool Function()? selectionIsCurrent;

  /// Tests pass their own; otherwise the screen makes one.
  final FriendsRepository? repository;

  /// How often the list refreshes while it is on screen.
  static const pollEvery = Duration(seconds: 30);

  static String inviteText(String from, {String? code}) =>
      '${from.trim().isEmpty ? 'I' : from.trim()} '
      'want${from.trim().isEmpty ? '' : 's'} to watch with you on SyncRoom. '
      '${code == null ? 'Tap Join with code and enter the room code I send you.' : 'In SyncRoom, open Friends → Add friend and enter my friend code: $code'}';

  @override
  State<FriendsScreen> createState() => _FriendsScreenState();
}

class _FriendsScreenState extends State<FriendsScreen>
    with WidgetsBindingObserver {
  late final FriendsRepository _repo =
      widget.repository ?? FriendsRepository(widget.api);
  Timer? _poll;
  bool _visible = false;
  bool _foreground = true;
  int _joinRequest = 0;
  String? _joining;
  String? _joiningFriendId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.of(context)?.isCurrent == false) {
      _joinRequest++;
      _joining = null;
      _joiningFriendId = null;
    }
    // Hidden behind another tab (IndexedStack) or a pushed route: stop polling.
    _setVisible(Visibility.of(context) && TickerMode.valuesOf(context).enabled);
  }

  @override
  void didUpdateWidget(FriendsScreen old) {
    super.didUpdateWidget(old);
    if (old.api != widget.api || (old.active && !widget.active)) {
      _joinRequest++;
      _joining = null;
      _joiningFriendId = null;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _sync();
  }

  void _setVisible(bool v) {
    if (v == _visible) return;
    _visible = v;
    _sync();
  }

  void _sync() {
    final on = _visible && _foreground;
    if (on && _poll == null) {
      // Coming back: refresh if the data is older than the poll interval.
      _repo.refresh();
      _poll = Timer.periodic(FriendsScreen.pollEvery, (_) => _repo.refresh());
    } else if (!on) {
      _poll?.cancel();
      _poll = null;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    if (widget.repository == null) _repo.dispose();
    super.dispose();
  }

  void _toast(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _join(String code, int generation, {String? friendId}) async {
    if (!mounted || PrefsScope.of(context).accountGeneration != generation) {
      return;
    }
    final route = ModalRoute.of(context);
    final selectionIsCurrent = widget.selectionIsCurrent;
    if (!widget.active ||
        selectionIsCurrent?.call() == false ||
        route?.isCurrent == false ||
        _joining == code) {
      return;
    }
    final request = ++_joinRequest;
    setState(() {
      _joining = code;
      _joiningFriendId = friendId;
    });
    bool isCurrent() =>
        mounted &&
        widget.active &&
        selectionIsCurrent?.call() != false &&
        request == _joinRequest &&
        route?.isCurrent != false;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final error = await RoomFlow.join(
        context,
        widget.api,
        code,
        isCurrent: isCurrent,
      );
      if (isCurrent() && messenger.mounted && error != null) {
        messenger.showSnackBar(SnackBar(content: Text(error)));
      }
    } finally {
      if (mounted && request == _joinRequest) {
        setState(() {
          _joining = null;
          _joiningFriendId = null;
        });
      }
    }
  }

  Future<void> _addFriend() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _AddFriendSheet(
      repo: _repo,
      onDone: (msg) {
        if (mounted) _toast(msg);
      },
    ),
  );

  Future<void> _run(Future<String?> action) async {
    final error = await action;
    if (error != null && mounted) _toast(error);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _repo,
    builder: (context, _) => RefreshIndicator(
      onRefresh: () => _repo.refresh(force: true),
      child: _list(context),
    ),
  );

  Widget _list(BuildContext context) {
    final prefs = PrefsScope.of(context);
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final rooms = prefs.recentRooms;
    final generation = prefs.accountGeneration;
    final data = _repo.data;
    final watching = data?.watching ?? const <Friend>[];
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(
        SyncRoom.pageMargin,
        SyncRoom.gutterLg,
        SyncRoom.pageMargin,
        SyncRoom.gutterXl,
      ),
      children: [
        const SectionHeader('Your crew', large: true),
        const SizedBox(height: SyncRoom.gutterSm),
        if (data != null)
          _CodeCard(code: data.code, onAdd: _addFriend)
        else
          Align(
            alignment: Alignment.centerLeft,
            child: _FriendPillButton(
              icon: Icons.person_add_alt,
              label: 'Add friend',
              onPressed: _addFriend,
            ),
          ),
        if (_repo.error != null) ...[
          const SizedBox(height: SyncRoom.gutterSm),
          GlassCard(
            child: Row(
              children: [
                Icon(Icons.cloud_off, color: s.error, size: 20),
                const SizedBox(width: SyncRoom.gutterMd),
                Expanded(
                  child: Text(
                    _repo.error!,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: s.onSurfaceVariant,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => _repo.refresh(force: true),
                  child: const Text('Retry'),
                ),
              ],
            ),
          ),
        ],
        if (data != null && data.incoming.isNotEmpty) ...[
          const SizedBox(height: SyncRoom.section),
          SectionHeader(
            'Friend requests',
            trailing: MonoLabel('${data.incoming.length} NEW'),
          ),
          for (final r in data.incoming)
            _PersonRow(
              name: r.name,
              subtitle: 'Sent a friend request',
              actions: [
                Semantics(
                  container: true,
                  button: true,
                  label: 'Block or report ${r.name}',
                  child: GlassIconButton(
                    size: 48,
                    icon: Icons.shield_outlined,
                    tooltip: 'Block or report',
                    onPressed: () => _safety(r.id, r.name),
                  ),
                ),
                _FriendPillButton(
                  label: 'Decline',
                  semanticsLabel: 'Decline friend request from ${r.name}',
                  onPressed: () => _run(_repo.remove(r.id)),
                ),
                _SmallFilled(
                  label: 'Accept',
                  semanticsLabel: 'Accept friend request from ${r.name}',
                  onPressed: () => _run(_repo.accept(r.id)),
                ),
              ],
            ),
        ],
        if (data != null || _repo.error == null) ...[
          const SizedBox(height: SyncRoom.section),
          SectionHeader(
            'Friends',
            trailing: data == null
                ? null
                : MonoLabel(
                    watching.isEmpty
                        ? '${data.friends.length} FRIENDS'
                        : '${watching.length} LIVE',
                  ),
          ),
        ],
        if (data == null && _repo.error == null)
          const Padding(
            padding: EdgeInsets.all(SyncRoom.gutterLg),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (data != null && data.friends.isEmpty)
          GlassCard(
            padding: const EdgeInsets.all(SyncRoom.gutterLg),
            child: Text(
              'No friends yet. Share your code, or add a friend with '
              'theirs, to see what they’re watching and jump in.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: s.onSurfaceVariant,
              ),
            ),
          ),
        for (final f in data?.friends ?? const <Friend>[])
          _FriendRow(
            friend: f,
            joining: switch (f.presence) {
              Watching(:final partyId) => _joining == partyId,
              Offline() => false,
            },
            announceBusy: _joiningFriendId == f.id,
            onJoin: switch (f.presence) {
              Watching(:final partyId) => () => _join(
                partyId,
                generation,
                friendId: f.id,
              ),
              Offline() => null,
            },
            onRemove: () => _confirmRemove(f),
          ),
        if (data != null && data.outgoing.isNotEmpty) ...[
          const SizedBox(height: SyncRoom.section),
          SectionHeader(
            'Sent requests',
            trailing: MonoLabel('${data.outgoing.length} WAITING'),
          ),
          for (final r in data.outgoing)
            _PersonRow(
              name: r.name,
              subtitle: 'Request sent',
              actions: [
                _FriendPillButton(
                  label: 'Cancel',
                  semanticsLabel: 'Cancel friend request to ${r.name}',
                  onPressed: () => _run(_repo.remove(r.id)),
                ),
              ],
            ),
        ],
        const SizedBox(height: SyncRoom.section),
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
          _PersonRow(
            name: prefs.recentRoomLabel(r),
            subtitle: 'Room ${r.code}',
            mono: true,
            ring: s.secondary,
            actions: [
              _SmallFilled(
                label: 'Join',
                semanticsLabel: 'Join ${prefs.recentRoomLabel(r)}',
                busy: _joining == r.code,
                busyLabel: 'Joining ${prefs.recentRoomLabel(r)}',
                announceBusy: _joiningFriendId == null,
                onPressed: () => _join(r.code, generation),
              ),
              Semantics(
                container: true,
                label: 'Forget ${prefs.recentRoomLabel(r)}',
                button: true,
                child: GlassIconButton(
                  size: 48,
                  icon: Icons.bookmark_remove_outlined,
                  tooltip: 'Forget ${prefs.recentRoomLabel(r)}',
                  onPressed: () => _confirmForget(r, generation),
                ),
              ),
            ],
          ),
        if (data != null) ...[
          const SizedBox(height: SyncRoom.section),
          GlassCard(
            padding: const EdgeInsets.all(SyncRoom.gutterLg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Invite a friend', style: theme.textTheme.titleLarge),
                const SizedBox(height: 6),
                const Text(
                  'They can enter your friend code in Friends → Add friend. Room invitations are separate.',
                ),
                const SizedBox(height: 12),
                _FriendPillButton(
                  icon: Icons.content_copy,
                  label: 'Copy friend invite',
                  onPressed: () {
                    Clipboard.setData(
                      ClipboardData(
                        text: FriendsScreen.inviteText(
                          widget.userName,
                          code: data.code,
                        ),
                      ),
                    );
                    _toast('Friend invite copied');
                  },
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _confirmForget(RecentRoom room, int generation) async {
    final prefs = PrefsScope.of(context);
    if (prefs.accountGeneration != generation) return;
    // Opening the confirmation also cancels any pending room selection.
    setState(() {
      _joinRequest++;
      _joining = null;
      _joiningFriendId = null;
    });
    await _forgetShortcut(context, prefs, room, generation);
  }

  Future<void> _safety(String id, String name) async {
    final prefs = PrefsScope.of(context);
    final generation = prefs.accountGeneration;
    final blocks = BlockList(widget.api);
    var changed = false;
    blocks.addListener(() => changed = true);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => AccountRoomGuard(
        prefs: prefs,
        generation: generation,
        builder: (_, _) => PersonSheet(
          api: widget.api,
          blocks: blocks,
          person: Member(id: id, name: name),
        ),
      ),
    );
    blocks.dispose();
    if (changed && mounted) await _repo.refresh(force: true);
  }

  Future<void> _confirmRemove(Friend f) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text('Remove ${f.name}?'),
        content: const Text(
          'You’ll stop seeing each other’s rooms. You can add them again '
          'with their code.',
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(context, false);
              unawaited(_safety(f.id, f.name));
            },
            child: const Text('Block or report'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok == true) await _run(_repo.remove(f.id));
  }
}

/// "Watching Friday Movie Night · 12m" or "Last seen 3h ago".
String presenceLabel(FriendPresence p, {DateTime? now}) {
  final at = now ?? DateTime.now();
  return switch (p) {
    Watching(:final partyTitle) => 'Watching $partyTitle',
    Offline(lastSeenAt: null) => 'Not watching',
    Offline(:final lastSeenAt?) =>
      'Last seen ${_ago(at.difference(lastSeenAt))}',
  };
}

String _ago(Duration d) {
  if (d.inMinutes < 1) return 'just now';
  if (d.inHours < 1) return '${d.inMinutes}m ago';
  if (d.inDays < 1) return '${d.inHours}h ago';
  if (d.inDays < 30) return '${d.inDays}d ago';
  return 'a while ago';
}

class _CodeCard extends StatelessWidget {
  const _CodeCard({required this.code, required this.onAdd});
  final String code;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final stacked = _stackActions(context);
    return GlassCard(
      child: Flex(
        direction: stacked ? Axis.vertical : Axis.horizontal,
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            fit: stacked ? FlexFit.loose : FlexFit.tight,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'YOUR FRIEND CODE',
                  style: SyncRoom.monoSmall(s.onSurfaceVariant),
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        code,
                        textScaler: MediaQuery.textScalerOf(context)
                            .clamp(maxScaleFactor: 1.3),
                        style: SyncRoom.monoSmall(s.onSurface)
                            .copyWith(fontSize: 20, letterSpacing: 3),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Copy code',
                      visualDensity: VisualDensity.standard,
                      constraints: const BoxConstraints(
                        minWidth: 48,
                        minHeight: 48,
                      ),
                      icon: const Icon(Icons.content_copy, size: 18),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: code));
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Friend code copied')),
                        );
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
          _FriendPillButton(
            icon: Icons.person_add_alt,
            label: 'Add friend',
            onPressed: onAdd,
          ),
        ],
      ),
    );
  }
}

class _FriendRow extends StatelessWidget {
  const _FriendRow({
    required this.friend,
    this.onJoin,
    this.onRemove,
    this.joining = false,
    this.announceBusy = false,
  });
  final Friend friend;
  final VoidCallback? onJoin;
  final VoidCallback? onRemove;
  final bool joining;
  final bool announceBusy;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final live = friend.watching;
    return _PersonRow(
      name: friend.name,
      subtitle: presenceLabel(friend.presence),
      ring: live ? s.secondary : null,
      live: live,
      onLongPress: onRemove,
      actions: [
        if (onJoin != null)
          _SmallFilled(
            label: 'Join',
            semanticsLabel: switch (friend.presence) {
              Watching(:final partyTitle) =>
                'Join ${friend.name} in $partyTitle',
              Offline() => null,
            },
            onPressed: onJoin!,
            busy: joining,
            busyLabel: switch (friend.presence) {
              Watching(:final partyTitle) => 'Joining $partyTitle',
              Offline() => 'Joining room',
            },
            announceBusy: announceBusy,
          ),
        if (onRemove != null)
          Semantics(
            container: true,
            button: true,
            label: 'Remove ${friend.name} from friends',
            child: GlassIconButton(
              size: 48,
              icon: Icons.person_remove_outlined,
              tooltip: 'Remove friend',
              onPressed: onRemove,
            ),
          ),
      ],
    );
  }
}

class _PersonRow extends StatelessWidget {
  const _PersonRow({
    required this.name,
    required this.subtitle,
    this.actions = const [],
    this.ring,
    this.live = false,
    this.mono = false,
    this.onLongPress,
  });
  final String name;
  final String subtitle;
  final List<Widget> actions;
  final Color? ring;
  final bool live;
  final bool mono;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final stacked =
        _stackActions(context) ||
        (actions.length > 1 &&
            MediaQuery.sizeOf(context).width < (live ? 370 : 460));
    final identity = Row(
      children: [
        InitialsAvatar(
          name: name,
          size: 48,
          ring: ring,
          badge: live
              ? Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    color: s.secondary,
                    shape: BoxShape.circle,
                    border: Border.all(color: s.surface, width: 2),
                  ),
                )
              : null,
        ),
        const SizedBox(width: SyncRoom.gutterMd, height: SyncRoom.gutterMd),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(name, style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(
                subtitle,
                maxLines: stacked || live ? null : 2,
                overflow: stacked || live ? null : TextOverflow.ellipsis,
                style: mono
                    ? SyncRoom.monoSmall(s.onSurfaceVariant)
                    : theme.textTheme.bodySmall?.copyWith(
                        color: live ? s.secondary : s.onSurfaceVariant,
                      ),
              ),
            ],
          ),
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: SyncRoom.gutterSm),
      child: GestureDetector(
        onLongPress: onLongPress,
        child: GlassCard(
          padding: const EdgeInsets.all(14),
          child: stacked
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    identity,
                    const SizedBox(height: 12),
                    Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 10,
                      runSpacing: 10,
                      children: actions,
                    ),
                  ],
                )
              : Row(
                  children: [
                    Expanded(child: identity),
                    const SizedBox(width: 8),
                    for (final (index, action) in actions.indexed) ...[
                      if (index > 0) const SizedBox(width: 8),
                      action,
                    ],
                  ],
                ),
        ),
      ),
    );
  }
}

bool _stackActions(BuildContext context) =>
    MediaQuery.sizeOf(context).width <
    24 * MediaQuery.textScalerOf(context).scale(14);

class _FriendPillButton extends StatelessWidget {
  const _FriendPillButton({
    required this.label,
    required this.onPressed,
    this.icon,
    this.semanticsLabel,
  });
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final String? semanticsLabel;
  @override
  Widget build(BuildContext context) {
    final button = ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      child: GlassPillButton(
        label: label,
        icon: icon,
        dense: true,
        onPressed: onPressed,
      ),
    );
    if (semanticsLabel == null) return button;
    return Semantics(
      container: true,
      button: true,
      label: semanticsLabel,
      onTap: onPressed,
      excludeSemantics: true,
      child: button,
    );
  }
}

class _SmallFilled extends StatelessWidget {
  const _SmallFilled({
    required this.label,
    required this.onPressed,
    this.semanticsLabel,
    this.busy = false,
    this.busyLabel,
    this.announceBusy = true,
  });
  final String label;
  final VoidCallback onPressed;
  final String? semanticsLabel;
  final bool busy;
  final String? busyLabel;
  final bool announceBusy;

  @override
  Widget build(BuildContext context) {
    final button = FilledButton(
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 48),
        visualDensity: VisualDensity.standard,
        padding: const EdgeInsets.symmetric(horizontal: 18),
      ),
      onPressed: busy ? null : onPressed,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // Keep the label's layout while the spinner replaces its picture.
          Opacity(
            opacity: busy ? 0 : 1,
            child: Text(label, semanticsLabel: semanticsLabel),
          ),
          if (busy)
            const Positioned.fill(
              child: Center(
                child: SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            ),
        ],
      ),
    );
    return busy
        ? Semantics(
            container: true,
            button: true,
            enabled: false,
            liveRegion: announceBusy,
            label: busyLabel,
            excludeSemantics: true,
            child: button,
          )
        : button;
  }
}

class _AddFriendSheet extends StatefulWidget {
  const _AddFriendSheet({required this.repo, required this.onDone});
  final FriendsRepository repo;
  final ValueChanged<String> onDone;

  @override
  State<_AddFriendSheet> createState() => _AddFriendSheetState();
}

class _AddFriendSheetState extends State<_AddFriendSheet> {
  final _code = TextEditingController();
  int _edit = 0;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final navigator = Navigator.of(context);
    final sheet = ModalRoute.of(context);
    final submittedEdit = _edit;
    final r = await widget.repo.add(_code.text);
    if (!mounted) return;
    if (!r.ok) {
      setState(() {
        _busy = false;
        if (_edit == submittedEdit) _error = r.message;
      });
      return;
    }
    // A late success belongs to this sheet, even if an invite has since
    // pushed a different screen above it. Leave that screen in place.
    if (sheet == null || !sheet.isActive) return;
    if (!sheet.isCurrent) {
      navigator.removeRoute(sheet);
      return;
    }
    navigator.pop();
    widget.onDone(r.message);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final mine = widget.repo.data?.code;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        SyncRoom.gutterXl,
        0,
        SyncRoom.gutterXl,
        SyncRoom.gutterXl + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SingleChildScrollView(
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Add a friend', style: theme.textTheme.titleLarge),
              const SizedBox(height: SyncRoom.gutterSm),
              Text(
                mine == null
                    ? 'Enter the 7-character friend code they shared with you.'
                    : 'Enter the 7-character friend code they shared with you. '
                          'Yours is $mine.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: s.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: SyncRoom.gutterLg),
              GlassField(
                controller: _code,
                label: 'Friend code',
                hint: '',
                onChanged: (_) {
                  _edit++;
                  if (_error != null) setState(() => _error = null);
                },
                icon: Icons.person_add_alt,
                textCapitalization: TextCapitalization.characters,
                textInputAction: TextInputAction.go,
                onSubmitted: (_) => _go(),
                style: SyncRoom.monoSmall(s.onSurface)
                    .copyWith(fontSize: 16, letterSpacing: 2),
              ),
              if (_error != null)
                Semantics(
                  liveRegion: true,
                  child: HelperText(_error!, color: s.error),
                ),
              const SizedBox(height: SyncRoom.gutterLg),
              PrimaryPill(
                label: 'Send request',
                icon: Icons.send,
                busy: _busy,
                onPressed: _go,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
