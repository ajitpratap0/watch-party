import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'create_party_screen.dart';
import 'join_party_screen.dart';

/// Ways into a room, shared by the home, friends and room screens.
abstract final class RoomFlow {
  static Future<void> create(
    BuildContext context,
    ApiClient api, {
    String? userName,
  }) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => CreatePartyScreen(api: api, userName: userName),
    ),
  );

  /// Looks the room up, then opens the join screen. Returns an error to
  /// show, or null when the join screen opened.
  static Future<String?> join(
    BuildContext context,
    ApiClient api,
    String code, {
    bool Function()? isCurrent,
    VoidCallback? onOpened,
  }) async {
    final c = code.trim().toUpperCase();
    if (c.isEmpty) return 'Enter a room code first';
    final PartyInfo? party;
    try {
      party = await api.getParty(c);
    } catch (e) {
      if (!context.mounted || isCurrent?.call() == false) return null;
      return 'Couldn’t reach SyncRoom. Check your connection.';
    }
    if (!context.mounted || isCurrent?.call() == false) return null;
    if (party == null) return 'No room with that code';
    onOpened?.call();
    await JoinPartyRoute(api: api, party: party).show(context);
    return null;
  }

  /// "Jump in": a sheet asking for the room code.
  static Future<void> askForCode(BuildContext context, ApiClient api) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => _CodeSheet(api: api, parent: context),
      );
}

class _CodeSheet extends StatefulWidget {
  const _CodeSheet({required this.api, required this.parent});
  final ApiClient api;
  final BuildContext parent;

  @override
  State<_CodeSheet> createState() => _CodeSheetState();
}

class _CodeSheetState extends State<_CodeSheet> {
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    if (_busy) return;
    final c = _code.text.trim().toUpperCase();
    if (c.isEmpty) {
      setState(() => _error = 'Enter a room code first');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    // Check first, so a typo keeps the sheet open with the message.
    PartyInfo? party;
    String? error;
    try {
      party = await widget.api.getParty(c);
      if (party == null) error = 'No room with that code';
    } catch (_) {
      error = 'Couldn’t reach SyncRoom. Check your connection.';
    }
    if (!mounted) return;
    if (route?.isCurrent != true) {
      setState(() => _busy = false);
      return;
    }
    if (error != null) {
      setState(() {
        _busy = false;
        _error = error;
      });
      return;
    }
    navigator.pop();
    if (!widget.parent.mounted) return;
    await JoinPartyRoute(api: widget.api, party: party!).show(widget.parent);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        SyncRoom.gutterXl,
        0,
        SyncRoom.gutterXl,
        SyncRoom.gutterXl + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Jump into a room', style: theme.textTheme.titleLarge),
            const SizedBox(height: SyncRoom.gutterSm),
            Text(
              'Enter the code your friend shared.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: s.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: SyncRoom.gutterLg),
            GlassField(
              controller: _code,
              hint: 'Room code',
              icon: Icons.tag,
              textCapitalization: TextCapitalization.characters,
              textInputAction: TextInputAction.go,
              onSubmitted: (_) => _go(),
              style: SyncRoom.monoSmall(s.onSurface)
                  .copyWith(fontSize: 16, letterSpacing: 2),
            ),
            if (_error != null) HelperText(_error!, color: s.error),
            const SizedBox(height: SyncRoom.gutterLg),
            PrimaryPill(
              label: 'Jump in',
              icon: Icons.play_arrow,
              busy: _busy,
              onPressed: _go,
            ),
          ],
        ),
      ),
    );
  }
}
