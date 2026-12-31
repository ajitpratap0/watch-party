import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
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
    'push_unavailable' => appText.inviteNotificationsAreUnavailableShareThe,
    'rate_limited' => appText.inviteYouveSentALotOf,
    'not_friends' => appText.inviteSomeOfThemArentOn,
    'party_ended' => appText.inviteThisPartyHasEnded,
    'not_in_party' => appText.inviteJoinTheRoomToInvite,
    'not_found' => appText.inviteThisRoomDoesntExistAnymore,
    _ => appText.inviteCouldntSendInvitesTryAgain,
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
      message = appText.inviteRequested(n);
    } on ApiTimeoutException {
      failed = true;
      message = appText.inviteCouldntConfirmTheInviteCheck;
    } on ApiException catch (e) {
      failed = true;
      message = inviteErrorMessage(e);
    } catch (_) {
      failed = true;
      message = appText.commonCouldntReachYapcornTryAgain;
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
      body = Padding(
        padding: EdgeInsets.all(SyncRoom.gutterLg),
        child: Center(
          child: SizedBox.square(
            dimension: 20,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              semanticsLabel: context.text.inviteLoadingFriends,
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
              context.text.inviteCouldntLoadFriendsYouCan,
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
            label: Text(context.text.inviteRetryLoadingFriends),
          ),
        ],
      );
    } else if (friends.isEmpty) {
      body = HelperText(
        context.text.inviteAddFriendsOnTheFriends,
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
                    ? context.text.inviteInThisRoom
                    : _invited.contains(f.id)
                    ? context.text.inviteInviteRequested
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
        Semantics(
          header: true,
          child: Text(
            context.text.commonInviteFriends,
            style: theme.textTheme.titleMedium,
          ),
        ),
        const SizedBox(height: 4),
        body,
        if (_message != null || _busy)
          Semantics(
            liveRegion: true,
            child: HelperText(
              _busy ? context.text.inviteRequestingInvitations : _message!,
              color: !_busy && _failed ? s.error : s.primary,
            ),
          ),
        if (friends.isNotEmpty) ...[
          const SizedBox(height: SyncRoom.gutterSm),
          GlassPillButton(
            label: context.text.inviteSend(n),
            onPressed: n == 0 || _busy ? null : _send,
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
      controlAffinity: ListTileControlAffinity.trailing,
      checkboxShape: const CircleBorder(),
      horizontalTitleGap: 14,
      secondary: InitialsAvatar(name: friend.name, size: 40),
      title: Text(friend.name, style: theme.textTheme.titleMedium),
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
