import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../api/api_client.dart';
import '../party/account_room_guard.dart';
import '../party/room_flow.dart';
import '../prefs/app_prefs.dart';
import '../safety/block_list.dart';
import '../safety/person_sheet.dart';
import '../sync/protocol.dart' show Member;
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import '../ui/kernel.dart';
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
              SheetHeader(
                context.text.commonRecentRooms,
                note: context.text.friendsForgettingARoomOnlyRemoves,
              ),
              const SizedBox(height: SyncRoom.gutterSm),
              if (rooms.isEmpty) Text(context.text.friendsNoRecentRoomsOnThis),
              for (final room in rooms)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    prefs.recentRoomLabel(room),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  trailing: IconButton(
                    tooltip: context.text.friendsForgetRoom(
                      prefs.recentRoomLabel(room),
                    ),
                    onPressed: () =>
                        _forgetShortcut(context, prefs, room, generation),
                    icon: const Icon(Icons.delete_outline_rounded),
                  ),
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
          title: Text(context.text.friendsForgetRoomQuestion(label)),
          content: Text(context.text.friendsRemoveThisShortcutFromHome),
          actions: [
            TextButton(
              onPressed: () => finish(false),
              child: Text(context.text.friendsKeep),
            ),
            TextButton(
              onPressed: () => finish(true),
              child: Text(context.text.friendsForget),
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

  static String inviteText(String from, {String? code}) {
    final name = from.trim();
    return switch ((name.isEmpty, code)) {
      (true, null) => appText.friendInviteRoomNoName,
      (false, null) => appText.friendInviteRoom(name),
      (true, final code?) => appText.friendInviteCodeNoName(code),
      (false, final code?) => appText.friendInviteCode(name, code),
    };
  }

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
    final note = theme.textTheme.bodyMedium?.copyWith(
      color: s.onSurfaceVariant,
    );
    final yours = [
      if (data != null)
        _CodeCard(code: data.code, onAdd: _addFriend)
      else
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: _FriendPillButton(
            icon: Icons.person_add_rounded,
            label: context.text.friendsAddFriend,
            onPressed: _addFriend,
          ),
        ),
      if (_repo.error != null) ...[
        const SizedBox(height: SyncRoom.gutterMd),
        GlassCard(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 4, 8),
          child: Row(
            children: [
              Icon(Icons.cloud_off_rounded, color: s.error, size: 20),
              const SizedBox(width: SyncRoom.gutterMd),
              Expanded(child: Text(_repo.error!, style: note)),
              TextButton(
                onPressed: () => _repo.refresh(force: true),
                child: Text(context.text.friendsRetry),
              ),
            ],
          ),
        ),
      ],
      if (data != null && data.incoming.isNotEmpty) ...[
        const SizedBox(height: SyncRoom.section),
        SectionHeader(
          context.text.friendsFriendRequests,
          trailing: _Count(context.text.friendsCountNew(data.incoming.length)),
        ),
        GroupCard(
          children: [
            for (final r in data.incoming)
              _PersonRow(
                name: r.name,
                subtitle: context.text.friendsSentAFriendRequest,
                actions: [
                  _FriendPillButton(
                    label: context.text.friendsDecline,
                    semanticsLabel: context.text
                        .friendsDeclineFriendRequestFromName(r.name),
                    onPressed: () => _run(_repo.remove(r.id)),
                  ),
                  _SmallFilled(
                    label: context.text.friendsAccept,
                    semanticsLabel: context.text
                        .friendsAcceptFriendRequestFromName(r.name),
                    onPressed: () => _run(_repo.accept(r.id)),
                  ),
                  _QuietIcon(
                    icon: Icons.shield_outlined,
                    label: context.text.friendsBlockOrReportName(r.name),
                    tooltip: context.text.friendsBlockOrReport,
                    onPressed: () => _safety(r.id, r.name),
                  ),
                ],
              ),
          ],
        ),
      ],
    ];
    final crew = [
      if (data != null || _repo.error == null)
        SectionHeader(
          context.text.tabFriends,
          trailing: data == null || watching.isEmpty
              ? null
              : _Count(
                  context.text.commonCountWatching(watching.length),
                  live: true,
                ),
        ),
      if (data == null && _repo.error == null)
        const Padding(
          padding: EdgeInsets.all(SyncRoom.gutterLg),
          child: Center(child: CircularProgressIndicator()),
        )
      else if (data != null && data.friends.isEmpty)
        const _NoFriends(),
      if (data != null && data.friends.isNotEmpty)
        GroupCard(
          children: [
            for (final f in data.friends)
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
          ],
        ),
      if (data != null && data.outgoing.isNotEmpty) ...[
        const SizedBox(height: SyncRoom.section),
        SectionHeader(context.text.friendsSentRequests),
        GroupCard(
          children: [
            for (final r in data.outgoing)
              _PersonRow(
                name: r.name,
                subtitle: context.text.friendsWaitingForThemToAccept,
                actions: [
                  _FriendPillButton(
                    label: context.text.commonCancel,
                    semanticsLabel: context.text
                        .friendsCancelFriendRequestToName(r.name),
                    onPressed: () => _run(_repo.remove(r.id)),
                  ),
                ],
              ),
          ],
        ),
      ],
    ];
    final history = [
      SectionHeader(context.text.friendsRoomsYouveWatchedIn),
      if (rooms.isEmpty)
        Text(context.text.friendsRoomsYouStartOrJoin, style: note)
      else
        GroupCard(
          indent: 16,
          children: [
            for (final r in rooms)
              _PersonRow(
                name: prefs.recentRoomLabel(r),
                subtitle: context.text.commonRoomCode(r.code),
                person: false,
                actions: [
                  _SmallFilled(
                    label: context.text.commonJoin,
                    semanticsLabel: context.text.friendsJoinRoom(
                      prefs.recentRoomLabel(r),
                    ),
                    busy: _joining == r.code,
                    busyLabel: context.text.commonJoiningRoom(
                      prefs.recentRoomLabel(r),
                    ),
                    announceBusy: _joiningFriendId == null,
                    onPressed: () => _join(r.code, generation),
                  ),
                  _QuietIcon(
                    icon: Icons.delete_outline_rounded,
                    label: context.text.friendsForgetRoom(
                      prefs.recentRoomLabel(r),
                    ),
                    tooltip: context.text.friendsForgetRoom(
                      prefs.recentRoomLabel(r),
                    ),
                    onPressed: () => _confirmForget(r, generation),
                  ),
                ],
              ),
          ],
        ),
      if (data != null) ...[
        const SizedBox(height: SyncRoom.section),
        GlassCard(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.text.friendsInviteAFriend,
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 4),
              Text(
                context.text.friendsTheyTapAddFriendHere,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: s.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 14),
              _FriendPillButton(
                icon: Icons.content_copy_rounded,
                label: context.text.friendsCopyFriendInvite,
                onPressed: () {
                  Clipboard.setData(
                    ClipboardData(
                      text: FriendsScreen.inviteText(
                        widget.userName,
                        code: data.code,
                      ),
                    ),
                  );
                  _toast(context.text.friendsFriendInviteCopied);
                },
              ),
            ],
          ),
        ),
      ],
    ];
    const gap = SizedBox(height: SyncRoom.section);
    Widget column(List<Widget> children) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
    return LayoutBuilder(
      builder: (context, box) {
        final wide = Layout.twoPane(box.maxWidth, context);
        final margin = Layout.rail(context)
            ? SyncRoom.gutterXl
            : SyncRoom.pageMargin;
        return ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(margin, 4, margin, SyncRoom.gutterXl),
          children: wide
              ? [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: column(crew)),
                      const SizedBox(width: SyncRoom.gutterXl),
                      Expanded(child: column([...yours, gap, ...history])),
                    ],
                  ),
                ]
              : [...yours, gap, ...crew, gap, ...history],
        );
      },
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
        title: Text(context.text.commonRemoveName(f.name)),
        content: Text(context.text.friendsYoullStopSeeingEachOthers),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(context, false);
              unawaited(_safety(f.id, f.name));
            },
            child: Text(context.text.friendsBlockOrReport),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.text.friendsKeep),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.text.commonRemove),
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
    Watching(:final partyTitle) => appText.friendsWatchingRoom(partyTitle),
    Offline(lastSeenAt: null) => appText.friendsNotWatching,
    Offline(:final lastSeenAt?) => appText.friendsLastSeenAgo(
      _ago(at.difference(lastSeenAt)),
    ),
  };
}

