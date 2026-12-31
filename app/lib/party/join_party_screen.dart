import 'package:material_ui/material_ui.dart';

import '../l10n.dart';
import '../api/api_client.dart';
import '../apps/companion.dart';
import '../apps/streaming_apps.dart';
import '../files/local_video.dart';
import '../prefs/app_prefs.dart';
import '../ui/glass.dart';
import 'account_room_guard.dart';
import 'open_room.dart';
import 'party_screen.dart';

/// A room preview. Watching in another app never requires linking an account.
class JoinPartyScreen extends StatefulWidget {
  const JoinPartyScreen({super.key, required this.api, required this.party});
  final ApiClient api;
  final PartyInfo party;

  StreamingApp? get service {
    final mediaId = party.mediaId;
    if (mediaId == null) {
      final appId = party.appId;
      return appId == null ? null : StreamingApp.forRoom(appId);
    }
    if (isFileId(mediaId)) return StreamingApp.file;
    final companion = CompanionApp.forMediaId(mediaId);
    return companion == null
        ? StreamingApp.youtube
        : StreamingApp.forRoom(companion.appId);
  }

  @override
  State<JoinPartyScreen> createState() => _JoinPartyScreenState();
}

/// An invite remains open while its preview or the room replacing it is open.
class JoinPartyRoute extends MaterialPageRoute<void> {
  JoinPartyRoute({
    required ApiClient api,
    required PartyInfo party,
    required this.accountGeneration,
  }) : super(
         builder: (_) => JoinPartyScreen(api: api, party: party),
       );

  // The account may change between pushing this route and its first frame.
  final int accountGeneration;
  Future<void>? _roomClosed;

  Future<void> show(BuildContext context) async {
    await Navigator.of(context).push(this);
    await _roomClosed;
  }
}

class _JoinPartyScreenState extends State<JoinPartyScreen> {
  bool _voice = false;
  bool _joining = false;

