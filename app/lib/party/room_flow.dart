import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../api/api_client.dart';
import '../links/invite_links.dart' show inviteCodeFrom, isPartyCode;
import '../prefs/app_prefs.dart';
import '../theme/syncroom.dart';
import '../ui/glass.dart';
import 'create_party_screen.dart';
import 'join_party_screen.dart';
import 'open_room.dart';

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
  if (prefix == null) return _inviteCode(_sharedLink(value) ?? value);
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

/// The link inside an invitation sent from a phone in any supported language.
String? _sharedLink(String value) {
  for (final locale in AppText.supportedLocales) {
    final [before, after] = lookupAppText(locale)
        .inviteMessage('\u0000')
        .split('\u0000');
    if (value.length > before.length + after.length &&
        value.startsWith(before) &&
        value.endsWith(after)) {
      return value.substring(before.length, value.length - after.length);
    }
  }
  return null;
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
  ApiException(status: 410) => appText.joinThatRoomHasEnded,
  _ => appText.joinCouldntReachYapcornCheckYour,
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

  /// Whether this phone is already in [code]. A preview covering that room
  /// goes away, since its room is the one asked for.
  static bool returnTo(BuildContext context, String code) {
    if (!OpenRoom.isIn(code)) return false;
    Navigator.of(context).popUntil((route) => route is! JoinPartyRoute);
    return true;
  }

  /// Looks the room up, then opens the join screen. Returns an error to
  /// show, or null when the join screen opened or the room is already open.
  /// [onUnreachable] runs when trying again could help.
  static Future<String?> join(
    BuildContext context,
    ApiClient api,
    String code, {
    bool Function()? isCurrent,
    VoidCallback? onOpened,
    VoidCallback? onUnreachable,
  }) async {
    if (code.trim().isEmpty) return context.text.joinEnterARoomCodeFirst;
    final c = _roomCode(code);
    if (c == null) return context.text.joinEnterAValidRoomCode;
    if (returnTo(context, c)) return null;
    final prefs = PrefsScope.of(context);
    final generation = prefs.accountGeneration;
    bool current() =>
        prefs.accountGeneration == generation && isCurrent?.call() != false;
    final PartyInfo? party;
    try {
      party = await api.getParty(c);
    } catch (e) {
      if (!context.mounted || !current()) return null;
      if (e is! ApiException || e.status != 410) onUnreachable?.call();
      return _lookupError(e);
    }
    if (!context.mounted || !current()) return null;
    if (party == null) return context.text.joinNoRoomWithThatCode;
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
      useSafeArea: true,
      builder: (sheet) {
        // The modal outlives the signed-in shell. Discard any text entered
        // by the previous account without popping a route above this one.
        if (PrefsScope.of(sheet).accountGeneration != generation) {
          return SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(context.text.joinAccountChangedOpenJoinWith),
                TextButton(
                  onPressed: () => Navigator.of(sheet).pop(),
                  child: Text(context.text.commonClose),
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
      setState(() => _error = appText.joinEnterARoomCodeFirst);
      return;
    }
    final c = _roomCode(_code.text);
    if (c == null) {
      final incomplete = RegExp(r'^[a-zA-Z0-9]{1,7}$')
          .hasMatch(_code.text.trim());
      setState(() {
        _error = incomplete
            ? appText.joinEnterAllEightCharactersOr
            : appText.joinEnterAValidRoomCode;
      });
      return;
    }
    if (OpenRoom.isIn(c)) {
      Navigator.of(context).pop();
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
      if (party == null) error = appText.joinNoRoomWithThatCode;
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
    return SheetBody(
      children: [
        SheetHeader(
          context.text.homeJoinWithCode,
          note: context.text.joinEnterTheEightCharacterRoom,
          onClose: () {
            if (mounted && ModalRoute.of(context)?.isCurrent == true) {
              Navigator.maybePop(context);
            }
          },
        ),
        const SizedBox(height: 18),
        MergeSemantics(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FieldLabel(context.text.joinCodeOrInvite),
              TextField(
                controller: _code,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  hintText: 'K7Q2MXAB',
                  prefixIcon: Icon(
                    Icons.confirmation_number_outlined,
                    size: 20,
                  ),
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
            ],
          ),
        ),
        if (_error != null)
          Semantics(
            liveRegion: true,
            child: HelperText(_error!, color: s.error),
          ),
        const SizedBox(height: 18),
        PrimaryPill(
          label: context.text.joinPreviewRoom,
          busy: _busy,
          onPressed: _go,
        ),
      ],
    );
  }
}
