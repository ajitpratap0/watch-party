import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../links/invite_links.dart' show inviteCodeFrom, isPartyCode;
import '../prefs/app_prefs.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'create_party_screen.dart';
import 'join_party_screen.dart';

// Match the prefix produced by inviteMessage, stopping at its first URL.
// Invites sent before the rename to Yapcorn still say SyncRoom.
final _sharePrefix = RegExp(
  r'^Join (?:my watch party|“.+?”) on (Yapcorn|SyncRoom): (?=https?://)',
  dotAll: true,
);

String? _roomCode(String input) {
  final value = input.trim();
  final code = value.toUpperCase();
  if (isPartyCode(code)) return code;
  final prefix = _sharePrefix.firstMatch(value);
  if (prefix == null) return _inviteCode(value);
  final titleEnd = '” on ${prefix[1]}: ';
  var start = prefix.end;
  if (value.startsWith('Join “')) {
    var end = value.indexOf(titleEnd, start);
    while (end >= 0) {
      final embedded = value.substring(start, end);
      // A URL can be the end of the title itself. Only skip that fragment
      // when it has no trailing text and cannot name another room.
      if (embedded.contains(RegExp(r'\s')) || _inviteCode(embedded) != null) {
        return null;
      }
      start = end + titleEnd.length;
      end = value.indexOf(titleEnd, start);
    }
  }
  return _inviteCode(value.substring(start));
}

String? _inviteCode(String link) {
  if (link.contains(RegExp(r'\s'))) return null;
  try {
    final uri = Uri.tryParse(link);
    return uri == null ? null : inviteCodeFrom(uri);
  } on FormatException {
    return null;
  }
}

String _lookupError(Object error) => switch (error) {
  ApiException(status: 410) => 'That room has ended',
  _ => 'Couldn’t reach Yapcorn. Check your connection.',
};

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
    if (code.trim().isEmpty) return 'Enter a room code first';
    final c = _roomCode(code);
    if (c == null) return 'Enter a valid room code or invite link';
    final prefs = PrefsScope.of(context);
    final generation = prefs.accountGeneration;
    bool current() =>
        prefs.accountGeneration == generation && isCurrent?.call() != false;
    final PartyInfo? party;
    try {
      party = await api.getParty(c);
    } catch (e) {
      if (!context.mounted || !current()) return null;
      return _lookupError(e);
    }
    if (!context.mounted || !current()) return null;
    if (party == null) return 'No room with that code';
    onOpened?.call();
    await JoinPartyRoute(
      api: api,
      party: party,
      accountGeneration: generation,
    ).show(context);
    return null;
  }

  /// Accept a room code, link or complete invitation before previewing.
  static Future<void> askForCode(BuildContext context, ApiClient api) {
    final generation = PrefsScope.of(context).accountGeneration;
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: false,
      builder: (sheet) {
        // The modal outlives the signed-in shell. Discard any text entered
        // by the previous account without popping a route above this one.
        if (PrefsScope.of(sheet).accountGeneration != generation) {
          return SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Account changed. Open Join with code again.'),
                TextButton(
                  onPressed: () => Navigator.of(sheet).pop(),
                  child: const Text('Close'),
                ),
              ],
            ),
          );
        }
        return _CodeSheet(api: api, parent: context, generation: generation);
      },
    );
  }
}

class _CodeSheet extends StatefulWidget {
  const _CodeSheet({
    required this.api,
    required this.parent,
    required this.generation,
  });
  final ApiClient api;
  final BuildContext parent;
  final int generation;

  @override
  State<_CodeSheet> createState() => _CodeSheetState();
}

class _CodeSheetState extends State<_CodeSheet> {
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;
  int _request = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.of(context)?.isCurrent == false) {
      // Returning to this sheet must not revive the previous selection.
      _request++;
      _busy = false;
    }
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    if (_busy || !mounted) return;
    final prefs = PrefsScope.of(context);
    if (prefs.accountGeneration != widget.generation) return;
    if (_code.text.trim().isEmpty) {
      setState(() => _error = 'Enter a room code first');
      return;
    }
    final c = _roomCode(_code.text);
    if (c == null) {
      final incomplete = RegExp(r'^[a-zA-Z0-9]{1,7}$')
          .hasMatch(_code.text.trim());
      setState(() {
        _error = incomplete
            ? 'Enter all eight characters or paste the full invitation.'
            : 'Enter a valid room code or invite link';
      });
      return;
    }
    final request = ++_request;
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
    } catch (e) {
      error = _lookupError(e);
    }
    if (!mounted ||
        request != _request ||
        prefs.accountGeneration != widget.generation) {
      return;
    }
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
    await JoinPartyRoute(
      api: widget.api,
      party: party!,
      accountGeneration: widget.generation,
    ).show(widget.parent);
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
      child: SingleChildScrollView(
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: SyncRoom.gutterSm),
              Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        'Join with code',
                        style: theme.textTheme.titleLarge,
                      ),
                    ),
                  ),
                  CloseButton(
                    onPressed: () {
                      if (mounted &&
                          ModalRoute.of(context)?.isCurrent == true) {
                        Navigator.maybePop(context);
                      }
                    },
                  ),
                ],
              ),
              const SizedBox(height: SyncRoom.gutterSm),
              Text(
                'Enter the eight-character room code or paste an invitation. You can check the room before joining.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: s.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: SyncRoom.gutterLg),
              TextField(
                controller: _code,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  fillColor: s.surfaceContainerHigh,
                  label: const Text('Code or invite'),
                ),
                textInputAction: TextInputAction.go,
                onChanged: (_) => setState(() {
                  _request++;
                  _busy = false;
                  _error = null;
                }),
                onSubmitted: (_) => _go(),
                style: SyncRoom.monoSmall(s.onSurface)
                    .copyWith(fontSize: 18, letterSpacing: 1),
              ),
              if (_error != null)
                Semantics(
                  liveRegion: true,
                  child: HelperText(_error!, color: s.error),
                ),
              const SizedBox(height: SyncRoom.gutterLg),
              PrimaryPill(
                label: 'Preview room',
                icon: Icons.arrow_forward_rounded,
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
