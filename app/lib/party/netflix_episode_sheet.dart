import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../apps/companion.dart';
import '../prefs/app_prefs.dart';
import '../sync/protocol.dart';
import '../ui/glass.dart';
import 'account_room_guard.dart';
import 'create_party_screen.dart' show youtubeIdFrom;
import 'netflix_title_editor.dart';
import 'party_session.dart';

/// One editor for a waiting room and for replacing an episode in place.
Future<void> showNetflixEpisodeSheet(
  BuildContext context,
  PartySession session, {
  String? sharedNetflixRef,
}) async {
  final prefs = PrefsScope.of(context);
  final generation = prefs.accountGeneration;
  final initial = session.state;
  if (!session.ready || !session.isHost) return;
  if (initial.mediaId != null &&
      CompanionApp.forMediaId(initial.mediaId)?.appId != 'netflix') {
    return;
  }
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: MediaQuery.disableAnimationsOf(context)
        ? AnimationStyle.noAnimation
        : null,
    builder: (_) => AccountRoomGuard(
      prefs: prefs,
      generation: generation,
      builder: (_, current) => _EpisodeSheet(
        session: session,
        initial: initial,
        sharedNetflixRef: sharedNetflixRef,
        current: () => context.mounted && current(),
      ),
    ),
  );
}

class _EpisodeSheet extends StatefulWidget {
  const _EpisodeSheet({
    required this.session,
    required this.initial,
    required this.sharedNetflixRef,
    required this.current,
  });
  final PartySession session;
  final PlaybackState initial;
  final String? sharedNetflixRef;
  final bool Function() current;

  @override
  State<_EpisodeSheet> createState() => _EpisodeSheetState();
}

class _EpisodeSheetState extends State<_EpisodeSheet> {
  PartySession get session => widget.session;
  late final _editor = NetflixTitleController(
    initialTitle: widget.sharedNetflixRef == null
        ? widget.initial.mediaTitle
        : null,
    initialMediaId: widget.sharedNetflixRef == null
        ? widget.initial.mediaId
        : 'nf:${widget.sharedNetflixRef}',
  );
  final _youtube = TextEditingController();
  bool _switching = false;
  bool _stale = false;
  String? _error;
  Timer? _timeout;
  String? _pendingId;
  String? _pendingTitle;
  double _pendingPosition = 0;

  bool get _current =>
      widget.current() &&
      session.isHost &&
      session.state.version == widget.initial.version &&
      session.state.mediaId == widget.initial.mediaId &&
      session.state.mediaTitle == widget.initial.mediaTitle &&
      (session.state.mediaId != null ||
          (session.appId ?? 'netflix') == 'netflix');

  @override
  void initState() {
    super.initState();
    session.addListener(_changed);
  }

  @override
  void dispose() {
    session.removeListener(_changed);
    _timeout?.cancel();
    _editor.dispose();
    _youtube.dispose();
    super.dispose();
  }

  void _changed() {
    if (_stale || !mounted) return;
    if (!_current) {
      _stale = true;
      _timeout?.cancel();
      final accepted =
          _pendingId != null &&
          session.ready &&
          session.isHost &&
          session.state.version > widget.initial.version &&
          !session.state.playing &&
          session.state.position == _pendingPosition &&
          session.state.mediaId == _pendingId &&
          session.state.mediaTitle == _pendingTitle &&
          session.lastChangeBy == session.me?.id;
      if (accepted &&
          widget.current() &&
          ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
        return;
      }
    } else if (!session.ready) {
      _clearPending();
    }
    setState(() {});
  }

  void _clearPending() {
    _timeout?.cancel();
    _pendingId = null;
    _pendingTitle = null;
    _error = appText.netflixChangeUnconfirmedCheckTheRoom;
  }

  void _share() {
    if (_stale ||
        !_current ||
        _pendingId != null ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (!session.ready) {
      setState(() => _error = appText.commonReconnectingTryAgainWhenConnected);
      return;
    }
    double? position;
    if (_switching) {
      final id = youtubeIdFrom(_youtube.text);
      if (id == null) {
        setState(() => _error = appText.netflixEnterAValidYoutubeLink);
        return;
      }
      _pendingId = id;
    } else {
      final next = _editor.validate();
      if (next == null) return;
      _pendingId = next.mediaId;
      _pendingTitle = next.title;
      position = next.position;
    }
    _pendingPosition = position ?? 0;
    FocusScope.of(context).unfocus();
    setState(() => _error = null);
    _timeout = Timer(const Duration(seconds: 8), () {
      if (mounted) setState(_clearPending);
    });
    session.load(_pendingId!, title: _pendingTitle, position: position);
    if (mounted && !session.ready) setState(_clearPending);
  }

  @override
  Widget build(BuildContext context) {
    final waiting = widget.initial.mediaId == null;
    final busy = _pendingId != null;
    return SheetBody(
      children: [
        if (_stale || !_current) ...[
          SheetHeader(context.text.commonTheRoomChanged),
          Text(context.text.netflixCheckTheCurrentTitleAnd),
        ] else ...[
          SheetHeader(
            _switching
                ? context.text.netflixWatchOnYoutube
                : widget.sharedNetflixRef != null
                ? context.text.commonReviewNetflixLink
                : waiting
                ? context.text.netflixChooseANetflixTitle
                : context.text.commonChangeTitle,
          ),
          const SizedBox(height: 16),
          if (_switching)
            GlassField(
              controller: _youtube,
              enabled: !busy,
              label: context.text.netflixYoutubeLink,
              hint: context.text.commonPasteAYoutubeLink,
              icon: Icons.link_rounded,
              onSubmitted: (_) => _share(),
            )
          else
            NetflixTitleEditor(controller: _editor, enabled: !busy),
          if (_error != null)
            Semantics(
              liveRegion: true,
              child: HelperText(
                _error!,
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          const SizedBox(height: 20),
          PrimaryPill(
            label: _switching
                ? context.text.commonLoadForEveryone
                : waiting || widget.sharedNetflixRef != null
                ? context.text.commonShareTitle
                : context.text.netflixShareEpisode,
            busy: busy,
            onPressed: busy || !session.ready ? null : _share,
          ),
          if (!waiting) ...[
            const SizedBox(height: 4),
            TextButton(
              onPressed: busy
                  ? null
                  : () => setState(() {
                      _switching = !_switching;
                      _error = null;
                    }),
              child: Text(
                _switching
                    ? context.text.netflixBackToNetflix
                    : context.text.netflixSwitchToYoutube,
              ),
            ),
          ],
        ],
      ],
    );
  }
}