  /// A dead network must not keep someone out of the next room. By then this
  /// phone has already stopped the old room's microphone.
  static const _leaveLimit = Duration(seconds: 3);
  AppPrefs? _prefs;
  int? _accountGeneration;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final prefs = PrefsScope.of(context);
    _prefs ??= prefs;
    final route = ModalRoute.of(context);
    _accountGeneration ??= route is JoinPartyRoute
        ? route.accountGeneration
        : prefs.accountGeneration;
  }

  bool _isCurrentAccount(AppPrefs prefs) =>
      identical(prefs, _prefs) &&
      prefs.roomsAllowed &&
      prefs.accountGeneration == _accountGeneration;

  @override
  void initState() {
    super.initState();
    widget.api.voiceEnabled().catchError((Object _) => false).then((on) {
      if (mounted) setState(() => _voice = on && widget.party.voiceOn);
    });
  }

  void _dismissPreview() {
    // Join can replace this route before the old controls leave the tree.
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    Navigator.maybePop(context);
  }

  /// Close the room underneath before another can use the speaker and mic.
  Future<void> _waitForRoom(Future<void> closed) async {
    setState(() => _joining = true);
    try {
      await closed.timeout(_leaveLimit);
    } catch (_) {
      // Slow or failed cleanup goes on by itself.
      OpenRoom.stopWaiting();
    }
    if (mounted) setState(() => _joining = false);
  }

  Future<void> _join() async {
    if (!mounted || _joining) return;
    final prefs = PrefsScope.of(context);
    final preview = ModalRoute.of(context);
    // A queued tap can outlive the account or arrive during dismissal.
    // Check both before saving history or replacing the current route.
    if (!_isCurrentAccount(prefs) || preview?.isCurrent != true) return;
    final navigator = Navigator.of(context);
    final open = OpenRoom.current;
    final old = open?.route;
    if (open?.leave() ?? OpenRoom.closing case final closed?) {
      await _waitForRoom(closed);
      if (!mounted || !_isCurrentAccount(prefs) || preview?.isCurrent != true) {
        // Something else came up meanwhile. Don't leave an empty page behind.
        if (navigator.mounted && old != null && old.isActive) {
          navigator.removeRoute(old);
        }
        if (mounted && preview!.isActive && !preview.isCurrent) {
          navigator.removeRoute(preview);
        }
        return;
      }
    }
    prefs.rememberRoom(widget.party.id, widget.party.title);
    final generation = prefs.accountGeneration;
    final next = MaterialPageRoute<void>(
      builder: (_) {
        if (!prefs.roomsAllowed || prefs.accountGeneration != generation) {
          return const AccountEndedRoom();
        }
        return PartyScreen(
          api: widget.api,
          code: widget.party.id,
          title: widget.party.title,
          app: widget.service ?? StreamingApp.youtube,
          chatOn: widget.party.chatOn,
          voiceOn: widget.party.voiceOn,
        );
      },
    );
    final Future<void> roomClosed;
    if (old != null && old.isActive) {
      // Back leads to where the old room was opened, without its sheets.
      var passed = false;
      roomClosed = navigator.pushAndRemoveUntil(next, (route) {
        if (passed) return true;
        passed = identical(route, old);
        return false;
      });
    } else {
      roomClosed = navigator.pushReplacement(next);
    }
    if (preview is JoinPartyRoute) preview._roomClosed = roomClosed;
  }

  @override
  Widget build(BuildContext context) {
    final current = _isCurrentAccount(PrefsScope.of(context));
    final canExit = Navigator.canPop(context);
    final size = MediaQuery.sizeOf(context);
    // Phones held sideways show the room and its details side by side.
    final split = size.height < 600 && Layout.twoPane(size.width, context);
    // On a phone the button waits under the thumb; a tablet keeps it close.
    final roomy = size.width >= 600 && size.height >= 700;
    final card = _RoomCard(party: widget.party, app: widget.service);
    final details = GroupCard(
      indent: 70,
      children: [
        ListRow(
          leading: IconTile(Icons.mic_off_rounded),
          title: widget.party.voiceOn
              ? context.text.joinYoullJoinWithYourMicrophone
              : context.text.joinVoiceIsOffInThis,
          subtitle: widget.party.voiceOn
              ? context.text.joinUnmuteFromTheRoomWhen
              : null,
        ),
        if (_voice)
          ListRow(
            leading: IconTile(Icons.graphic_eq_rounded),
            title: context.text.joinVoiceIsOnInThis,
            subtitle: context.text.joinJoinInWheneverYouLike,
          ),
        if (!widget.party.chatOn)
          ListRow(
            leading: IconTile(Icons.speaker_notes_off_outlined),
            title: context.text.joinChatIsOffInThis,
          ),
      ],
    );
    final Widget content = split
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: card),
              const SizedBox(width: 16),
              Expanded(child: details),
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [card, const SizedBox(height: 16), details],
          );
    return PopScope(
      canPop: !_joining,
      child: Scaffold(
        body: AmbientSafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: split ? 960 : 560),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  BackTitle(
                    context.text.joinRoomPreview,
                    showBack: canExit,
                    onBack: _dismissPreview,
                  ),
                  if (!current)
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(20),
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            context.text.joinYourAccountChangedReopenThe,
                          ),
                        ),
                      ),
                    )
                  else ...[
                    Flexible(
                      fit: roomy ? FlexFit.loose : FlexFit.tight,
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                        child: content,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                      child: PrimaryPill(
                        label: context.text.joinJoinWatchRoom,
                        icon: Icons.play_arrow_rounded,
                        busy: _joining,
                        onPressed: _join,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The room, and where it plays. Enough to decide before anyone sees you.
class _RoomCard extends StatelessWidget {
  const _RoomCard({required this.party, required this.app});
  final PartyInfo party;
  final StreamingApp? app;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final service = app;
    final title = PrefsScope.of(context).roomLabel(party.id, party.title);
    // Keep the room identity above the fixed actions on short displays.
    final compact = MediaQuery.sizeOf(context).height < 600;
    final description = switch (service?.playsInApp) {
      _ when service == StreamingApp.unknown =>
        context.text.joinUpdateThisAppToOpen,
      _ when service == StreamingApp.file => context.text.joinOpenYourOwnCopyOf,
      true => context.text.joinWatchHereTheHostControls,
      false => context.text.joinOpenServiceSeparatelyPressPlay(service!.name),
      null => context.text.joinJoinToSeeWhatThe,
    };
    // Private previews omit identity. A legacy creator ID is neither a
    // display name nor proof of who currently has the remote.
    return GlassCard(
      padding: EdgeInsets.zero,
      radius: 28,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!compact)
            AspectRatio(
              aspectRatio: 2,
              child: Image.asset(
                service?.playsInApp == true
                    ? 'assets/images/train.webp'
                    : 'assets/images/rooftop-cinema.jpg',
                fit: BoxFit.cover,
                excludeFromSemantics: true,
                errorBuilder: (_, _, _) => ColoredBox(
                  color: colors.surfaceContainerHigh,
                  child: Icon(
                    Icons.local_movies_outlined,
                    color: colors.primary,
                    size: 42,
                  ),
                ),
              ),
            ),
          Padding(
            padding: EdgeInsets.fromLTRB(20, compact ? 14 : 18, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // On a short screen with large text the room itself comes first.
                if (!compact ||
                    MediaQuery.textScalerOf(context).scale(14) <= 18) ...[
                  Text(
                    context.text.joinYoureInvitedTo,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: colors.primary,
                    ),
                  ),
                  const SizedBox(height: 2),
                ],
                Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: compact
                        ? theme.textTheme.titleLarge
                        : theme.textTheme.headlineMedium,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  context.text.commonRoomCode(party.id),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Divider(
            height: 1,
            thickness: 1,
            indent: 20,
            endIndent: 20,
            color: colors.onSurface.withValues(alpha: .06),
          ),
          ListRow(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 18),
            leading:
                service != null &&
                    MediaQuery.textScalerOf(context).scale(14) < 22
                ? ExcludeSemantics(child: AppBadge(service))
                : null,
            title: service == null
                ? context.text.joinWaitingForTheHostsSelection
                : service == StreamingApp.unknown
                ? context.text.joinWatchingOnANewerApp
                : service == StreamingApp.file
                ? context.text.joinEveryonePlaysTheirOwnCopy
                : context.text.joinWatchingOnService(service.name),
            subtitle: description,
          ),
        ],
      ),
    );
  }
}