String _ago(Duration d) {
  if (d.inMinutes < 1) return appText.commonJustNow;
  if (d.inHours < 1) return appText.friendsMinutesMAgo(d.inMinutes);
  if (d.inDays < 1) return appText.friendsHoursHAgo(d.inHours);
  if (d.inDays < 30) return appText.friendsDaysDAgo(d.inDays);
  return appText.friendsAWhileAgo;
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
      padding: const EdgeInsets.fromLTRB(18, 14, 14, 14),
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
                  context.text.friendsYourFriendCode,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: s.onSurfaceVariant,
                  ),
                ),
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
                      tooltip: context.text.friendsCopyCode,
                      visualDensity: VisualDensity.standard,
                      constraints: const BoxConstraints(
                        minWidth: 48,
                        minHeight: 48,
                      ),
                      icon: Icon(
                        Icons.content_copy_rounded,
                        size: 18,
                        color: s.onSurfaceVariant,
                      ),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: code));
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(context.text.friendsFriendCodeCopied),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
          _FriendPillButton(
            icon: Icons.person_add_rounded,
            label: context.text.friendsAddFriend,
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
    final live = friend.watching;
    return _PersonRow(
      name: friend.name,
      subtitle: presenceLabel(friend.presence),
      live: live,
      onLongPress: onRemove,
      actions: [
        if (onJoin != null)
          _SmallFilled(
            label: context.text.commonJoin,
            semanticsLabel: switch (friend.presence) {
              Watching(:final partyTitle) => context.text.friendsJoinNameInRoom(
                friend.name,
                partyTitle,
              ),
              Offline() => null,
            },
            onPressed: onJoin!,
            busy: joining,
            busyLabel: switch (friend.presence) {
              Watching(:final partyTitle) => context.text.commonJoiningRoom(
                partyTitle,
              ),
              Offline() => context.text.friendsJoiningRoom,
            },
            announceBusy: announceBusy,
          ),
        if (onRemove != null)
          _QuietIcon(
            icon: Icons.person_remove_outlined,
            label: context.text.friendsRemoveNameFromFriends(friend.name),
            tooltip: context.text.friendsRemoveFriend,
            onPressed: onRemove,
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
    this.live = false,
    this.person = true,
    this.onLongPress,
  });
  final String name;
  final String subtitle;
  final List<Widget> actions;
  final bool live;

  /// Rooms use the same row, without someone's popcorn beside them.
  final bool person;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, box) => _row(context, box.maxWidth));

  Widget _row(BuildContext context, double width) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final stacked =
        _stackActions(context) ||
        (actions.length > 1 && person && width < (live ? 330 : 390));
    final identity = Row(
      children: [
        if (person) ...[
          InitialsAvatar(name: name, size: 46),
          const SizedBox(width: 14),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(name, style: theme.textTheme.titleMedium),
              const SizedBox(height: 2),
              Text(
                subtitle,
                maxLines: stacked || live ? null : 2,
                overflow: stacked || live ? null : TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: live ? s.secondary : s.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPress: onLongPress,
      child: Padding(
        // A quiet icon at the end brings its own margin.
        padding: EdgeInsetsDirectional.fromSTEB(
          16,
          12,
          !stacked && actions.lastOrNull is _QuietIcon ? 4 : 14,
          12,
        ),
        child: stacked
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  identity,
                  const SizedBox(height: 10),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 8,
                    runSpacing: 8,
                    children: actions,
                  ),
                ],
              )
            : Row(
                children: [
                  Expanded(child: identity),
                  const SizedBox(width: 8),
                  for (final (index, action) in actions.indexed) ...[
                    if (index > 0 && action is! _QuietIcon)
                      const SizedBox(width: 8),
                    action,
                  ],
                ],
              ),
      ),
    );
  }
}

