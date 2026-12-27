import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../friends/friend_models.dart';
import '../friends/friends_repository.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';

/// Most friends one invite request may name (the server's limit).
const maxInviteTargets = 20;

/// A friendly message for a POST /api/parties/:id/invite error.
String inviteErrorMessage(ApiException e) {
  String? code;
  try {
    code = (jsonDecode(e.body) as Map<String, dynamic>)['error'] as String?;
  } catch (_) {}
  return switch (code) {
    'push_unavailable' =>
      'Notifications are unavailable. Share the room link or code.',
    'rate_limited' =>
      'You’ve sent a lot of invites. Try again in a few minutes.',
    'not_friends' => 'Some of them aren’t on your friends list anymore.',
    'party_ended' => 'This party has ended.',
    'not_in_party' => 'Join the room to invite friends.',
    'not_found' => 'This room doesn’t exist anymore.',
    _ => 'Couldn’t send invites. Try again.',
  };
}

/// "Invite friends" in the invite sheet: your accepted friends with
/// checkboxes, and a button that pushes them an invite to room [code].
class InviteFriendsPanel extends StatefulWidget {
  const InviteFriendsPanel({
    super.key,
    required this.api,
    required this.code,
    this.repository,
    this.isCurrent,
  });
  final ApiClient api;
  final String code;
  final bool Function()? isCurrent;

  /// Tests pass one; otherwise the panel loads its own.
  final FriendsRepository? repository;

  @override
  State<InviteFriendsPanel> createState() => _InviteFriendsPanelState();
}

class _InviteFriendsPanelState extends State<InviteFriendsPanel> {
  late final FriendsRepository _repo =
      widget.repository ?? FriendsRepository(widget.api);
  final _selected = <String>{};
  final _invited = <String>{};
  bool _busy = false;
  String? _message;
  bool _failed = false;
  bool get _current => mounted && widget.isCurrent?.call() != false;

  @override
  void initState() {
    super.initState();
    _repo.addListener(_changed);
    _repo.refresh(force: true);
  }

  @override
  void dispose() {
    _repo.removeListener(_changed);
    if (widget.repository == null) _repo.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  bool _inThisRoom(Friend f) =>
      f.presence is Watching &&
      (f.presence as Watching).partyId.toUpperCase() ==
          widget.code.toUpperCase();

  Future<void> _send() async {
    if (!_current || _busy || ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    final ids = _selected.toList();
    if (ids.isEmpty) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    String message;
    var failed = false;
    try {
      final n = await widget.api.inviteFriends(widget.code, ids);
      _invited.addAll(ids);
      _selected.clear();
      // The server accepts the request before delivering pushes in the
      // background. Acceptance cannot confirm notification delivery.
      message = n == 1
          ? 'Invite requested. Delivery isn’t confirmed.'
          : 'Invites requested for $n friends. Delivery isn’t confirmed.';
    } on ApiTimeoutException {
      failed = true;
      message = 'Couldn’t confirm the invite. Check with your friend or share the room link.';
    } on ApiException catch (e) {
      failed = true;
      message = inviteErrorMessage(e);
    } catch (_) {
      failed = true;
      message = 'Couldn’t reach SyncRoom. Try again.';
    }
    if (!_current) return;
    setState(() {
      _busy = false;
      _message = message;
      _failed = failed;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final data = _repo.data;
    final friends = data?.friends ?? const <Friend>[];
    final Widget body;
    if (data == null && (_repo.loading || _repo.error == null)) {
      body = const Padding(
        padding: EdgeInsets.all(SyncRoom.gutterLg),
        child: Center(
          child: SizedBox.square(
            dimension: 20,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              semanticsLabel: 'Loading friends',
            ),
          ),
        ),
      );
    } else if (data == null) {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            liveRegion: true,
            child: HelperText(
              'Couldn’t load friends. You can still share the link or code.',
              color: s.error,
            ),
          ),
          TextButton.icon(
            onPressed: () {
              if (!_current ||
                  _repo.loading ||
                  ModalRoute.of(context)?.isCurrent == false) {
                return;
              }
              _repo.refresh(force: true);
              setState(() {});
            },
            icon: const Icon(Icons.refresh),
            label: const Text('Retry loading friends'),
          ),
        ],
      );
    } else if (friends.isEmpty) {
      body = HelperText(
        'Add friends on the Friends tab to invite them here.',
        color: s.onSurfaceVariant,
      );
    } else {
      final full = _selected.length >= maxInviteTargets;
      body = ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 240),
        child: ListView(
          shrinkWrap: true,
          padding: EdgeInsets.zero,
          children: [
            for (final f in friends)
              _FriendTile(
                friend: f,
                checked: _selected.contains(f.id),
                note: _inThisRoom(f)
                    ? 'In this room'
                    : _invited.contains(f.id)
                    ? 'Invite requested'
                    : null,
                onChanged:
                    _busy ||
                        _inThisRoom(f) ||
                        (full && !_selected.contains(f.id))
                    ? null
                    : (v) {
                        if (!_current ||
                            ModalRoute.of(context)?.isCurrent == false) {
                          return;
                        }
                        setState(() {
                          v ? _selected.add(f.id) : _selected.remove(f.id);
                          _message = null;
                        });
                      },
              ),
          ],
        ),
      );
    }
    final n = _selected.length;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Invite friends', style: theme.textTheme.titleMedium),
        const SizedBox(height: SyncRoom.gutterSm),
        body,
        if (_message != null || _busy)
          Semantics(
            liveRegion: true,
            child: HelperText(
              _busy ? 'Requesting invitations…' : _message!,
              color: !_busy && _failed ? s.error : s.primary,
            ),
          ),
        if (friends.isNotEmpty) ...[
          const SizedBox(height: SyncRoom.gutterSm),
          Center(
            child: GlassPillButton(
              icon: Icons.notifications_active_outlined,
              label: n == 0
                  ? 'Send invite'
                  : n == 1
                  ? 'Send invite to 1 friend'
                  : 'Send invites to $n friends',
              onPressed: n == 0 || _busy ? null : _send,
            ),
          ),
        ],
      ],
    );
  }
}

class _FriendTile extends StatelessWidget {
  const _FriendTile({
    required this.friend,
    required this.checked,
    required this.onChanged,
    this.note,
  });
  final Friend friend;
  final bool checked;
  final String? note;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return CheckboxListTile(
      key: ValueKey('invite-${friend.id}'),
      value: checked,
      onChanged: onChanged == null ? null : (v) => onChanged!(v ?? false),
      contentPadding: EdgeInsets.zero,
      dense: true,
      controlAffinity: ListTileControlAffinity.trailing,
      secondary: InitialsAvatar(name: friend.name, size: 32),
      title: Text(friend.name, style: theme.textTheme.bodyLarge),
      subtitle: note == null
          ? null
          : Text(
              note!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
    );
  }
}