/// How many, on the right of a section. A dot says it is happening now.
class _Count extends StatelessWidget {
  const _Count(this.text, {this.live = false});
  final String text;
  final bool live;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (live) ...[
          CircleAvatar(radius: 4, backgroundColor: s.secondary),
          const SizedBox(width: 6),
        ],
        MonoLabel(text, color: live ? s.secondary : s.onSurfaceVariant),
      ],
    );
  }
}

/// Rare actions stay reachable without competing with Join.
class _QuietIcon extends StatelessWidget {
  const _QuietIcon({
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.onPressed,
  });
  final IconData icon;
  final String label;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Semantics(
      label: label,
      child: IconButton(
        style: IconButton.styleFrom(minimumSize: const Size.square(48)),
        icon: Icon(icon, size: 22),
        color: Theme.of(context).colorScheme.outline,
        tooltip: tooltip,
        onPressed: onPressed,
      ),
    ),
  );
}

class _NoFriends extends StatelessWidget {
  const _NoFriends();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return GlassCard(
      padding: const EdgeInsets.all(SyncRoom.gutterXl),
      child: Column(
        children: [
          const ExcludeSemantics(
            child: SizedBox(
              width: 102,
              height: 60,
              child: Stack(
                children: [
                  _BlankKernel(coat: 0),
                  Positioned(right: 0, child: _BlankKernel(coat: 1)),
                ],
              ),
            ),
          ),
          const SizedBox(height: SyncRoom.gutterMd),
          Text(
            context.text.friendsNoFriendsYet,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: 4),
          Text(
            context.text.friendsShareYourCodeOrAdd,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _BlankKernel extends StatelessWidget {
  const _BlankKernel({required this.coat});
  final int coat;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(60),
    painter: KernelPainter(
      colors: Kernel.coats[coat],
      gap: Theme.of(context).colorScheme.surfaceContainerLow,
    ),
  );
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
        textStyle: Theme.of(context).textTheme.titleSmall,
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
        SyncRoom.pageMargin,
        0,
        SyncRoom.pageMargin,
        SyncRoom.pageMargin + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SingleChildScrollView(
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SheetHeader(
                context.text.friendsAddAFriend,
                note: mine == null
                    ? context.text.friendsEnterThe7CharacterFriend
                    : context.text.friendsEnterThe7CharacterFriendCode(mine),
              ),
              const SizedBox(height: SyncRoom.gutterLg),
              GlassField(
                controller: _code,
                label: context.text.friendsFriendCode,
                hint: '',
                onChanged: (_) {
                  _edit++;
                  if (_error != null) setState(() => _error = null);
                },
                icon: Icons.person_add_rounded,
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
                label: context.text.friendsSendRequest,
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
